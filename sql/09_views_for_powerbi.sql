-- ---------------------------------------------------------------------------
-- 09_views_for_powerbi.sql
--
-- The import layer for the dashboard.
--
-- Design decision worth stating in an interview: the heavy logic lives in SQL,
-- not in DAX. Point-in-time headcount, stage dwell and censored tenure are all
-- awkward and slow to express in DAX, and burying them there makes them
-- invisible to anyone reading the repository. Views keep the model a clean
-- star schema, keep the measures to ratios and aggregations, and keep the
-- analytical work reviewable.
--
-- Power BI connects to DuckDB via ODBC, or to PostgreSQL natively. If neither
-- is convenient, export each view to CSV and import that -- the model is
-- identical.
-- ---------------------------------------------------------------------------


-- ===========================================================================
-- dim_source_channel  |  shared dimension
--
-- Needed, not cosmetic. Cost per hire comes from vw_hires and first-year
-- attrition comes from vw_employee_tenure. Without a conformed dimension
-- joining both, a slicer on channel filters one fact and not the other, and
-- the cost-per-retained-hire measure silently returns the company-wide
-- attrition rate for every channel -- a wrong answer that looks plausible.
-- ===========================================================================
CREATE OR REPLACE VIEW dim_source_channel AS
SELECT DISTINCT source_channel
FROM fct_application
UNION
SELECT DISTINCT hire_source_channel
FROM dim_employee
WHERE hire_source_channel IS NOT NULL;


-- ===========================================================================
-- dim_org  |  shared dimension for department / job family / location
-- ===========================================================================
CREATE OR REPLACE VIEW dim_org AS
SELECT DISTINCT department, job_family, location
FROM fct_employment_event
UNION
SELECT DISTINCT department, job_family, location
FROM dim_requisition;


-- ===========================================================================
-- vw_hires  |  grain: one row per hire
-- Drives time-to-fill, time-to-hire and channel analysis.
-- ===========================================================================
CREATE OR REPLACE VIEW vw_hires AS
SELECT
    a.application_id,
    a.requisition_id,
    emp.employee_id,
    a.source_channel,
    r.job_family,
    r.department,
    r.seniority,
    r.location,
    r.recruiter_id,
    r.hiring_manager_id,
    r.budgeted_base_salary_eur,
    CAST(r.opened_date  AS DATE)                                          AS req_opened_date,
    CAST(a.applied_date AS DATE)                                          AS applied_date,
    CAST(h.entered_at   AS DATE)                                          AS hire_date,
    (CAST(h.entered_at AS DATE) - CAST(r.opened_date  AS DATE))           AS time_to_fill_days,
    (CAST(h.entered_at AS DATE) - CAST(a.applied_date AS DATE))           AS time_to_hire_days,
    CASE c.cost_model
        WHEN 'pct_salary' THEN r.budgeted_base_salary_eur * c.cost_amount
        ELSE c.cost_amount
    END                                                                   AS acquisition_cost_eur,
    CASE WHEN emp.termination_date IS NOT NULL
              AND CAST(emp.termination_date AS DATE)
                  - CAST(emp.original_hire_date AS DATE) < 365
         THEN 1 ELSE 0 END                                                AS left_within_12m,
    CASE WHEN CAST(h.entered_at AS DATE) <= DATE '2026-11-01' - 365
         THEN 1 ELSE 0 END                                                AS observed_12m
FROM fct_application a
JOIN fct_application_stage_event h
       ON h.application_id = a.application_id
      AND h.stage_name     = 'Hired'
JOIN dim_requisition  r ON r.requisition_id  = a.requisition_id
JOIN ref_source_cost  c ON c.source_channel  = a.source_channel
LEFT JOIN dim_employee emp ON emp.application_id = a.application_id;


-- ===========================================================================
-- vw_stage_dwell  |  grain: one row per application per stage
-- Drives the funnel and the bottleneck analysis.
-- ===========================================================================
CREATE OR REPLACE VIEW vw_stage_dwell AS
SELECT
    e.stage_event_id,
    e.application_id,
    e.stage_name,
    e.stage_sequence,
    e.stage_outcome,
    CAST(e.entered_at AS DATE)                                            AS entered_at,
    CAST(e.exited_at  AS DATE)                                            AS exited_at,
    CASE WHEN e.exited_at IS NOT NULL
         THEN (CAST(e.exited_at AS DATE) - CAST(e.entered_at AS DATE))
    END                                                                   AS dwell_days,
    a.source_channel,
    r.job_family,
    r.department,
    r.seniority,
    r.location,
    r.recruiter_id,
    r.hiring_manager_id
FROM fct_application_stage_event e
JOIN fct_application a ON a.application_id = e.application_id
JOIN dim_requisition r ON r.requisition_id = a.requisition_id;


-- ===========================================================================
-- vw_headcount_monthly  |  grain: month x department
--
-- The effective-dated span logic from 06, materialised. Reconstructing this
-- in DAX is possible and is a bad idea: it needs a cross join of every
-- employee against every month evaluated at query time.
-- ===========================================================================
CREATE OR REPLACE VIEW vw_headcount_monthly AS
WITH assignment_spans AS (
    SELECT
        employee_id,
        employment_event_id,
        event_type,
        department,
        job_family,
        location,
        fte,
        base_salary_eur,
        CAST(effective_date AS DATE)                                      AS valid_from,
        LEAD(CAST(effective_date AS DATE)) OVER (
            PARTITION BY employee_id
            ORDER BY CAST(effective_date AS DATE), employment_event_id
        )                                                                 AS valid_to
    FROM fct_employment_event
),
month_ends AS (
    SELECT date_key AS snapshot_date, year_month
    FROM dim_date
    WHERE is_month_end = 1
      AND date_key <= DATE '2026-10-31'
)
SELECT
    m.snapshot_date,
    m.year_month,
    s.department,
    s.job_family,
    s.location,
    COUNT(DISTINCT s.employee_id)                                         AS headcount,
    SUM(s.fte)                                                            AS fte,
    AVG(s.base_salary_eur)                                                AS mean_base_salary_eur
FROM month_ends m
JOIN assignment_spans s
       ON s.valid_from <= m.snapshot_date
      AND (s.valid_to IS NULL OR s.valid_to > m.snapshot_date)
WHERE s.event_type <> 'Termination'
GROUP BY m.snapshot_date, m.year_month, s.department, s.job_family, s.location;


-- ===========================================================================
-- vw_movements_monthly  |  grain: month x department
-- Joiners and leavers, to sit alongside the headcount view.
-- ===========================================================================
CREATE OR REPLACE VIEW vw_movements_monthly AS
SELECT
    d.year_month,
    e.department,
    COUNT(*) FILTER (WHERE e.event_type = 'Hire')                         AS joiners,
    COUNT(*) FILTER (WHERE e.event_type = 'Termination')                  AS leavers,
    COUNT(*) FILTER (WHERE e.event_type = 'Termination'
                       AND e.termination_type = 'Voluntary')              AS voluntary_leavers,
    COUNT(*) FILTER (WHERE e.event_type = 'Termination'
                       AND e.termination_type = 'Involuntary')            AS involuntary_leavers,
    COUNT(*) FILTER (WHERE e.event_type = 'Promotion')                    AS promotions
FROM fct_employment_event e
JOIN dim_date d ON d.date_key = e.effective_date
GROUP BY d.year_month, e.department;


-- ===========================================================================
-- vw_employee_tenure  |  grain: one row per employee
-- Drives survival curves and retention-by-channel. The two observed_* flags
-- carry the censoring rule into the model so a DAX measure cannot
-- accidentally ignore it.
-- ===========================================================================
CREATE OR REPLACE VIEW vw_employee_tenure AS
SELECT
    e.employee_id,
    e.application_id,
    e.hire_source_channel                                                 AS source_channel,
    CAST(e.original_hire_date AS DATE)                                    AS hire_date,
    CAST(e.termination_date   AS DATE)                                    AS termination_date,
    e.current_status,
    CASE WHEN e.termination_date IS NOT NULL
         THEN CAST(e.termination_date AS DATE) - CAST(e.original_hire_date AS DATE)
    END                                                                   AS tenure_days,
    DATE '2026-11-01' - CAST(e.original_hire_date AS DATE)                AS days_observable,
    CASE WHEN CAST(e.original_hire_date AS DATE) <= DATE '2026-11-01' - 365
         THEN 1 ELSE 0 END                                                AS observed_12m,
    CASE WHEN e.termination_date IS NOT NULL
              AND CAST(e.termination_date AS DATE)
                  - CAST(e.original_hire_date AS DATE) < 365
         THEN 1 ELSE 0 END                                                AS left_within_12m,
    ev.termination_type,
    ev.termination_reason,
    ev.department,
    ev.job_family,
    ev.seniority,
    ev.location
FROM dim_employee e
LEFT JOIN fct_employment_event ev
       ON ev.employee_id = e.employee_id
      AND ev.event_type  = 'Termination';
