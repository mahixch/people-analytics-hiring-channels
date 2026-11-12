-- ---------------------------------------------------------------------------
-- 04_time_to_hire.sql
--
-- Business question:
--   How long does it take us to fill a role, and is the headline number
--   hiding a segment that is far worse?
--
-- Two different metrics, routinely confused:
--
--   Time to FILL  = requisition opened -> accepted offer.
--                   The business's view. Includes the time a role sat open
--                   before anyone good applied. This is what a hiring manager
--                   waiting for a team member actually experiences.
--
--   Time to HIRE  = the hired candidate applied -> accepted offer.
--                   The recruiting process's view. Excludes sourcing lag, so
--                   it measures how fast the process moves once someone good
--                   is in it.
--
--   Reporting only time-to-hire makes a slow-sourcing problem invisible.
--   Reporting only time-to-fill blames recruiters for a weak employer brand.
--   Both are computed here, which is the point.
-- ---------------------------------------------------------------------------


-- ===========================================================================
-- A. Headline: both metrics, overall
-- ===========================================================================
WITH hires AS (
    SELECT
        a.application_id,
        a.requisition_id,
        a.source_channel,
        r.job_family,
        r.seniority,
        r.location,
        r.recruiter_id,
        CAST(a.applied_date   AS DATE)                                   AS applied_date,
        CAST(r.opened_date    AS DATE)                                   AS req_opened_date,
        CAST(e.entered_at     AS DATE)                                   AS hire_date,
        (CAST(e.entered_at AS DATE) - CAST(a.applied_date AS DATE))      AS time_to_hire_days,
        (CAST(e.entered_at AS DATE) - CAST(r.opened_date  AS DATE))      AS time_to_fill_days
    FROM fct_application a
    JOIN fct_application_stage_event e
           ON e.application_id = a.application_id
          AND e.stage_name     = 'Hired'
    JOIN dim_requisition r ON r.requisition_id = a.requisition_id
)
SELECT
    COUNT(*)                                                             AS hires,
    PERCENTILE_CONT(0.50) WITHIN GROUP (ORDER BY time_to_hire_days)      AS median_time_to_hire,
    PERCENTILE_CONT(0.50) WITHIN GROUP (ORDER BY time_to_fill_days)      AS median_time_to_fill,
    PERCENTILE_CONT(0.90) WITHIN GROUP (ORDER BY time_to_fill_days)      AS p90_time_to_fill,
    ROUND(AVG(time_to_fill_days), 1)                                     AS mean_time_to_fill,

    -- The sourcing gap: how much of the wait happened before the eventual
    -- hire had even applied.
    PERCENTILE_CONT(0.50) WITHIN GROUP (ORDER BY time_to_fill_days)
      - PERCENTILE_CONT(0.50) WITHIN GROUP (ORDER BY time_to_hire_days)  AS median_sourcing_lag_days
FROM hires;


-- ===========================================================================
-- B. By job family and seniority
--
-- HAVING filters out slices too small to interpret. Publishing a median built
-- on three hires is how a dashboard loses the room.
-- ===========================================================================
WITH hires AS (
    SELECT
        r.job_family,
        r.seniority,
        (CAST(e.entered_at AS DATE) - CAST(a.applied_date AS DATE))      AS time_to_hire_days,
        (CAST(e.entered_at AS DATE) - CAST(r.opened_date  AS DATE))      AS time_to_fill_days
    FROM fct_application a
    JOIN fct_application_stage_event e
           ON e.application_id = a.application_id
          AND e.stage_name     = 'Hired'
    JOIN dim_requisition r ON r.requisition_id = a.requisition_id
)
SELECT
    job_family,
    seniority,
    COUNT(*)                                                             AS hires,
    PERCENTILE_CONT(0.50) WITHIN GROUP (ORDER BY time_to_hire_days)      AS median_time_to_hire,
    PERCENTILE_CONT(0.50) WITHIN GROUP (ORDER BY time_to_fill_days)      AS median_time_to_fill
FROM hires
GROUP BY job_family, seniority
HAVING COUNT(*) >= 5
ORDER BY median_time_to_fill DESC;


-- ===========================================================================
-- C. Trend over time, with a rolling window
--
-- Monthly hire volumes are small enough that month-to-month medians are noisy.
-- A 3-month rolling average over the monthly medians is the honest way to show
-- direction without pretending to a precision the volume cannot support.
-- ===========================================================================
WITH hires AS (
    SELECT
        d.year_month,
        (CAST(e.entered_at AS DATE) - CAST(r.opened_date AS DATE))       AS time_to_fill_days
    FROM fct_application a
    JOIN fct_application_stage_event e
           ON e.application_id = a.application_id
          AND e.stage_name     = 'Hired'
    JOIN dim_requisition r ON r.requisition_id = a.requisition_id
    JOIN dim_date        d ON d.date_key       = e.entered_at
),
monthly AS (
    SELECT
        year_month,
        COUNT(*)                                                         AS hires,
        PERCENTILE_CONT(0.50) WITHIN GROUP (ORDER BY time_to_fill_days)  AS median_time_to_fill
    FROM hires
    GROUP BY year_month
)
SELECT
    year_month,
    hires,
    median_time_to_fill,
    ROUND(AVG(median_time_to_fill) OVER (
              ORDER BY year_month
              ROWS BETWEEN 2 PRECEDING AND CURRENT ROW), 1)              AS rolling_3m_median,
    SUM(hires) OVER (ORDER BY year_month
                     ROWS BETWEEN 11 PRECEDING AND CURRENT ROW)          AS trailing_12m_hires
FROM monthly
ORDER BY year_month;


-- ===========================================================================
-- D. Open requisition ageing
--
-- Closed requisitions are a survivor-biased sample: the hardest roles are
-- still open and never enter a time-to-fill average at all. Ageing the open
-- pipeline is the correction, and it is usually the more alarming chart.
-- ===========================================================================
SELECT
    r.job_family,
    r.seniority,
    COUNT(*)                                                             AS open_requisitions,
    ROUND(AVG(DATE '2026-11-01' - CAST(r.opened_date AS DATE)), 0)       AS mean_days_open,
    MAX(DATE '2026-11-01' - CAST(r.opened_date AS DATE))                 AS oldest_days_open,
    COUNT(*) FILTER (WHERE DATE '2026-11-01' - CAST(r.opened_date AS DATE) > 90)
                                                                          AS open_over_90_days
FROM dim_requisition r
WHERE r.status = 'Open'
GROUP BY r.job_family, r.seniority
ORDER BY mean_days_open DESC;
