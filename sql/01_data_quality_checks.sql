-- ---------------------------------------------------------------------------
-- 01_data_quality_checks.sql
--
-- Run this FIRST, before any analysis.
--
-- Every ATS and HRIS extract has defects. Reporting a time-to-hire number
-- without first establishing how much of the data is usable is how analysts
-- lose credibility with a hiring manager. Each check below returns zero rows
-- when the data is clean, except the source-attribution check, which is
-- expected to return rows and is quantified rather than fixed.
-- ---------------------------------------------------------------------------


-- 1. Referential integrity: stage events pointing at applications that do not
--    exist. Expected: 0 rows.
SELECT 'orphan_stage_event' AS check_name,
       e.stage_event_id,
       e.application_id
FROM fct_application_stage_event e
LEFT JOIN fct_application a ON a.application_id = e.application_id
WHERE a.application_id IS NULL;


-- 2. Applications pointing at requisitions that do not exist. Expected: 0 rows.
SELECT 'orphan_application' AS check_name,
       a.application_id,
       a.requisition_id
FROM fct_application a
LEFT JOIN dim_requisition r ON r.requisition_id = a.requisition_id
WHERE r.requisition_id IS NULL;


-- 3. Impossible stage timing: a candidate leaving a stage before entering it.
--    Expected: 0 rows. If this ever returns rows in a real extract, the usual
--    cause is a timezone or backfill problem in the ATS, not genuine
--    time travel.
SELECT 'exit_before_entry' AS check_name,
       stage_event_id,
       application_id,
       stage_name,
       entered_at,
       exited_at
FROM fct_application_stage_event
WHERE exited_at IS NOT NULL
  AND CAST(exited_at AS DATE) < CAST(entered_at AS DATE);


-- 4. Duplicate stage records: the same application entering the same stage
--    more than once. Expected: 0 rows. Duplicates would double-count the
--    funnel, which is the single most common cause of an overstated
--    conversion rate.
SELECT 'duplicate_stage_entry' AS check_name,
       application_id,
       stage_name,
       COUNT(*) AS n
FROM fct_application_stage_event
GROUP BY application_id, stage_name
HAVING COUNT(*) > 1;


-- 5. Termination recorded before hire. Expected: 0 rows.
SELECT 'termination_before_hire' AS check_name,
       employee_id,
       original_hire_date,
       termination_date
FROM dim_employee
WHERE termination_date IS NOT NULL
  AND CAST(termination_date AS DATE) < CAST(original_hire_date AS DATE);


-- 6. Requisitions marked Filled with no hired application behind them, or
--    marked Open despite having one. Expected: 0 rows. This is a status-field
--    integrity check: ATS status is maintained by hand and drifts from reality.
SELECT 'requisition_status_mismatch' AS check_name,
       r.requisition_id,
       r.status,
       COUNT(a.application_id) FILTER (WHERE a.final_outcome = 'Hired') AS hired_count
FROM dim_requisition r
LEFT JOIN fct_application a ON a.requisition_id = r.requisition_id
GROUP BY r.requisition_id, r.status
HAVING (r.status = 'Filled' AND COUNT(a.application_id) FILTER (WHERE a.final_outcome = 'Hired') = 0)
    OR (r.status = 'Open'   AND COUNT(a.application_id) FILTER (WHERE a.final_outcome = 'Hired') > 0);


-- 7. Source attribution coverage.
--
--    This one is EXPECTED to return rows. Source is the field the whole
--    channel analysis depends on, so the share of applications missing it is
--    a stated limitation of the analysis, not a defect to quietly drop.
--    Anything above roughly 5% would make channel comparisons unsafe.
SELECT 'source_attribution_coverage' AS check_name,
       COUNT(*)                                                        AS total_applications,
       COUNT(*) FILTER (WHERE source_channel = 'Unknown')               AS missing_source,
       ROUND(100.0 * COUNT(*) FILTER (WHERE source_channel = 'Unknown')
             / COUNT(*), 2)                                             AS missing_source_pct
FROM fct_application;


-- 8. Employment event sequence integrity: an employee with more than one
--    Hire event, or with events recorded after their termination.
--    Expected: 0 rows.
WITH flagged AS (
    SELECT
        employee_id,
        COUNT(*) FILTER (WHERE event_type = 'Hire')                      AS hire_events,
        MAX(CASE WHEN event_type = 'Termination'
                 THEN CAST(effective_date AS DATE) END)                  AS term_date,
        MAX(CAST(effective_date AS DATE))                                AS last_event_date
    FROM fct_employment_event
    GROUP BY employee_id
)
SELECT 'employment_sequence_error' AS check_name,
       employee_id,
       hire_events,
       term_date,
       last_event_date
FROM flagged
WHERE hire_events <> 1
   OR (term_date IS NOT NULL AND last_event_date > term_date);
