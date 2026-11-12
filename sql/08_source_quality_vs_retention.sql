-- ---------------------------------------------------------------------------
-- 08_source_quality_vs_retention.sql
--
-- Business question:
--   Recruiting is measured on cost and speed of hire. Retention is measured
--   separately, by a different team, months later. Does the channel we hire
--   someone through predict whether they are still here a year on?
--
-- Why this is the query that matters:
--   Recruiting and retention data almost never get joined, because they live
--   in different systems owned by different people. Time-to-hire looks like a
--   recruiting success metric right up until you notice that the fastest,
--   highest-volume channel is also the one feeding first-year churn. The cost
--   of a hire is not what you paid the agency; it is what you paid the agency
--   divided by the probability that the person is still there.
--
-- Cohort rule:
--   Only employees hired at least 365 days before the analysis date are
--   included, so every person in the denominator has had a full year in which
--   they could have left. See 07 for why this matters.
-- ---------------------------------------------------------------------------


-- ===========================================================================
-- A. Retention by hiring channel
-- ===========================================================================
WITH cohort AS (
    SELECT
        e.employee_id,
        e.hire_source_channel,
        CAST(e.original_hire_date AS DATE)                                AS hire_date,
        CASE WHEN e.termination_date IS NOT NULL
             THEN CAST(e.termination_date AS DATE) - CAST(e.original_hire_date AS DATE)
        END                                                               AS tenure_days
    FROM dim_employee e
    -- Full year of exposure required.
    WHERE CAST(e.original_hire_date AS DATE) <= DATE '2026-11-01' - 365
)
SELECT
    hire_source_channel,
    COUNT(*)                                                              AS cohort_size,
    COUNT(*) FILTER (WHERE tenure_days IS NOT NULL AND tenure_days < 365) AS left_within_12m,
    ROUND(100.0 * COUNT(*) FILTER (WHERE tenure_days IS NOT NULL AND tenure_days < 365)
          / NULLIF(COUNT(*), 0), 1)                                       AS attrition_12m_pct,
    ROUND(100.0 - 100.0 * COUNT(*) FILTER (WHERE tenure_days IS NOT NULL AND tenure_days < 365)
          / NULLIF(COUNT(*), 0), 1)                                       AS retention_12m_pct,

    -- Each channel against the company-wide rate, so the dashboard reader does
    -- not have to do the comparison in their head.
    ROUND(100.0 * SUM(COUNT(*) FILTER (WHERE tenure_days IS NOT NULL AND tenure_days < 365)) OVER ()
          / NULLIF(SUM(COUNT(*)) OVER (), 0), 1)                          AS company_attrition_12m_pct,
    ROUND(
        (100.0 * COUNT(*) FILTER (WHERE tenure_days IS NOT NULL AND tenure_days < 365)
         / NULLIF(COUNT(*), 0))
        - (100.0 * SUM(COUNT(*) FILTER (WHERE tenure_days IS NOT NULL AND tenure_days < 365)) OVER ()
           / NULLIF(SUM(COUNT(*)) OVER (), 0))
    , 1)                                                                  AS pts_vs_company
FROM cohort
GROUP BY hire_source_channel
HAVING COUNT(*) >= 30          -- suppress slices too small to interpret
ORDER BY attrition_12m_pct DESC;


-- ===========================================================================
-- B. True cost per RETAINED hire
--
-- Stated assumptions, so a hiring manager can argue with them:
--   - Acquisition cost per channel comes from ref_source_cost: agencies billed
--     at 20% of first-year base, everything else a fixed cost per hire.
--   - A first-year leaver costs the acquisition fee a second time, plus an
--     assumed 25% of base salary in lost ramp productivity. This is
--     deliberately conservative; published estimates for replacing a
--     professional hire run considerably higher. The ranking does not depend
--     on the exact figure.
--
-- Two separate samples, deliberately:
--   - The ATTRITION RATE is estimated from the full employee population
--     (section A, cohorts of 67-307 per channel), because that is the largest
--     sample available and the rate is what the cost model needs.
--   - The ACQUISITION COST comes from ATS-era hires, because those are the
--     only ones with a requisition and a salary attached.
--   Computing the rate from the ATS subset alone would mean 8-12 people per
--   channel, where a single leaver moves the answer by ten points.
--
-- The arithmetic: if each hire has probability a of leaving within a year,
-- securing one employee who stays costs
--       acquisition / (1 - a)   +   ramp_loss * a / (1 - a)
-- because you expect to run 1/(1-a) hires to retain one.
-- ===========================================================================
WITH channel_attrition AS (
    SELECT
        hire_source_channel                                               AS source_channel,
        COUNT(*)                                                          AS cohort_size,
        1.0 * COUNT(*) FILTER (
                  WHERE termination_date IS NOT NULL
                    AND CAST(termination_date AS DATE)
                        - CAST(original_hire_date AS DATE) < 365)
            / NULLIF(COUNT(*), 0)                                         AS attrition_rate
    FROM dim_employee
    WHERE CAST(original_hire_date AS DATE) <= DATE '2026-11-01' - 365
    GROUP BY hire_source_channel
    HAVING COUNT(*) >= 30
),
channel_cost AS (
    SELECT
        emp.hire_source_channel                                           AS source_channel,
        COUNT(*)                                                          AS ats_hires,
        AVG(CASE c.cost_model
                WHEN 'pct_salary' THEN r.budgeted_base_salary_eur * c.cost_amount
                ELSE c.cost_amount
            END)                                                          AS acquisition_cost_eur,
        AVG(r.budgeted_base_salary_eur) * 0.25                            AS ramp_loss_eur
    FROM dim_employee emp
    JOIN fct_application  a ON a.application_id = emp.application_id
    JOIN dim_requisition  r ON r.requisition_id = a.requisition_id
    JOIN ref_source_cost  c ON c.source_channel = emp.hire_source_channel
    GROUP BY emp.hire_source_channel
)
SELECT
    ca.source_channel,
    ca.cohort_size                                                        AS attrition_cohort,
    ROUND(100.0 * ca.attrition_rate, 1)                                   AS attrition_12m_pct,
    cc.ats_hires,
    ROUND(cc.acquisition_cost_eur, 0)                                     AS acquisition_cost_per_hire_eur,

    -- What recruiting reports.
    ROUND(cc.acquisition_cost_eur, 0)                                     AS nominal_cost_per_hire_eur,

    -- What it costs to end up with one person who is still here a year later.
    ROUND(cc.acquisition_cost_eur / NULLIF(1 - ca.attrition_rate, 0)
          + cc.ramp_loss_eur * ca.attrition_rate / NULLIF(1 - ca.attrition_rate, 0)
    , 0)                                                                  AS cost_per_retained_hire_eur,

    ROUND(
        (cc.acquisition_cost_eur / NULLIF(1 - ca.attrition_rate, 0)
         + cc.ramp_loss_eur * ca.attrition_rate / NULLIF(1 - ca.attrition_rate, 0))
        / NULLIF(cc.acquisition_cost_eur, 0)
    , 2)                                                                  AS inflation_vs_nominal
FROM channel_attrition ca
JOIN channel_cost cc ON cc.source_channel = ca.source_channel
WHERE ca.source_channel <> 'Unknown'
ORDER BY cost_per_retained_hire_eur DESC;


-- ===========================================================================
-- C. Does the fast channel stay fast once you account for who stays?
--
-- One row per channel, combining everything: speed, offer conversion, cost
-- and retention. This is the table the recommendation is argued from.
-- ===========================================================================
WITH hires AS (
    SELECT
        a.source_channel,
        (CAST(h.entered_at AS DATE) - CAST(a.applied_date AS DATE))       AS time_to_hire_days
    FROM fct_application a
    JOIN fct_application_stage_event h
           ON h.application_id = a.application_id
          AND h.stage_name     = 'Hired'
),
speed AS (
    SELECT
        source_channel,
        PERCENTILE_CONT(0.50) WITHIN GROUP (ORDER BY time_to_hire_days)   AS median_time_to_hire,
        COUNT(*)                                                          AS hires
    FROM hires
    GROUP BY source_channel
),
offer AS (
    SELECT
        a.source_channel,
        ROUND(100.0 * COUNT(*) FILTER (WHERE e.stage_outcome = 'Advanced')
              / NULLIF(COUNT(*), 0), 1)                                   AS offer_accept_rate_pct
    FROM fct_application_stage_event e
    JOIN fct_application a ON a.application_id = e.application_id
    WHERE e.stage_name = 'Offer Extended'
      AND e.stage_outcome <> 'In Process'
    GROUP BY a.source_channel
),
retention AS (
    SELECT
        hire_source_channel                                               AS source_channel,
        COUNT(*)                                                          AS cohort_size,
        ROUND(100.0 - 100.0 * COUNT(*) FILTER (
                  WHERE termination_date IS NOT NULL
                    AND CAST(termination_date AS DATE)
                        - CAST(original_hire_date AS DATE) < 365)
              / NULLIF(COUNT(*), 0), 1)                                   AS retention_12m_pct
    FROM dim_employee
    WHERE CAST(original_hire_date AS DATE) <= DATE '2026-11-01' - 365
    GROUP BY hire_source_channel
)
SELECT
    s.source_channel,
    s.hires,
    s.median_time_to_hire,
    o.offer_accept_rate_pct,
    r.cohort_size                                                         AS retention_cohort,
    r.retention_12m_pct,

    -- Rank on each dimension so the trade-off is explicit rather than implied.
    RANK() OVER (ORDER BY s.median_time_to_hire ASC)                      AS rank_fastest,
    RANK() OVER (ORDER BY o.offer_accept_rate_pct DESC)                   AS rank_offer_accept,
    RANK() OVER (ORDER BY r.retention_12m_pct DESC)                       AS rank_retention
FROM speed s
LEFT JOIN offer     o ON o.source_channel = s.source_channel
LEFT JOIN retention r ON r.source_channel = s.source_channel
WHERE s.source_channel <> 'Unknown'
  AND s.hires >= 10
ORDER BY r.retention_12m_pct DESC;
