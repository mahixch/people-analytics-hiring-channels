# Power BI build — click by click

No prior modelling experience assumed. Roughly 2–3 hours for page 1, which is
the one that matters.

**Before you start:** open `powerbi/model_csv/`. Eight CSVs. These are the
output of the SQL views — all the hard logic is already done, so Power BI's
only job is to display it. You will not write any SQL in Power BI.

Jargon, once, so the rest reads clearly:

- **Table** — one CSV once it's loaded.
- **Column** — a field in a table. Already in the data.
- **Measure** — a calculation you write, like "Cost per Hire". Recalculates
  whenever you click a filter. This is the part that makes a dashboard a
  dashboard rather than a picture.
- **Relationship** — a link between two tables so filtering one filters the
  other. The thing most new models get wrong.
- **DAX** — the formula language for measures. You'll copy-paste it.

---

# Part 1 — Load the data (15 min)

**1.1** Open Power BI Desktop → **Blank report**.

**1.2** **Home** ribbon → **Get data** → **Text/CSV**.

**1.3** Navigate to `powerbi/model_csv/`, select **`dim_date.csv`**, **Open**.

**1.4** A preview window appears. Click **Load** (not Transform Data — the
data is already clean).

**1.5** Repeat 1.2–1.4 for the other seven:
`dim_source_channel.csv`, `dim_org.csv`, `vw_hires.csv`, `vw_stage_dwell.csv`,
`vw_headcount_monthly.csv`, `vw_movements_monthly.csv`, `vw_employee_tenure.csv`

> You can multi-select with Ctrl, but loading one at a time is less error-prone.

**1.6** Right panel, **Data** pane: eight tables listed.

**✅ Check:** click `vw_hires` → it should say **261 rows** at the bottom of
the screen, or expand to show 19 columns. If it's 262, Power BI read the
header as data — reload and ensure the preview shows column names in bold.

---

# Part 2 — Set up the model (25 min)

**This is the part that decides whether your numbers are right.** Slow down here.

### 2.1 Mark the date table

**2.1.1** Left edge → **Table view** (the grid icon, middle of three).

**2.1.2** Data pane → right-click **`dim_date`** → **Mark as date table** →
**Mark as date table**.

**2.1.3** Date column dropdown → **`date_key`** → **OK**.

> Why: Power BI's time calculations refuse to work properly without a table
> explicitly flagged as the calendar.

### 2.2 Build relationships

**2.2.1** Left edge → **Model view** (bottom icon of three). You'll see boxes
with auto-detected lines between them.

**2.2.2** **Delete every existing line.** Click a line → press Delete. Power BI
guesses relationships on load and its guesses here are wrong.

**2.2.3** Now create ten, by dragging the named column from the first table
onto the matching column in the second:

| # | From | To | Why |
|---|---|---|---|
| 1 | `dim_source_channel[source_channel]` | `vw_hires[source_channel]` | **load-bearing** |
| 2 | `dim_source_channel[source_channel]` | `vw_employee_tenure[source_channel]` | **load-bearing** |
| 3 | `dim_job_family[job_family]` | `vw_hires[job_family]` | slicer |
| 4 | `dim_job_family[job_family]` | `vw_employee_tenure[job_family]` | slicer |
| 5 | `dim_seniority[seniority]` | `vw_hires[seniority]` | slicer |
| 6 | `dim_seniority[seniority]` | `vw_employee_tenure[seniority]` | slicer |
| 7 | `dim_location[location]` | `vw_hires[location]` | slicer |
| 8 | `dim_location[location]` | `vw_employee_tenure[location]` | slicer |
| 9 | `dim_date[date_key]` | `vw_hires[hire_date]` | |
| 10 | `dim_date[date_key]` | `vw_stage_dwell[entered_at]` | |

> **Why each org dimension connects to both views:** same reason as the
> channel one. Cost lives in `vw_hires`, attrition in `vw_employee_tenure`. A
> job-family slicer wired only to `vw_hires` filters cost but not attrition,
> and Cost per Retained Hire quietly returns the company-wide rate.

> Don't relate `dim_date` to `vw_employee_tenure[hire_date]` as well — with
> `vw_hires` already on the date table, a date slicer would filter the
> retention cohort by hire date too, which is not what the measure means.

**2.2.4** Check each line reads **1 to many** (a `1` at the dimension end, `*`
at the view end) and the arrow points **from** dimension **to** view.
Double-click a line to inspect; set Cross-filter direction to **Single**.

> **Why relationships 1 and 2 matter so much:** cost lives in `vw_hires`,
> attrition lives in `vw_employee_tenure`. Cost per Retained Hire needs both.
> Without a shared channel dimension joining them, clicking "Agency" filters
> cost but *not* attrition — so every channel shows the company-average
> attrition of 15.5%, and the headline number is quietly wrong while looking
> entirely plausible. Part 4 has a test for exactly this.

**✅ Check:** your model shows `dim_date` and `dim_source_channel` at the
centre with lines radiating out. Seven lines, no orphans.

---

# Part 3 — Create the measures (30 min)

**3.1** Left edge → **Report view** (top icon).

**3.2** Data pane → right-click `vw_hires` → **New measure**.

**3.3** A formula bar opens. Delete what's there, paste the first measure
below, press **Enter**.

**3.4** Repeat for each. Right-click `vw_hires` → New measure each time.

> All measures go on `vw_hires` regardless of which table they read. Measures
> aren't owned by tables; keeping them together makes them findable.

```dax
Hires = COUNTROWS( vw_hires )
```

```dax
Applications =
CALCULATE(
    DISTINCTCOUNT( vw_stage_dwell[application_id] ),
    vw_stage_dwell[stage_name] = "Applied"
)
```

```dax
Applications per Hire = DIVIDE( [Applications], [Hires] )
```

```dax
Median Time to Fill = MEDIAN( vw_hires[time_to_fill_days] )
```

```dax
Median Time to Hire = MEDIAN( vw_hires[time_to_hire_days] )
```

```dax
Total Acquisition Cost = SUM( vw_hires[acquisition_cost_eur] )
```

```dax
Cost per Hire = DIVIDE( [Total Acquisition Cost], [Hires] )
```

```dax
Offer Accept Rate =
VAR Settled =
    CALCULATE(
        COUNTROWS( vw_stage_dwell ),
        vw_stage_dwell[stage_name] = "Offer Extended",
        vw_stage_dwell[stage_outcome] <> "In Process"
    )
VAR Accepted =
    CALCULATE(
        COUNTROWS( vw_stage_dwell ),
        vw_stage_dwell[stage_name] = "Offer Extended",
        vw_stage_dwell[stage_outcome] = "Advanced"
    )
RETURN DIVIDE( Accepted, Settled )
```

```dax
Observed Cohort =
CALCULATE(
    COUNTROWS( vw_employee_tenure ),
    vw_employee_tenure[observed_12m] = 1
)
```

```dax
First Year Leavers =
CALCULATE(
    SUM( vw_employee_tenure[left_within_12m] ),
    vw_employee_tenure[observed_12m] = 1
)
```

```dax
12-Month Attrition % = DIVIDE( [First Year Leavers], [Observed Cohort] )
```

```dax
12-Month Retention % = 1 - [12-Month Attrition %]
```

```dax
Cost per Retained Hire =
VAR a        = [12-Month Attrition %]
VAR Acq      = [Cost per Hire]
VAR RampLoss = AVERAGE( vw_hires[budgeted_base_salary_eur] ) * 0.25
RETURN DIVIDE( Acq + RampLoss * a, 1 - a )
```

### 3.5 Format the measures

Select each measure in the Data pane, then use the **Measure tools** ribbon:

- `12-Month Attrition %`, `12-Month Retention %`, `Offer Accept Rate` →
  **Format: Percentage**, 1 decimal
- `Cost per Hire`, `Cost per Retained Hire`, `Total Acquisition Cost` →
  **Format: Currency**, symbol **€**, 0 decimals

> Unformatted measures render as `0.155` instead of `15.5%`. It reads as
> carelessness on an otherwise careful piece of work.

---

# Part 4 — Verify before you build anything (10 min)

**Do not skip this.** You're checking the model, and a broken model produces
charts that look fine.

**4.1** Insert → **Table** visual (anywhere on the canvas).

**4.2** Drag in: `dim_source_channel[source_channel]`, then the measures
`Hires`, `Cost per Hire`, `12-Month Attrition %`, `Cost per Retained Hire`.

**4.3** Compare against these — **these are the correct answers**:

| Channel | Hires | Cost per Hire | 12-mo Attrition | Cost per Retained Hire |
|---|---:|---:|---:|---:|
| Agency | 46 | €11,839 | 32.3% | €24,532 |
| Sourced | 71 | €1,400 | 13.6% | €4,067 |
| Referral | 90 | €2,000 | 8.8% | €3,768 |
| University | 12 | €900 | 10.4% | €3,242 |
| Job Board | 24 | €600 | 12.1% | €2,966 |
| Careers Site | 12 | €180 | 10.3% | €1,987 |

**And with no channel selected, totals should read:**

| | |
|---|---|
| Hires | 261 |
| Applications | 16,709 |
| Median Time to Fill | 43 |
| Median Time to Hire | 30 |
| Cost per Hire | €3,262 |
| 12-Month Attrition % | 15.5% |
| Offer Accept Rate | 64.9% |

### If attrition shows 15.5% for every channel

That's the relationship problem. Go back to **2.2.3** and check
relationships **1 and 2**. This is the single most likely thing to go wrong,
and the whole analysis depends on it.

### If a number is close but not exact

Check you loaded from `model_csv/`, not `data/raw/`.

**4.4** Once it matches, **delete the table visual**. It was scaffolding.

---

# Part 5 — Build page 1 (45 min)

The page has one job: show that the cheapest-looking channel is the most
expensive once churn is counted.

### 5.1 KPI cards

**5.1.1** Insert → **Card** (not "Multi-row card"). Drag `Hires` into it.

**5.1.2** Repeat for four more: `Cost per Hire`, `Cost per Retained Hire`,
`12-Month Attrition %`, `Offer Accept Rate`.

**5.1.3** Arrange in a row across the top. Select all five (Ctrl+click) →
**Format** ribbon → **Align** → **Align top** → **Distribute horizontally**.

> Put `Cost per Hire` and `Cost per Retained Hire` **next to each other** and
> format them identically. €3,262 beside the real cost is the entire argument,
> made before anyone reads a chart.

### 5.2 The scatter — the centrepiece

**5.2.1** Insert → **Scatter chart**. Make it large, left two-thirds.

**5.2.2** Drag into the wells:

| Well | Field |
|---|---|
| **X Axis** | `Cost per Retained Hire` |
| **Y Axis** | `12-Month Retention %` |
| **Size** | `Hires` |
| **Legend** | `dim_source_channel[source_channel]` |

> **Values**, not Legend, is a common slip — it gives one dot instead of six.

**5.2.3** Format pane (paint-roller) → **General** → **Title** →
`Agency hires cost 6.5× more per person who stays`

> A title that states the finding beats one that names the axes. The reader
> may only read the title.

**5.2.4** Add reference lines so the quadrants mean something:
Format pane → **Analytics** (magnifying glass) → **Y-Axis Constant Line** →
Add → Value **0.845** → name it "Company average retention". Turn the data
label on.

**✅ Check:** Agency sits alone bottom-right. Everything else clusters
top-left. That separation is the finding.

### 5.3 Share of spend vs share of hires

**5.3.1** Two more measures (right-click `vw_hires` → New measure):

```dax
% of Total Spend =
DIVIDE(
    [Total Acquisition Cost],
    CALCULATE( [Total Acquisition Cost], ALL( dim_source_channel ) )
)
```

```dax
% of Hires =
DIVIDE(
    [Hires],
    CALCULATE( [Hires], ALL( dim_source_channel ) )
)
```

Format both as **Percentage**, 1 decimal.

> `ALL()` removes the channel filter, so each row compares itself to the
> whole. Without it both measures return 100% on every row.

**5.3.2** Insert → **Clustered bar chart**.
Y Axis: `dim_source_channel[source_channel]`. X Axis: both new measures.

**5.3.3** Title: `Agency: 18% of hires, 64% of spend`

**✅ Check:** Agency's two bars diverge dramatically. No other channel's do.

### 5.4 Detail table

**5.4.1** Insert → **Table**, across the bottom.

**5.4.2** Columns: `source_channel`, `Hires`, `Applications per Hire`,
`Offer Accept Rate`, `Cost per Hire`, `Cost per Retained Hire`,
`12-Month Attrition %`.

**5.4.3** Conditional formatting on the last two: Format pane → **Cell
elements** → **Background color** → On → **Diverging** off, high = red.

### 5.5 Slicers

**5.5.1** Insert → **Slicer** → drag `dim_job_family[job_family]`.

**5.5.2** Add two more: `dim_seniority[seniority]`, `dim_location[location]`.

> Take slicer fields from the **dimension** tables, never from `vw_hires`
> directly. A slicer built on `vw_hires[job_family]` filters only that table,
> so attrition ignores it and your retained-cost figures go wrong the moment
> anyone clicks.

**5.5.2b** Make seniority sort properly: Data pane → select
`dim_seniority[seniority]` → **Column tools** ribbon → **Sort by column** →
`sort_order`. Otherwise it reads Junior, Lead, Mid, Senior.

**5.5.3** Put them in a row under the KPI cards or down the right edge.

### 5.6 The synthetic-data disclosure

**5.6.1** Insert → **Text box**, small, bottom of the page:

> Synthetic data generated for demonstration. Method and limitations:
> github.com/mahixch/people-analytics-hiring-channels

**5.6.2** Make it readable — grey, 10pt. Visible, not hidden.

> This protects you. Someone who finds out later that the data was invented,
> when the dashboard didn't say so, will discount everything. Saying it plainly
> reads as integrity.

---

# Part 6 — Publish (15 min)

**6.1 Save** as `hiring-channel-economics.pbix`.

**6.2** Before publishing, click through every slicer combination once.
You're looking for blank visuals or errors on small slices.

**6.3** **Home** → **Publish** → **My workspace** → sign in if asked.

**6.4** In the browser, open the report → **File** → **Embed report** →
**Publish to web (public)** → **Create embed code** → confirm.

> ⚠️ **Publish to web makes it visible to anyone with the link.** That is the
> point here — a recruiter must be able to click without logging in. It's safe
> *because the data is synthetic*. Never use this on real employer data.

**6.5** Copy the link.

**6.6** On GitHub, open `README.md` → pencil icon → find:

```
| **Dashboard** | `powerbi/` — *(add your published Power BI link here)* |
```

Replace with:

```
| **Dashboard** | **[View the live dashboard](YOUR-LINK-HERE)** |
```

**Commit changes.**

---

# Part 7 — Page 2, if you have energy

Page 1 carries the argument. Page 2 shows operational range. Build it later
rather than delaying publication.

Spec in `DASHBOARD_SPEC.md` section 4. The key visual: a horizontal bar of
`Median Stage Dwell` by `stage_name`, **sorted by `stage_sequence`** (click the
visual's `...` → Sort axis → stage_sequence) so the process order is preserved
rather than ordered by size. Hiring Manager Review will be 2–4× every other bar.

You'll need:

```dax
Median Stage Dwell = MEDIAN( vw_stage_dwell[dwell_days] )
```

---

# If something breaks

| Symptom | Cause |
|---|---|
| Every channel shows 15.5% attrition | Relationships 1 and 2 — see 2.2.3 |
| "contains a duplicate value ... not allowed on the one side" | You're using a column that isn't unique as a dimension. Dimension tables here all have unique keys; check you picked the right table |
| A slicer changes cost but not attrition | That dimension is related to `vw_hires` only. Add the second relationship to `vw_employee_tenure` |
| Seniority sorts Junior, Lead, Mid, Senior | Sort by column not set — see 5.5.2b |
| A measure shows blank | Filter excludes everything; clear slicers |
| `Cost per Retained Hire` blank for a channel | Attrition is 100% — expected on tiny slices |
| Numbers show as `0.155` | Formatting — see 3.5 |
| Scatter shows one dot | Channel is in **Values** instead of **Legend** |
| "Can't determine relationships" | A relationship is missing or points the wrong way |

Stuck on something not listed? Tell me the exact message and what you'd just
clicked, and I'll work out what's wrong.
