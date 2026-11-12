-- ---------------------------------------------------------------------------
-- 06_headcount_point_in_time.sql
--
-- Business question:
--   What was headcount at the end of each month, and what did turnover do?
--
-- Why this query is the one worth reading:
--   HRIS systems do not store monthly snapshots. They store effective-dated
--   events -- hire, promotion, transfer, pay change, termination -- and every
--   point-in-time figure has to be reconstructed from them. Getting this wrong
--   is the most common serious error in HR reporting, and it is usually
--   invisible: the number looks plausible and is quietly incorrect, because
--   somebody counted employees with a department recorded in the month rather
--   than employees whose record was active at the month end.
--
--   The pattern below converts the event log into validity intervals with
--   LEAD(), then joins the date dimension to it. Half-open intervals
--   [valid_from, valid_to) mean no row is ever counted twice on a boundary.
--
-- Convention:
--   A Termination event's effective_date is the first day the person is NOT an
--   employee. Someone terminated effective 2026-03-01 is counted in the
--   February month-end headcount and not in March's. Organisations differ on
--   this, which is exactly why it has to be written down rather than assumed.
-- ---------------------------------------------------------------------------


-- ===========================================================================
-- A. Month-end headcount, FTE, joiners and leavers
-- ===========================================================================
WITH assignment_spans AS (
    SELECT
        employee_id,
        employment_event_id,
        event_type,
        department,
        job_family,
        seniority,
        location,
        manager_id,
        fte,
        base_salary_eur,
        CAST(effective_date AS DATE)                                     AS valid_from,
        -- The next event for this employee ends the current record's validity.
        -- NULL means the record is still the current one.
        LEAD(CAST(effective_date AS DATE)) OVER (
            PARTITION BY employee_id
            ORDER BY CAST(effective_date AS DATE), employment_event_id
        )                                                                AS valid_to
    FROM fct_employment_event
),
month_ends AS (
    SELECT date_key AS snapshot_date, year_month, year
    FROM dim_date
    WHERE is_month_end = 1
      AND date_key <= DATE '2026-10-31'
      AND date_key >= DATE '2019-01-31'
),
active_at_month_end AS (
    SELECT
        m.snapshot_date,
        m.year_month,
        m.year,
        s.employee_id,
        s.department,
        s.job_family,
        s.seniority,
        s.location,
        s.fte,
        s.base_salary_eur
    FROM month_ends m
    JOIN assignment_spans s
           ON s.valid_from <= m.snapshot_date
          AND (s.valid_to IS NULL OR s.valid_to > m.snapshot_date)
    WHERE s.event_type <> 'Termination'
),
movements AS (
    SELECT
        d.year_month,
        COUNT(*) FILTER (WHERE e.event_type = 'Hire')                    AS joiners,
        COUNT(*) FILTER (WHERE e.event_type = 'Termination')             AS leavers,
        COUNT(*) FILTER (WHERE e.event_type = 'Termination'
                           AND e.termination_type = 'Voluntary')         AS voluntary_leavers,
        COUNT(*) FILTER (WHERE e.event_type = 'Termination'
                           AND e.termination_type = 'Involuntary')       AS involuntary_leavers,
        COUNT(*) FILTER (WHERE e.event_type = 'Promotion')               AS promotions
    FROM fct_employment_event e
    JOIN dim_date d ON d.date_key = e.effective_date
    GROUP BY d.year_month
),
monthly AS (
    SELECT
        a.year_month,
        MIN(a.snapshot_date)                                             AS snapshot_date,
        COUNT(DISTINCT a.employee_id)                                    AS headcount,
        ROUND(SUM(a.fte), 1)                                             AS fte,
        ROUND(AVG(a.base_salary_eur), 0)                                 AS mean_base_salary_eur
    FROM active_at_month_end a
    GROUP BY a.year_month
)
SELECT
    mo.year_month,
    mo.snapshot_date,
    mo.headcount,
    mo.fte,
    mo.mean_base_salary_eur,
    COALESCE(mv.joiners, 0)                                              AS joiners,
    COALESCE(mv.leavers, 0)                                              AS leavers,
    COALESCE(mv.voluntary_leavers, 0)                                    AS voluntary_leavers,
    COALESCE(mv.involuntary_leavers, 0)                                  AS involuntary_leavers,
    COALESCE(mv.joiners, 0) - COALESCE(mv.leavers, 0)                    AS net_change,

    -- Month-on-month growth, from the previous row.
    mo.headcount - LAG(mo.headcount) OVER (ORDER BY mo.year_month)       AS headcount_change,

    -- Rolling 12-month turnover: leavers over the trailing year, divided by
    -- the average headcount across that year. Dividing by a single
    -- point-in-time headcount instead is the usual shortcut, and it distorts
    -- the rate badly in any organisation that is growing or shrinking.
    ROUND(
        100.0 * SUM(COALESCE(mv.leavers, 0)) OVER (
                    ORDER BY mo.year_month ROWS BETWEEN 11 PRECEDING AND CURRENT ROW)
        / NULLIF(AVG(mo.headcount) OVER (
                    ORDER BY mo.year_month ROWS BETWEEN 11 PRECEDING AND CURRENT ROW), 0)
    , 1)                                                                 AS rolling_12m_turnover_pct,

    ROUND(
        100.0 * SUM(COALESCE(mv.voluntary_leavers, 0)) OVER (
                    ORDER BY mo.year_month ROWS BETWEEN 11 PRECEDING AND CURRENT ROW)
        / NULLIF(AVG(mo.headcount) OVER (
                    ORDER BY mo.year_month ROWS BETWEEN 11 PRECEDING AND CURRENT ROW), 0)
    , 1)                                                                 AS rolling_12m_voluntary_turnover_pct
FROM monthly mo
LEFT JOIN movements mv ON mv.year_month = mo.year_month
ORDER BY mo.year_month;


-- ===========================================================================
-- B. Month-end headcount by department
--
-- The same span logic, grouped. Note that an employee who transfers between
-- departments mid-month is counted once, in whichever department their record
-- showed at the month end -- which is the behaviour you want, and which a
-- naive join to the event table would get wrong.
-- ===========================================================================
WITH assignment_spans AS (
    SELECT
        employee_id,
        employment_event_id,
        event_type,
        department,
        fte,
        CAST(effective_date AS DATE)                                     AS valid_from,
        LEAD(CAST(effective_date AS DATE)) OVER (
            PARTITION BY employee_id
            ORDER BY CAST(effective_date AS DATE), employment_event_id
        )                                                                AS valid_to
    FROM fct_employment_event
),
month_ends AS (
    SELECT date_key AS snapshot_date, year_month
    FROM dim_date
    WHERE is_month_end = 1
      AND date_key BETWEEN DATE '2024-01-31' AND DATE '2026-10-31'
)
SELECT
    m.year_month,
    s.department,
    COUNT(DISTINCT s.employee_id)                                        AS headcount,
    ROUND(SUM(s.fte), 1)                                                 AS fte
FROM month_ends m
JOIN assignment_spans s
       ON s.valid_from <= m.snapshot_date
      AND (s.valid_to IS NULL OR s.valid_to > m.snapshot_date)
WHERE s.event_type <> 'Termination'
GROUP BY m.year_month, s.department
ORDER BY m.year_month, s.department;
