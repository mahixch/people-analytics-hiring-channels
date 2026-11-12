-- ---------------------------------------------------------------------------
-- 03_stage_bottleneck.sql
--
-- Business question:
--   Time-to-hire is too long. Which stage is actually responsible, and is it
--   the same stage all year round?
--
-- Method:
--   Dwell time is the gap between entering and leaving a stage, measured per
--   application from the ATS event log. Medians rather than means throughout:
--   a handful of candidates who sat in a pipeline for four months will drag an
--   average far enough to hide the typical experience.
-- ---------------------------------------------------------------------------


-- ===========================================================================
-- A. Dwell time by stage, with percentiles
--
-- Uses PERCENTILE_CONT (an ordered-set aggregate, SQL:2003). Works in DuckDB,
-- PostgreSQL, SQL Server, Snowflake and BigQuery. Section B gives the version
-- for engines without it.
-- ===========================================================================
WITH stage_dwell AS (
    SELECT
        e.stage_name,
        e.stage_sequence,
        e.application_id,
        (CAST(e.exited_at AS DATE) - CAST(e.entered_at AS DATE))         AS dwell_days
    FROM fct_application_stage_event e
    WHERE e.exited_at IS NOT NULL
      AND e.stage_name <> 'Hired'          -- terminal marker, has no duration
),
stage_summary AS (
    SELECT
        stage_sequence,
        stage_name,
        COUNT(*)                                                         AS observations,
        ROUND(AVG(dwell_days), 1)                                        AS mean_days,
        PERCENTILE_CONT(0.50) WITHIN GROUP (ORDER BY dwell_days)         AS median_days,
        PERCENTILE_CONT(0.75) WITHIN GROUP (ORDER BY dwell_days)         AS p75_days,
        PERCENTILE_CONT(0.90) WITHIN GROUP (ORDER BY dwell_days)         AS p90_days,
        MAX(dwell_days)                                                  AS max_days
    FROM stage_dwell
    GROUP BY stage_sequence, stage_name
)
SELECT
    stage_sequence,
    stage_name,
    observations,
    mean_days,
    median_days,
    p75_days,
    p90_days,
    max_days,

    -- Share of the median end-to-end process this stage accounts for.
    -- This is the number that decides where to spend effort: a stage can feel
    -- slow and still be irrelevant if it only owns 5% of the elapsed time.
    ROUND(100.0 * median_days
          / NULLIF(SUM(median_days) OVER (), 0), 1)                      AS pct_of_median_process
FROM stage_summary
ORDER BY stage_sequence;


-- ===========================================================================
-- B. The same median, without ordered-set aggregates
--
-- Worth knowing: plenty of HR reporting still lands on engines that lack
-- PERCENTILE_CONT. Ranking within a partition and taking the middle row (or
-- the average of the middle two, for an even count) is fully portable.
-- ===========================================================================
WITH stage_dwell AS (
    SELECT
        e.stage_name,
        e.stage_sequence,
        (CAST(e.exited_at AS DATE) - CAST(e.entered_at AS DATE))         AS dwell_days
    FROM fct_application_stage_event e
    WHERE e.exited_at IS NOT NULL
      AND e.stage_name <> 'Hired'
),
ranked AS (
    SELECT
        stage_name,
        stage_sequence,
        dwell_days,
        ROW_NUMBER() OVER (PARTITION BY stage_name ORDER BY dwell_days)  AS rn,
        COUNT(*)     OVER (PARTITION BY stage_name)                      AS n
    FROM stage_dwell
)
SELECT
    stage_sequence,
    stage_name,
    n                                                                    AS observations,
    AVG(dwell_days)                                                      AS median_days
FROM ranked
WHERE rn IN ((n + 1) / 2, (n + 2) / 2)      -- middle row, or middle two
GROUP BY stage_sequence, stage_name, n
ORDER BY stage_sequence;


-- ===========================================================================
-- C. Is the bottleneck seasonal?
--
-- EU hiring has two predictable dead zones: the July-August holiday period and
-- the end-of-December shutdown. If the bottleneck stage is disproportionately
-- worse then, the fix is coverage planning, not a process redesign.
-- ===========================================================================
WITH stage_dwell AS (
    SELECT
        e.stage_name,
        d.month_number,
        d.month_name,
        (CAST(e.exited_at AS DATE) - CAST(e.entered_at AS DATE))         AS dwell_days
    FROM fct_application_stage_event e
    JOIN dim_date d ON d.date_key = e.entered_at
    WHERE e.exited_at IS NOT NULL
      AND e.stage_name <> 'Hired'
)
SELECT
    month_number,
    month_name,
    COUNT(*)                                                             AS observations,
    ROUND(AVG(dwell_days) FILTER (WHERE stage_name = 'Hiring Manager Review'), 1)
                                                                          AS hm_review_mean_days,
    ROUND(AVG(dwell_days) FILTER (WHERE stage_name <> 'Hiring Manager Review'), 1)
                                                                          AS all_other_stages_mean_days,
    ROUND(
        AVG(dwell_days) FILTER (WHERE stage_name = 'Hiring Manager Review')
        / NULLIF(AVG(dwell_days) FILTER (WHERE stage_name <> 'Hiring Manager Review'), 0)
    , 2)                                                                  AS hm_review_penalty_ratio
FROM stage_dwell
GROUP BY month_number, month_name
ORDER BY month_number;


-- ===========================================================================
-- D. Which hiring managers are the constraint?
--
-- Aggregate numbers hide the fact that bottlenecks are usually a minority of
-- people, not a broken process. Restricted to managers with enough volume to
-- say anything meaningful.
-- ===========================================================================
WITH hm_dwell AS (
    SELECT
        r.hiring_manager_id,
        r.job_family,
        (CAST(e.exited_at AS DATE) - CAST(e.entered_at AS DATE))         AS dwell_days
    FROM fct_application_stage_event e
    JOIN fct_application  a ON a.application_id = e.application_id
    JOIN dim_requisition  r ON r.requisition_id = a.requisition_id
    WHERE e.stage_name = 'Hiring Manager Review'
      AND e.exited_at IS NOT NULL
),
per_manager AS (
    SELECT
        hiring_manager_id,
        COUNT(*)                                                         AS reviews,
        ROUND(AVG(dwell_days), 1)                                        AS mean_review_days
    FROM hm_dwell
    GROUP BY hiring_manager_id
    HAVING COUNT(*) >= 15
)
SELECT
    hiring_manager_id,
    reviews,
    mean_review_days,
    ROUND(AVG(mean_review_days) OVER (), 1)                              AS cohort_mean_days,
    ROUND(mean_review_days - AVG(mean_review_days) OVER (), 1)           AS days_vs_cohort,
    NTILE(4) OVER (ORDER BY mean_review_days DESC)                       AS slowness_quartile
FROM per_manager
ORDER BY mean_review_days DESC;
