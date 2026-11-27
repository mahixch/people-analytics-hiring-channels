# Hiring Channel Economics — a People Analytics / HRIS project

**The question:** our fastest-growing hiring channel is also our most expensive.
Is it worth it?

**The answer:** no. The agency channel supplies **18% of hires** but consumes
**64% of a €851k recruiting budget**, and its hires leave at **32.3% within the
first year** against a company rate of **15.5%**. Correcting for that churn, an
agency hire costs **€24,532 per person still employed at twelve months** —
**6.5× the referral equivalent of €3,768**.

Recruiting reports cost-per-hire. Nobody divides it by the probability that the
person is still there.

---

## The dashboard

[![Hiring Channel Economics dashboard](powerbi/dashboard.png)](https://app.powerbi.com/view?r=eyJrIjoiNjkyNTIyZjgtMzljNi00ZDdmLWExMDktMjBkNzM4ZTQ2YmU1IiwidCI6IjUyM2UwZDBjLTg4ZGEtNDc2Ni1hZDhmLTNiNzU2MmNkMzFmNyJ9)

**[Open the live dashboard →](https://app.powerbi.com/view?r=eyJrIjoiNjkyNTIyZjgtMzljNi00ZDdmLWExMDktMjBkNzM4ZTQ2YmU1IiwidCI6IjUyM2UwZDBjLTg4ZGEtNDc2Ni1hZDhmLTNiNzU2MmNkMzFmNyJ9)**
Built in Power BI on SQL views, published to web — no sign-in required.

---

## See it in two minutes

| | |
|---|---|
| **The writeup** | [`docs/FINDINGS.md`](docs/FINDINGS.md) — question → method → finding → recommendation |
| **The SQL** | [`sql/`](sql/) — ten annotated files, start with [`08_source_quality_vs_retention.sql`](sql/08_source_quality_vs_retention.sql) |
| **The data** | [`data/generate_hr_data.py`](data/generate_hr_data.py) — synthetic, documented, reproducible |
| **The BI model** | [`sql/09_views_for_powerbi.sql`](sql/09_views_for_powerbi.sql) and [`powerbi/BUILD_WALKTHROUGH.md`](powerbi/BUILD_WALKTHROUGH.md) — why the logic lives in SQL, not DAX |

Figures exclude the 2.5% of applications with no source attribution recorded;
see [`sql/01_data_quality_checks.sql`](sql/01_data_quality_checks.sql).

---

## What this demonstrates

- **SQL** — CTEs, window functions (`LEAD`, `RANK`, `NTILE`, `FIRST_VALUE`,
  rolling frames), conditional aggregation with `FILTER`, ordered-set
  aggregates, and the effective-dated point-in-time pattern that HRIS
  reporting lives or dies on.
- **HR data modelling** — an ATS event log and an effective-dated employment
  history, modelled the way Workday and SuccessFactors actually store them,
  rather than as a flat snapshot.
- **The metrics** — time-to-fill vs time-to-hire, funnel conversion,
  stage dwell, cost per hire, headcount, rolling turnover, survival curves
  with right-censoring handled properly.
- **Analytical judgement** — small-sample suppression, stated assumptions,
  and a cost model a hiring manager can argue with.

---

## The three findings

**1. The agency channel is value-destroying at current volume.**
18% of hires, 64% of spend, 32.3% first-year attrition. €24,532 per retained
hire against €3,768 for referrals.

**2. Hiring manager review is the bottleneck, and it is seasonal.**
Median 8 days against 2–4 for every other stage — **32% of the entire median
time-to-fill sits in one queue**. In July and August it roughly doubles, to
18.9 and 16.9 days.

**3. Referrals are the best channel on every dimension and are under-used.**
Highest retention (91.2%), highest offer-accept rate among volume channels
(74.4%), second-cheapest per retained hire — and only 8.1% of applications.

Full reasoning, caveats and recommendations in [`docs/FINDINGS.md`](docs/FINDINGS.md).

---

## About the data — read this before judging the findings

**The data is synthetic. I generated it. The effects described above are
properties of a process I defined, not discoveries about a real company.**

That is a deliberate choice, not a shortcut:

- Real HR data cannot be published. It is personal data under GDPR, usually
  special-category-adjacent, and always contractually confidential. A People
  Analytics portfolio built on a real employer's attrition data would be a
  reason not to hire someone.
- The widely-circulated public HR datasets are either tiny, synthetic
  themselves without saying so, or so over-used that any analysis of them is
  indistinguishable from every other candidate's.
- Generating the data from an explicit process means the limitations are
  *knowable*. [`data/generate_hr_data.py`](data/generate_hr_data.py) states
  every parameter and every assumption in the comments.

**What this project demonstrates is the modelling, the querying and the
reasoning — not the finding.** The parameters are set from published
recruiting and turnover benchmarks and from my own HR-systems experience;
they are plausible, not measured. Any real version of this analysis would need
statistical testing of the channel effect against confounders — seniority,
department and hiring period are all correlated with both channel and
retention here, and none of them is controlled for.

---

## Running it

```bash
# 1. Generate the data (fixed seed — identical output every time)
python data/generate_hr_data.py

# 2. Load and query. DuckDB needs no server and reads the CSVs directly.
pip install duckdb
duckdb hr.duckdb < sql/00_load.sql
duckdb hr.duckdb < sql/01_data_quality_checks.sql
```

The SQL targets **DuckDB and PostgreSQL**. `sql/00_load.sql` contains the
Postgres DDL and `\copy` notes. The only engine-specific construct is
`PERCENTILE_CONT ... WITHIN GROUP`, which also works on SQL Server, Snowflake
and BigQuery; [`sql/03_stage_bottleneck.sql`](sql/03_stage_bottleneck.sql)
includes a portable median for engines without it.

```bash
# Optional: run the whole suite against SQLite, no install required
python tests/run_sql_sqlite.py
```

---

## Data model

```
dim_requisition ──┬── fct_application ──── fct_application_stage_event
                  │         │                   (the ATS event log:
dim_recruiter ────┘         │                    one row per stage entered)
                            │
                            └──> dim_employee ── fct_employment_event
                                                  (effective-dated:
ref_source_cost                                    hire, promotion, transfer,
dim_date                                           pay change, termination)
```

The join from `fct_application` to `dim_employee` is the point of the project.
Recruiting data and retention data normally live in different systems owned by
different teams, and are almost never looked at together.

| Table | Rows | What it is |
|---|---|---|
| `dim_requisition` | 460 | Open roles, Jul 2024 – Nov 2026 |
| `fct_application` | 16,709 | One row per candidate per role |
| `fct_application_stage_event` | 26,258 | One row per stage entered |
| `dim_employee` | 1,241 | Current and former employees |
| `fct_employment_event` | 4,532 | Effective-dated history from 2019 |
| `dim_date` | 2,922 | Date dimension |
| `ref_source_cost` | 7 | Channel cost model |

Deliberate imperfections, because clean data teaches nothing: **2.5% of
applications have no source attribution**, requisition status drifts from
reality, and open roles are excluded from time-to-fill — which is survivorship
bias, and is handled explicitly in
[`sql/04_time_to_hire.sql`](sql/04_time_to_hire.sql).
