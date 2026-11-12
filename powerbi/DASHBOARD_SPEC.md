# Power BI build spec

Two pages. Build page 1 first — it carries the headline finding and is the one
a hiring manager will actually look at. Page 2 is the operational detail.
A third page is sketched at the end; skip it if time is short.

---

## 1. Model

Import the views from
[`sql/09_views_for_powerbi.sql`](../sql/09_views_for_powerbi.sql), not the raw
tables. Point-in-time headcount, stage dwell and censored tenure are already
resolved there.

```
                    dim_date
                        │
        ┌───────────────┼───────────────┬──────────────────┐
        │               │               │                  │
   vw_hires      vw_stage_dwell   vw_headcount_monthly  vw_employee_tenure
        │               │               │                  │
        └───────┬───────┘               └────────┬─────────┘
                │                                │
       dim_source_channel ──────────────────────┘
                │
             dim_org
```

**Set up, in this order:**

1. Mark `dim_date` as the date table (`date_key`).
2. Relate `dim_source_channel[source_channel]` one-to-many to
   `vw_hires[source_channel]` and `vw_employee_tenure[source_channel]`.
   **This one is load-bearing** — without it a channel slicer filters hires but
   not employees, and cost-per-retained-hire returns the company-wide attrition
   rate for every channel. It will look plausible and be wrong.
3. Relate `dim_org` to the org columns on each fact view.
4. Date relationships: one active per fact.
   `vw_hires[hire_date]`, `vw_stage_dwell[entered_at]`,
   `vw_headcount_monthly[snapshot_date]`, `vw_employee_tenure[hire_date]`.
   For alternates (`req_opened_date`, `applied_date`, `termination_date`) use
   `USERELATIONSHIP` inside a measure rather than adding a second date table.
5. Hide every key column and every raw numeric column that a measure covers.

---

## 2. Measures

```dax
Hires = COUNTROWS( vw_hires )

Applications =
CALCULATE(
    DISTINCTCOUNT( vw_stage_dwell[application_id] ),
    vw_stage_dwell[stage_name] = "Applied"
)

Applications per Hire = DIVIDE( [Applications], [Hires] )

Median Time to Fill = MEDIAN( vw_hires[time_to_fill_days] )
Median Time to Hire = MEDIAN( vw_hires[time_to_hire_days] )
Median Stage Dwell  = MEDIAN( vw_stage_dwell[dwell_days] )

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

Total Acquisition Cost = SUM( vw_hires[acquisition_cost_eur] )
Cost per Hire = DIVIDE( [Total Acquisition Cost], [Hires] )

-- Censoring is enforced here, once, so no visual can bypass it.
Observed Cohort =
CALCULATE(
    COUNTROWS( vw_employee_tenure ),
    vw_employee_tenure[observed_12m] = 1
)

First Year Leavers =
CALCULATE(
    SUM( vw_employee_tenure[left_within_12m] ),
    vw_employee_tenure[observed_12m] = 1
)

12-Month Attrition % = DIVIDE( [First Year Leavers], [Observed Cohort] )

12-Month Retention % = 1 - [12-Month Attrition %]

-- Expected cost of ending up with one person still employed at 12 months.
-- If each hire leaves with probability a, you run 1/(1-a) hires to retain one.
Cost per Retained Hire =
VAR a        = [12-Month Attrition %]
VAR Acq      = [Cost per Hire]
VAR RampLoss = AVERAGE( vw_hires[budgeted_base_salary_eur] ) * 0.25
RETURN DIVIDE( Acq + RampLoss * a, 1 - a )

Cost Inflation vs Nominal = DIVIDE( [Cost per Retained Hire], [Cost per Hire] )

Headcount = SUM( vw_headcount_monthly[headcount] )

-- Rolling 12-month turnover. Dividing by a single point-in-time headcount
-- instead of the trailing average distorts the rate badly in any org that is
-- growing or shrinking.
Rolling 12M Turnover % =
VAR Leavers =
    CALCULATE(
        SUM( vw_movements_monthly[leavers] ),
        DATESINPERIOD( dim_date[date_key], MAX( dim_date[date_key] ), -12, MONTH )
    )
VAR AvgHeadcount =
    CALCULATE(
        AVERAGEX( VALUES( vw_headcount_monthly[year_month] ), [Headcount] ),
        DATESINPERIOD( dim_date[date_key], MAX( dim_date[date_key] ), -12, MONTH )
    )
RETURN DIVIDE( Leavers, AvgHeadcount )

-- Suppress slices too small to interpret. Wrap any channel-level visual in
-- this; a median built on four hires does not belong on a dashboard.
Attrition % (suppressed) =
IF( [Observed Cohort] >= 30, [12-Month Attrition %] )
```

---

## 3. Page 1 — Hiring Channel Economics

**The one-sentence job of this page:** show that the cheapest-looking channel
is the most expensive once churn is counted.

**KPI row (five cards):**
Total Hires · Cost per Hire · **Cost per Retained Hire** · 12-Month Attrition %
· Offer Accept Rate

Give the two cost cards the same formatting and put them side by side. The
gap between them *is* the finding.

**Main visual — scatter, the centrepiece:**
- X: `Cost per Retained Hire`
- Y: `12-Month Retention %`
- Bubble size: `Hires`
- Legend: `dim_source_channel[source_channel]`

Agency lands bottom-right, alone — expensive and low-retention. Everything
else clusters top-left. One picture, whole argument. Add constant lines at the
company average on both axes to make the quadrants explicit.

**Supporting bar — "share of spend vs share of hires":**
Clustered bar by channel with two series: `% of Total Spend` and `% of Hires`.
Agency's two bars diverge by 46 points; nothing else does.

**Table (bottom):** channel · applications · hires · applications per hire ·
offer accept % · cost per hire · **cost per retained hire** · 12-month
attrition %. Conditional formatting on the last two columns, red high.

**Slicers:** date range (hire date), job family, seniority, location.

---

## 4. Page 2 — Funnel and Time to Fill

**KPI row:** Median Time to Fill · Median Time to Hire · Sourcing Lag
(the difference) · Applications per Hire · Open Reqs > 90 Days

**Funnel visual:** stages ordered by `stage_sequence`, measuring distinct
applications. Label each step with stage conversion %, not just volume.

**Bottleneck bar (the money visual on this page):**
Horizontal bar, `Median Stage Dwell` by `stage_name`, sorted by
`stage_sequence` rather than by value so the process order is preserved.
Hiring Manager Review will be two to four times every other bar.

Add a second series for P90 as a lighter overlay — the spread is the argument
for an SLA, not the median.

**Seasonality line:** `Median Stage Dwell` by month number, two lines —
Hiring Manager Review against all other stages. The July/August divergence is
the whole point, so annotate it directly on the chart.

**Hiring manager scatter:** reviews (X) against mean review days (Y), one
point per manager, filtered to managers with 15+ reviews. Shows the constraint
is a dozen people, not the process.

---

## 5. Page 3 — Retention (optional)

Build only if pages 1 and 2 are finished and polished.

Survival curve (line: tenure milestone vs % still employed, with the eligible
cohort size on the tooltip), tenure-band bar for when leavers go,
voluntary/involuntary split, and termination reasons for first-year exits.

---

## 6. Before you publish

- [ ] Every channel visual respects the 30-employee suppression rule.
- [ ] Cost per Retained Hire changes when you click a channel. If it doesn't,
      the `dim_source_channel` relationship is wrong — check step 2 above.
- [ ] Tooltips carry the denominator. A rate without an *n* is not reportable.
- [ ] A text box on page 1 states the data is synthetic, in the first screen,
      not buried in a tooltip.
- [ ] Page loads with no slicer applied and tells the story unfiltered.
- [ ] Alt text on the two headline visuals.
