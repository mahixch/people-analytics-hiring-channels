-- ---------------------------------------------------------------------------
-- 05_source_effectiveness.sql
--
-- Business question:
--   We spend money across six hiring channels. Which ones are worth it?
--
-- Method:
--   A channel is not good because it sends a lot of CVs. It is good if it
--   produces hires, cheaply, fast, who accept the offer. This query puts all
--   four on one row so they can be traded off, rather than reported as four
--   separate "wins" in four separate slides.
--
--   Cost model lives in ref_source_cost: fixed cost per hire for most
--   channels, a percentage of first-year base salary for agencies, which is
--   how contingency recruiting is actually billed.
-- ---------------------------------------------------------------------------

WITH applications AS (
    SELECT
        a.application_id,
        a.source_channel,
        a.final_outcome,
        r.budgeted_base_salary_eur,
        (CAST(hired.entered_at AS DATE) - CAST(a.applied_date AS DATE))  AS time_to_hire_days
    FROM fct_application a
    JOIN dim_requisition r ON r.requisition_id = a.requisition_id
    LEFT JOIN fct_application_stage_event hired
           ON hired.application_id = a.application_id
          AND hired.stage_name     = 'Hired'
),
offers AS (
    SELECT
        a.source_channel,
        COUNT(*)                                                         AS offers_extended,
        COUNT(*) FILTER (WHERE e.stage_outcome = 'Advanced')             AS offers_accepted
    FROM fct_application_stage_event e
    JOIN fct_application a ON a.application_id = e.application_id
    WHERE e.stage_name = 'Offer Extended'
      AND e.stage_outcome <> 'In Process'
    GROUP BY a.source_channel
),
channel AS (
    SELECT
        ap.source_channel,
        COUNT(*)                                                         AS applications,
        COUNT(*) FILTER (WHERE ap.final_outcome = 'Hired')               AS hires,

        -- Cost is only incurred on an actual hire for every channel in this
        -- model, so total spend scales with hires, not with CV volume.
        SUM(
            CASE WHEN ap.final_outcome = 'Hired' THEN
                CASE c.cost_model
                    WHEN 'pct_salary' THEN ap.budgeted_base_salary_eur * c.cost_amount
                    ELSE c.cost_amount
                END
            ELSE 0 END
        )                                                                AS total_cost_eur,

        PERCENTILE_CONT(0.50) WITHIN GROUP (ORDER BY ap.time_to_hire_days)
                                                                          AS median_time_to_hire
    FROM applications ap
    JOIN ref_source_cost c ON c.source_channel = ap.source_channel
    GROUP BY ap.source_channel
)
SELECT
    ch.source_channel,
    ch.applications,
    ch.hires,
    o.offers_extended,

    -- Volume share vs outcome share. A channel whose application share far
    -- exceeds its hire share is costing recruiter screening time, not
    -- producing results.
    ROUND(100.0 * ch.applications / SUM(ch.applications) OVER (), 1)     AS pct_of_applications,
    ROUND(100.0 * ch.hires        / SUM(ch.hires)        OVER (), 1)     AS pct_of_hires,

    -- Yield: how many CVs this channel must send to produce one hire.
    ROUND(1.0 * ch.applications / NULLIF(ch.hires, 0), 1)                AS applications_per_hire,

    ROUND(100.0 * o.offers_accepted / NULLIF(o.offers_extended, 0), 1)   AS offer_accept_rate_pct,
    ch.median_time_to_hire,

    ROUND(ch.total_cost_eur, 0)                                          AS total_cost_eur,
    ROUND(ch.total_cost_eur / NULLIF(ch.hires, 0), 0)                    AS cost_per_hire_eur,

    ROUND(100.0 * ch.total_cost_eur
          / NULLIF(SUM(ch.total_cost_eur) OVER (), 0), 1)                AS pct_of_total_spend,

    -- The summary judgement: spend share minus hire share. Positive means the
    -- channel costs more than its share of the output.
    ROUND(100.0 * ch.total_cost_eur / NULLIF(SUM(ch.total_cost_eur) OVER (), 0)
          - 100.0 * ch.hires / NULLIF(SUM(ch.hires) OVER (), 0), 1)      AS spend_share_minus_hire_share
FROM channel ch
LEFT JOIN offers o ON o.source_channel = ch.source_channel
WHERE ch.source_channel <> 'Unknown'
ORDER BY cost_per_hire_eur DESC;
