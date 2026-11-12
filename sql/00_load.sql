-- ---------------------------------------------------------------------------
-- 00_load.sql  |  Load the generated CSVs into tables
--
-- Written for DuckDB (recommended: zero setup, reads CSV directly).
-- The PostgreSQL equivalent is at the bottom of this file.
--
--   pip install duckdb
--   duckdb hr.duckdb < sql/00_load.sql
--
-- Run from the repository root so the relative paths resolve.
-- ---------------------------------------------------------------------------

CREATE OR REPLACE TABLE dim_date AS
SELECT * FROM read_csv_auto('data/raw/dim_date.csv');

CREATE OR REPLACE TABLE dim_recruiter AS
SELECT * FROM read_csv_auto('data/raw/dim_recruiter.csv');

CREATE OR REPLACE TABLE dim_requisition AS
SELECT * FROM read_csv_auto('data/raw/dim_requisition.csv');

CREATE OR REPLACE TABLE fct_application AS
SELECT * FROM read_csv_auto('data/raw/fct_application.csv');

CREATE OR REPLACE TABLE fct_application_stage_event AS
SELECT * FROM read_csv_auto('data/raw/fct_application_stage_event.csv');

CREATE OR REPLACE TABLE dim_employee AS
SELECT * FROM read_csv_auto('data/raw/dim_employee.csv');

CREATE OR REPLACE TABLE fct_employment_event AS
SELECT * FROM read_csv_auto('data/raw/fct_employment_event.csv');

CREATE OR REPLACE TABLE ref_source_cost AS
SELECT * FROM read_csv_auto('data/raw/ref_source_cost.csv');


-- ---------------------------------------------------------------------------
-- PostgreSQL version
-- ---------------------------------------------------------------------------
--
-- CREATE TABLE dim_requisition (
--     requisition_id            TEXT PRIMARY KEY,
--     job_title                 TEXT,
--     job_family                TEXT,
--     seniority                 TEXT,
--     department                TEXT,
--     location                  TEXT,
--     recruiter_id              TEXT REFERENCES dim_recruiter(recruiter_id),
--     hiring_manager_id         TEXT,
--     opened_date               DATE,
--     openings                  INTEGER,
--     budgeted_base_salary_eur  INTEGER,
--     status                    TEXT,
--     filled_date               DATE
-- );
-- \copy dim_requisition FROM 'data/raw/dim_requisition.csv' WITH (FORMAT csv, HEADER true, NULL '');
--
-- ...and so on for the remaining tables. Note the NULL '' option: the
-- generator writes empty strings for missing dates, which Postgres will
-- otherwise reject when loading into a DATE column.
