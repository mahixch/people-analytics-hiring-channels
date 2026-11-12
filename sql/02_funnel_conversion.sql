-- ---------------------------------------------------------------------------
-- 02_funnel_conversion.sql
--
-- Business question:
--   Where in the hiring process do we lose candidates, and is the loss
--   happening because candidates fail our bar or because we fail to close them?
--
-- Method:
--   The ATS stores one row per application per stage entered, so the funnel is
--   derived from the event log rather than from a status field on the
--   application. In-process candidates are excluded from conversion
--   denominators -- counting them as failures understates conversion, which is
--   the most common error in recruiting funnel reporting.
-- ---------------------------------------------------------------------------


-- ===========================================================================
-- A. Overall funnel
-- ===========================================================================
WITH stage_volumes AS (
    SELECT
        stage_name,
        MIN(stage_sequence)                                              AS stage_sequence,
        COUNT(DISTINCT application_id)                                   AS entered,
        COUNT(DISTINCT application_id)
            FILTER (WHERE stage_outcome IN ('Advanced', 'Hired'))        AS advanced,
        COUNT(DISTINCT application_id)
            FILTER (WHERE stage_outcome = 'Rejected')                    AS rejected,
        COUNT(DISTINCT application_id)
            FILTER (WHERE stage_outcome = 'Withdrawn')                   AS withdrawn,
        COUNT(DISTINCT application_id)
            FILTER (WHERE stage_outcome = 'In Process')                  AS in_process
    FROM fct_application_stage_event
    GROUP BY stage_name
)
SELECT
    stage_sequence,
    stage_name,
    entered,
    advanced,
    rejected,
    withdrawn,
    in_process,

    -- Conversion out of the stage, among applications whose outcome is settled.
    ROUND(100.0 * advanced / NULLIF(entered - in_process, 0), 1)         AS stage_conversion_pct,

    -- Share of the original applicant pool still alive at this stage.
    ROUND(100.0 * entered
          / NULLIF(FIRST_VALUE(entered) OVER (ORDER BY stage_sequence), 0), 2)
                                                                          AS pct_of_applicants,

    -- Of everyone lost across the whole process, what share was lost here?
    -- This is the number that tells you which stage to fix first.
    ROUND(100.0 * (rejected + withdrawn)
          / NULLIF(SUM(rejected + withdrawn) OVER (), 0), 1)              AS share_of_total_losses_pct,

    -- Withdrawals are candidate-initiated. A stage with a high withdrawal
    -- share is a candidate-experience problem, not a selectivity problem.
    ROUND(100.0 * withdrawn / NULLIF(rejected + withdrawn, 0), 1)         AS withdrawals_as_pct_of_losses
FROM stage_volumes
ORDER BY stage_sequence;


-- ===========================================================================
-- B. Funnel by source channel
--
-- Same logic, segmented. A channel that converts well early and badly late is
-- telling you something different from one that never converts at all.
-- ===========================================================================
WITH stage_volumes_by_source AS (
    SELECT
        a.source_channel,
        e.stage_name,
        MIN(e.stage_sequence)                                            AS stage_sequence,
        COUNT(DISTINCT e.application_id)                                 AS entered,
        COUNT(DISTINCT e.application_id)
            FILTER (WHERE e.stage_outcome IN ('Advanced', 'Hired'))      AS advanced,
        COUNT(DISTINCT e.application_id)
            FILTER (WHERE e.stage_outcome = 'In Process')                AS in_process
    FROM fct_application_stage_event e
    JOIN fct_application a ON a.application_id = e.application_id
    GROUP BY a.source_channel, e.stage_name
)
SELECT
    source_channel,
    stage_sequence,
    stage_name,
    entered,
    advanced,
    ROUND(100.0 * advanced / NULLIF(entered - in_process, 0), 1)         AS stage_conversion_pct,
    ROUND(100.0 * entered
          / NULLIF(FIRST_VALUE(entered) OVER (PARTITION BY source_channel
                                              ORDER BY stage_sequence), 0), 2)
                                                                          AS pct_of_channel_applicants
FROM stage_volumes_by_source
WHERE source_channel <> 'Unknown'
ORDER BY source_channel, stage_sequence;


-- ===========================================================================
-- C. Offer-stage conversion by channel
--
-- The single most decision-relevant cut: once we decide we want someone,
-- how often do they say yes? This is where sourcing spend is won or lost,
-- and it is invisible in a top-of-funnel volume report.
-- ===========================================================================
SELECT
    a.source_channel,
    COUNT(*)                                                             AS offers_extended,
    COUNT(*) FILTER (WHERE e.stage_outcome = 'Advanced')                 AS offers_accepted,
    COUNT(*) FILTER (WHERE e.stage_outcome = 'Rejected')                 AS offers_declined_or_pulled,
    COUNT(*) FILTER (WHERE e.stage_outcome = 'Withdrawn')                AS candidate_withdrew,
    ROUND(100.0 * COUNT(*) FILTER (WHERE e.stage_outcome = 'Advanced')
          / NULLIF(COUNT(*) FILTER (WHERE e.stage_outcome <> 'In Process'), 0), 1)
                                                                          AS offer_accept_rate_pct
FROM fct_application_stage_event e
JOIN fct_application a ON a.application_id = e.application_id
WHERE e.stage_name = 'Offer Extended'
GROUP BY a.source_channel
ORDER BY offer_accept_rate_pct DESC;
