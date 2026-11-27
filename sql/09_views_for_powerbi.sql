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
-- Each dimension carries a sort_order column alongside the value. Two
-- reasons, both practical: Power BI cannot infer a header row in a
-- single-column CSV (it names the column "Column1" and turns the real header
-- into a data row), and seniority needs to sort Junior-Mid-Senior-Lead rather
-- than alphabetically.
CREATE OR REPLACE VIEW dim_source_channel AS
SELECT source_channel, ROW_NUMBER() OVER (ORDER BY source_channel) AS sort_order
FROM (
    SELECT DISTINCT source_channel FROM fct_application
    UNION
    SELECT DISTINCT hire_source_channel FROM dim_employee
    WHERE hire_source_channel IS NOT NULL
) s;


-- ===========================================================================
-- Org dimensions  |  one table per attribute
--
-- Replaces an earlier single dim_org holding department + job_family +
-- location together. That could not work: a relationship's "one" side must be
-- unique, and in a combination table every attribute repeats. One table per
-- attribute is the standard answer, and each relates to BOTH fact views so a
-- slicer filters cost and attrition together.
--
-- department is omitted deliberately: in this dataset it is identical to
-- job_family, and a second copy of the same attribute invites the mistake of
-- slicing by one while grouping by the other.
-- ===========================================================================
CREATE OR REPLACE VIEW dim_job_family AS
SELECT job_family, ROW_NUMBER() OVER (ORDER BY job_family) AS sort_order
FROM (
    SELECT DISTINCT job_family FROM fct_employment_event WHERE job_family IS NOT NULL
    UNION
    SELECT DISTINCT job_family FROM dim_requisition
) j;


CREATE OR REPLACE VIEW dim_seniority AS
SELECT seniority,
       CASE seniority
           WHEN 'Junior' THEN 1
           WHEN 'Mid'    THEN 2
           WHEN 'Senior' THEN 3
           WHEN 'Lead'   THEN 4
           ELSE 9
       END AS sort_order
FROM (
    SELECT DISTINCT seniority FROM fct_employment_event WHERE seniority IS NOT NULL
    UNION
    SELECT DISTINCT seniority FROM dim_requisition
) s;


CREATE OR REPLACE VIEW dim_location AS
SELECT location, ROW_NUMBER() OVER (ORDER BY location) AS sort_order
FROM (
    SELECT DISTINCT location FROM fct_employment_event WHERE location IS NOT NULL
    UNION
    SELECT DISTINCT location FROM dim_requisition
) l;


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
-- Org attributes come from the employee's LATEST non-termination record, not
-- from the termination event.
--
-- This matters more than it looks. Taking them from the termination event
-- leaves every active employee NULL -- 57% of this population -- so any
-- attrition figure sliced by department or job family would be computed over
-- leavers alone. It returns a number, the number looks plausible, and it is
-- wrong. Termination TYPE and REASON still come from the termination event,
-- because that is the only place they exist.
CREATE OR REPLACE VIEW vw_employee_tenure AS
WITH latest_assignment AS (
    SELECT
        employee_id,
        department,
        job_family,
        seniority,
        location,
        manager_id,
        ROW_NUMBER() OVER (
            PARTITION BY employee_id
            ORDER BY CAST(effective_date AS DATE) DESC, employment_event_id DESC
        )                                                                 AS rn
    FROM fct_employment_event
    WHERE event_type <> 'Termination'
),
termination AS (
    SELECT employee_id, termination_type, termination_reason
    FROM fct_employment_event
    WHERE event_type = 'Termination'
)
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
    t.termination_type,
    t.termination_reason,
    la.department,
    la.job_family,
    la.seniority,
    la.location,
    la.manager_id
FROM dim_employee e
LEFT JOIN latest_assignment la
       ON la.employee_id = e.employee_id
      AND la.rn = 1
LEFT JOIN termination t
       ON t.employee_id = e.employee_id;
