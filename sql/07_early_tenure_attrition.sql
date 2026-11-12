-- ---------------------------------------------------------------------------
-- 07_early_tenure_attrition.sql
--
-- Business question:
--   When do people leave, and is there a point in the first two years where
--   we lose them disproportionately?
--
-- The censoring problem, which is the whole difficulty here:
--   Someone hired three months ago has not "survived 12 months" -- but they
--   have not failed to, either. They simply have not had the opportunity yet.
--   Including them in a 12-month retention denominator understates retention
--   and makes recent hiring look worse than it is. Every milestone below is
--   therefore computed only over employees who had enough elapsed calendar
--   time to reach it. This is right-censoring, and handling it is the
--   difference between a survival curve and a misleading bar chart.
-- ---------------------------------------------------------------------------


-- ===========================================================================
-- A. Survival curve: share of hires still employed at each tenure milestone
-- ===========================================================================
WITH employees AS (
    SELECT
        e.employee_id,
        e.hire_source_channel,
        CAST(e.original_hire_date AS DATE)                                AS hire_date,
        CAST(e.termination_date   AS DATE)                                AS termination_date,
        CASE WHEN e.termination_date IS NOT NULL
             THEN CAST(e.termination_date AS DATE) - CAST(e.original_hire_date AS DATE)
        END                                                               AS tenure_days,
        DATE '2026-11-01' - CAST(e.original_hire_date AS DATE)            AS days_observable
    FROM dim_employee e
),
milestones(milestone_months, milestone_days) AS (
    VALUES (3, 91), (6, 183), (9, 274), (12, 365), (18, 548), (24, 730)
)
SELECT
    m.milestone_months,

    -- Only employees who have been on the books long enough to reach this
    -- milestone are eligible to be assessed against it.
    COUNT(*) FILTER (WHERE e.days_observable >= m.milestone_days)         AS eligible_cohort,

    COUNT(*) FILTER (WHERE e.days_observable >= m.milestone_days
                       AND (e.tenure_days IS NULL
                            OR e.tenure_days >= m.milestone_days))        AS still_employed_at_milestone,

    ROUND(100.0
          * COUNT(*) FILTER (WHERE e.days_observable >= m.milestone_days
                               AND (e.tenure_days IS NULL
                                    OR e.tenure_days >= m.milestone_days))
          / NULLIF(COUNT(*) FILTER (WHERE e.days_observable >= m.milestone_days), 0)
    , 1)                                                                  AS survival_rate_pct
FROM employees e
CROSS JOIN milestones m
GROUP BY m.milestone_months, m.milestone_days
ORDER BY m.milestone_months;


-- ===========================================================================
-- B. Where in the first two years do leavers actually leave?
--
-- The survival curve says how many are left. This says when they went, which
-- is what an onboarding intervention needs to be aimed at.
-- ===========================================================================
WITH leavers AS (
    SELECT
        employee_id,
        hire_source_channel,
        CAST(termination_date AS DATE) - CAST(original_hire_date AS DATE) AS tenure_days
    FROM dim_employee
    WHERE termination_date IS NOT NULL
),
banded AS (
    SELECT
        CASE
            WHEN tenure_days <  91 THEN '1. 0-3 months'
            WHEN tenure_days < 183 THEN '2. 3-6 months'
            WHEN tenure_days < 274 THEN '3. 6-9 months'
            WHEN tenure_days < 365 THEN '4. 9-12 months'
            WHEN tenure_days < 548 THEN '5. 12-18 months'
            WHEN tenure_days < 730 THEN '6. 18-24 months'
            ELSE                        '7. 24+ months'
        END                                                               AS tenure_band,
        tenure_days
    FROM leavers
)
SELECT
    tenure_band,
    COUNT(*)                                                              AS leavers,
    ROUND(100.0 * COUNT(*) / SUM(COUNT(*)) OVER (), 1)                    AS pct_of_all_leavers,
    ROUND(100.0 * SUM(COUNT(*)) OVER (ORDER BY tenure_band)
          / SUM(COUNT(*)) OVER (), 1)                                     AS cumulative_pct
FROM banded
GROUP BY tenure_band
ORDER BY tenure_band;


-- ===========================================================================
-- C. Voluntary vs involuntary, by tenure band
--
-- An early-tenure spike that is mostly involuntary is a selection problem.
-- One that is mostly voluntary is an onboarding, management or
-- expectation-setting problem. They call for opposite responses, so splitting
-- them is not optional.
-- ===========================================================================
WITH leavers AS (
    SELECT
        d.employee_id,
        ev.termination_type,
        ev.termination_reason,
        CAST(d.termination_date AS DATE) - CAST(d.original_hire_date AS DATE) AS tenure_days
    FROM dim_employee d
    JOIN fct_employment_event ev
           ON ev.employee_id = d.employee_id
          AND ev.event_type  = 'Termination'
    WHERE d.termination_date IS NOT NULL
)
SELECT
    CASE WHEN tenure_days < 365 THEN 'First year' ELSE 'After first year' END AS tenure_group,
    COUNT(*)                                                              AS leavers,
    COUNT(*) FILTER (WHERE termination_type = 'Voluntary')                AS voluntary,
    COUNT(*) FILTER (WHERE termination_type = 'Involuntary')              AS involuntary,
    ROUND(100.0 * COUNT(*) FILTER (WHERE termination_type = 'Voluntary')
          / NULLIF(COUNT(*), 0), 1)                                       AS voluntary_pct
FROM leavers
GROUP BY CASE WHEN tenure_days < 365 THEN 'First year' ELSE 'After first year' END
ORDER BY tenure_group DESC;


-- ===========================================================================
-- D. Leaving reasons in the first year
-- ===========================================================================
WITH first_year_leavers AS (
    SELECT
        ev.termination_reason,
        ev.termination_type
    FROM dim_employee d
    JOIN fct_employment_event ev
           ON ev.employee_id = d.employee_id
          AND ev.event_type  = 'Termination'
    WHERE d.termination_date IS NOT NULL
      AND CAST(d.termination_date AS DATE) - CAST(d.original_hire_date AS DATE) < 365
)
SELECT
    termination_type,
    termination_reason,
    COUNT(*)                                                              AS leavers,
    ROUND(100.0 * COUNT(*) / SUM(COUNT(*)) OVER (), 1)                    AS pct_of_first_year_leavers
FROM first_year_leavers
GROUP BY termination_type, termination_reason
ORDER BY leavers DESC;
