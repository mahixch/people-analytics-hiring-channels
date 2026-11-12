"""
Synthetic HR data generator for a People Analytics / HRIS portfolio project.

WHY SYNTHETIC
-------------
Real employee data cannot be published: it is special-category-adjacent personal
data under GDPR and almost always contractually confidential. Rather than use a
well-known scraped dataset, this script generates a dataset from an explicit,
documented process so that:

  1. The analysis is reproducible by anyone (fixed seed).
  2. The data model mirrors how real ATS and HRIS systems actually store data
     (event logs and effective-dated records, not flat snapshots).
  3. The limitations are knowable, because the generating process is visible.

Every relationship the analysis reports is a property of the process defined
below. The parameters are set from published recruiting and turnover benchmarks
and from the author's own HR-systems experience; they are plausible, not
measured. See README.md for the full caveat.

OUTPUT
------
data/raw/dim_requisition.csv
data/raw/dim_recruiter.csv
data/raw/fct_application.csv
data/raw/fct_application_stage_event.csv
data/raw/dim_employee.csv
data/raw/fct_employment_event.csv
data/raw/ref_source_cost.csv

Run:  python generate_hr_data.py
"""

from __future__ import annotations

import csv
import math
import os
import random
from datetime import date, timedelta

import numpy as np

SEED = 20260412
random.seed(SEED)
rng = np.random.default_rng(SEED)

OUT_DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "raw")

# --------------------------------------------------------------------------
# Reference dimensions
# --------------------------------------------------------------------------

AS_OF = date(2026, 11, 1)          # analysis cut-off
ATS_START = date(2024, 7, 1)       # ATS go-live; no application data before this
HRIS_START = date(2019, 1, 1)      # employment history reaches back further

JOB_FAMILIES = {
    # family: (share of reqs, base salary midpoint EUR, pass-rate difficulty)
    "Engineering":      (0.26, 78000, 0.80),
    "Data & Analytics": (0.11, 72000, 0.85),
    "Sales":            (0.17, 62000, 1.10),
    "Customer Success": (0.13, 48000, 1.15),
    "Operations":       (0.11, 45000, 1.15),
    "Finance":          (0.08, 60000, 0.95),
    "Marketing":        (0.08, 55000, 1.00),
    "People":           (0.06, 52000, 1.05),
}

SENIORITY = {
    "Junior": (0.26, 0.70),
    "Mid":    (0.44, 1.00),
    "Senior": (0.23, 1.38),
    "Lead":   (0.07, 1.70),
}

LOCATIONS = {
    "Dublin":      0.34,
    "Berlin":      0.24,
    "Amsterdam":   0.18,
    "Remote (EU)": 0.24,
}

# Source channel parameters.
#
#   share            share of total applications
#   p_screen         P(advance out of Applied -> Recruiter Screen)
#   p_hm             P(advance out of Recruiter Screen -> HM Review)
#   p_interview      P(advance out of HM Review -> Interview)
#   p_final          P(advance out of Interview -> Final Interview)
#   p_offer          P(advance out of Final Interview -> Offer Extended)
#   offer_accept     P(accept | Offer Extended)
#   attr_12m         P(leave within 12 months of hire)
#
# The planted story: Agency supplies volume and screens well, but converts
# poorly at offer and churns badly in year one. Referral is the mirror image
# and is under-used. Nothing in the analysis hard-codes this; it emerges.
SOURCES = {
    "Job Board":    dict(share=0.31, p_screen=0.17, p_hm=0.38, p_interview=0.44, p_final=0.52, p_offer=0.52, offer_accept=0.72, attr_12m=0.18),
    "Agency":       dict(share=0.22, p_screen=0.41, p_hm=0.46, p_interview=0.47, p_final=0.55, p_offer=0.56, offer_accept=0.55, attr_12m=0.34),
    "Sourced":      dict(share=0.18, p_screen=0.34, p_hm=0.49, p_interview=0.52, p_final=0.58, p_offer=0.62, offer_accept=0.75, attr_12m=0.15),
    "Careers Site": dict(share=0.15, p_screen=0.22, p_hm=0.43, p_interview=0.50, p_final=0.56, p_offer=0.58, offer_accept=0.80, attr_12m=0.14),
    "Referral":     dict(share=0.08, p_screen=0.52, p_hm=0.62, p_interview=0.63, p_final=0.70, p_offer=0.70, offer_accept=0.90, attr_12m=0.08),
    "University":   dict(share=0.06, p_screen=0.20, p_hm=0.40, p_interview=0.48, p_final=0.60, p_offer=0.60, offer_accept=0.85, attr_12m=0.12),
}

# Cost model (EUR per hire, realistic order of magnitude for EU tech hiring).
SOURCE_COST = {
    "Job Board":    dict(model="per_hire",  amount=600,   note="Amortised job-board subscription per hire"),
    "Agency":       dict(model="pct_salary", amount=0.20, note="Contingency fee, 20% of first-year base"),
    "Sourced":      dict(model="per_hire",  amount=1400,  note="Sourcing tooling and recruiter time"),
    "Careers Site": dict(model="per_hire",  amount=180,   note="Careers-site hosting, amortised"),
    "Referral":     dict(model="per_hire",  amount=2000,  note="Employee referral bonus"),
    "University":   dict(model="per_hire",  amount=900,   note="Campus events, amortised per hire"),
    "Unknown":      dict(model="per_hire",  amount=0,     note="Source not captured in ATS"),
}

STAGES = [
    ("Applied",               1),
    ("Recruiter Screen",      2),
    ("Hiring Manager Review", 3),
    ("Interview",             4),
    ("Final Interview",       5),
    ("Offer Extended",        6),
    ("Hired",                 7),
]

# Base dwell time (days) per stage: lognormal(mu, sigma) on days.
# Hiring Manager Review is deliberately the worst stage -- this is the
# operational bottleneck the analysis is designed to surface.
STAGE_DWELL = {
    "Applied":               (0.55, 0.50),   # time sitting in the queue before screen
    "Recruiter Screen":      (0.95, 0.55),
    "Hiring Manager Review": (1.95, 0.70),   # <- bottleneck
    "Interview":             (1.35, 0.60),
    "Final Interview":       (1.25, 0.60),
    "Offer Extended":        (1.30, 0.55),   # offer out -> decision
}

RECRUITERS = [
    ("REC-01", "Aoife Byrne",      "Dublin",      1.00),
    ("REC-02", "Lukas Hoffmann",   "Berlin",      1.12),   # slower
    ("REC-03", "Sanne de Vries",   "Amsterdam",   0.92),   # faster
    ("REC-04", "Niamh O'Sullivan", "Dublin",      0.98),
    ("REC-05", "Marco Rossi",      "Remote (EU)", 1.05),
]

TERMINATION_REASONS_VOL = [
    "Resignation - Better Opportunity",
    "Resignation - Compensation",
    "Resignation - Relocation",
    "Resignation - Manager / Team Fit",
    "Resignation - Career Change",
    "Resignation - Role Not As Expected",
]
TERMINATION_REASONS_INVOL = [
    "Performance",
    "End of Probation",
    "Redundancy",
]


# --------------------------------------------------------------------------
# Helpers
# --------------------------------------------------------------------------

def pick(d: dict) -> str:
    """Weighted pick from {key: weight} or {key: (weight, ...)}."""
    keys = list(d.keys())
    weights = [v[0] if isinstance(v, tuple) else (v["share"] if isinstance(v, dict) else v) for v in d.values()]
    total = sum(weights)
    return random.choices(keys, weights=[w / total for w in weights], k=1)[0]


def business_days_factor(d: date) -> float:
    """
    Seasonal drag on process speed.

    July/August: EU summer holidays -- interviewers and hiring managers are away.
    Late December: shutdown period.
    These are the two periods every EU recruiting team knows about, and they are
    the reason a raw year-round time-to-hire average is misleading.
    """
    if d.month in (7, 8):
        return 1.75
    if d.month == 12 and d.day >= 15:
        return 2.10
    if d.month == 1 and d.day <= 10:
        return 1.40
    return 1.00


def lognormal_days(mu: float, sigma: float, scale: float = 1.0) -> int:
    v = float(rng.lognormal(mu, sigma)) * scale
    return max(0, int(round(v)))


def add_days(d: date, n: int) -> date:
    return d + timedelta(days=n)


def iso(d) -> str:
    return d.isoformat() if d else ""


# --------------------------------------------------------------------------
# 1. Requisitions
# --------------------------------------------------------------------------

def build_requisitions(n: int = 460):
    reqs = []
    span = (AS_OF - ATS_START).days
    for i in range(1, n + 1):
        family = pick(JOB_FAMILIES)
        seniority = pick(SENIORITY)
        location = pick(LOCATIONS)
        # Requisitions open more heavily in Jan and Sep (budget cycles).
        while True:
            opened = add_days(ATS_START, int(rng.integers(0, span)))
            if opened.month in (1, 2, 9, 10):
                break
            if rng.random() < 0.55:
                break

        recruiter = random.choice([r for r in RECRUITERS if r[2] == location] or RECRUITERS)
        base_salary = JOB_FAMILIES[family][1] * SENIORITY[seniority][1]
        base_salary = int(round(base_salary * float(rng.normal(1.0, 0.07)) / 500.0) * 500)

        # Volume-hiring families genuinely run multi-opening requisitions.
        if family in ("Sales", "Customer Success", "Operations") and rng.random() < 0.35:
            openings = int(rng.choice([2, 3]))
        else:
            openings = 1

        reqs.append(dict(
            requisition_id=f"REQ-{i:04d}",
            job_title=f"{seniority} {family.replace(' & Analytics','')} {'Engineer' if family=='Engineering' else 'Specialist'}".replace("  ", " "),
            job_family=family,
            seniority=seniority,
            department=family,
            location=location,
            recruiter_id=recruiter[0],
            hiring_manager_id=f"HM-{int(rng.integers(1, 46)):03d}",
            opened_date=opened,
            openings=openings,
            budgeted_base_salary_eur=base_salary,
            status=None,       # filled in later
            filled_date=None,  # filled in later
        ))
    return reqs


# --------------------------------------------------------------------------
# 2. Applications + stage event log
# --------------------------------------------------------------------------

def build_applications(reqs):
    applications = []
    events = []
    app_seq = 0
    event_seq = 0

    for req in reqs:
        family = req["job_family"]
        difficulty = JOB_FAMILIES[family][2]
        recruiter_speed = next(r[3] for r in RECRUITERS if r[0] == req["recruiter_id"])

        # Volume of applicants depends on family and seniority.
        base_vol = {"Junior": 52, "Mid": 34, "Senior": 22, "Lead": 16}[req["seniority"]]
        if family in ("Engineering", "Data & Analytics"):
            base_vol = int(base_vol * 0.75)   # harder to attract
        if family in ("Customer Success", "Operations"):
            base_vol = int(base_vol * 1.30)
        n_apps = max(5, int(rng.normal(base_vol, base_vol * 0.25)))
        n_apps = int(n_apps * (1 + 0.6 * (req["openings"] - 1)))

        hires_made = 0
        hire_dates = []
        req_closed_on = None

        # Applications are processed in the order they arrive, so that a
        # requisition filling up genuinely closes the door on later candidates.
        arrival_lags = sorted(min(lognormal_days(2.4, 0.95), 150) for _ in range(n_apps))

        for lag in arrival_lags:
            applied = add_days(req["opened_date"], lag)
            if applied > AS_OF:
                continue
            # Once the requisition is filled, it stops accepting applications.
            if req_closed_on and applied > req_closed_on:
                continue

            app_seq += 1
            app_id = f"APP-{app_seq:06d}"

            source = pick(SOURCES)
            sp = SOURCES[source]

            # ~2.4% of records lose the source attribution -- a real and very
            # common ATS data-quality problem worth surfacing in the analysis.
            recorded_source = source if rng.random() > 0.024 else "Unknown"

            # Walk the funnel.
            cursor = applied
            final_stage = "Applied"
            final_outcome = "Rejected"
            app_events = []

            stage_probs = [
                ("Applied",               sp["p_screen"]),
                ("Recruiter Screen",      sp["p_hm"]),
                ("Hiring Manager Review", sp["p_interview"]),
                ("Interview",             sp["p_final"]),
                ("Final Interview",       sp["p_offer"]),
                ("Offer Extended",        sp["offer_accept"]),
            ]

            advanced = True
            for idx, (stage_name, p_advance) in enumerate(stage_probs):
                # If the requisition filled while this candidate was still in
                # flight, the process stops here. Real recruiters do not keep
                # interviewing against a closed req, and modelling it as a
                # late-stage offer decline would corrupt the offer-accept rate.
                if req_closed_on is not None and cursor >= req_closed_on:
                    app_events.append(dict(stage=stage_name, seq=idx + 1,
                                           entered=cursor, exited=cursor,
                                           outcome="Rejected"))
                    final_stage, final_outcome, advanced = stage_name, "Rejected", False
                    break

                mu, sigma = STAGE_DWELL[stage_name]
                scale = business_days_factor(cursor) * recruiter_speed
                if stage_name == "Hiring Manager Review":
                    # Engineering HMs are the slowest to review.
                    scale *= 1.25 if family in ("Engineering", "Data & Analytics") else 1.0
                if stage_name in ("Interview", "Final Interview") and family == "Engineering":
                    scale *= 1.30   # technical panel scheduling

                dwell = lognormal_days(mu, sigma, scale)
                exited = add_days(cursor, dwell)

                # Difficulty tilts the pass rate for harder families.
                p = p_advance
                if stage_name in ("Recruiter Screen", "Hiring Manager Review", "Interview"):
                    p = min(0.95, p / difficulty)

                in_process = exited > AS_OF
                if in_process:
                    app_events.append(dict(stage=stage_name, seq=idx + 1, entered=cursor,
                                           exited=None, outcome="In Process"))
                    final_stage, final_outcome, advanced = stage_name, "In Process", False
                    break

                roll = rng.random()
                # A small share withdraw rather than being rejected.
                withdrew = roll > p and rng.random() < 0.16
                if roll <= p:
                    outcome = "Advanced"
                else:
                    outcome = "Withdrawn" if withdrew else "Rejected"

                app_events.append(dict(stage=stage_name, seq=idx + 1, entered=cursor,
                                       exited=exited, outcome=outcome))

                if outcome != "Advanced":
                    final_stage, final_outcome, advanced = stage_name, outcome, False
                    break

                cursor = exited
            else:
                advanced = True

            hire_dt = None
            if advanced:
                if hires_made < req["openings"]:
                    hire_dt = cursor
                    app_events.append(dict(stage="Hired", seq=7, entered=cursor,
                                           exited=cursor, outcome="Hired"))
                    final_stage, final_outcome = "Hired", "Hired"
                    hires_made += 1
                    hire_dates.append(cursor)
                    if hires_made >= req["openings"]:
                        req_closed_on = cursor
                else:
                    # Accepted an offer, but the last opening went to someone
                    # who closed a day or two earlier. Rare, and real.
                    app_events[-1]["outcome"] = "Rejected"
                    final_stage, final_outcome = "Offer Extended", "Rejected"

            applications.append(dict(
                application_id=app_id,
                requisition_id=req["requisition_id"],
                candidate_id=f"CAND-{app_seq:06d}",
                source_channel=recorded_source,
                _true_source=source,          # dropped before writing
                _hire_date=hire_dt,           # dropped before writing
                applied_date=applied,
                final_stage=final_stage,
                final_outcome=final_outcome,
            ))

            for ev in app_events:
                event_seq += 1
                events.append(dict(
                    stage_event_id=f"EVT-{event_seq:07d}",
                    application_id=app_id,
                    stage_name=ev["stage"],
                    stage_sequence=ev["seq"],
                    entered_at=ev["entered"],
                    exited_at=ev["exited"],
                    stage_outcome=ev["outcome"],
                ))

        # Close out the requisition.
        if hires_made >= req["openings"]:
            req["status"] = "Filled"
            req["filled_date"] = max(hire_dates)
        elif hires_made > 0:
            req["status"] = "Partially Filled"
            req["filled_date"] = max(hire_dates)
        elif req["opened_date"] < add_days(AS_OF, -210) and rng.random() < 0.55:
            req["status"] = "Cancelled"
        else:
            req["status"] = "Open"

    return applications, events


# --------------------------------------------------------------------------
# 3. Employees and effective-dated employment events
# --------------------------------------------------------------------------

def build_employees(reqs, applications):
    """
    Two populations:
      (a) legacy employees hired 2019-2024 (pre-ATS), to give tenure depth;
      (b) employees who came through the ATS, carrying application_id so the
          recruitment and retention analyses can be joined. That join is the
          point of the whole project.
    """
    req_by_id = {r["requisition_id"]: r for r in reqs}
    employees = []
    events = []
    emp_seq = 0
    event_seq = 0

    def emit_career(emp_id, hire_date, family, seniority, location, source, attr_p, salary):
        nonlocal event_seq
        dept = family
        level = seniority
        manager = f"MGR-{int(rng.integers(1, 61)):03d}"
        fte = 1.0 if rng.random() > 0.07 else round(float(rng.choice([0.6, 0.8])), 1)
        cur_salary = salary

        def emit(eff, etype, reason="", ttype=""):
            nonlocal event_seq
            event_seq += 1
            events.append(dict(
                employment_event_id=f"EEV-{event_seq:07d}",
                employee_id=emp_id,
                effective_date=eff,
                event_type=etype,
                department=dept,
                job_family=family,
                seniority=level,
                location=location,
                manager_id=manager,
                fte=fte,
                base_salary_eur=int(cur_salary),
                termination_type=ttype,
                termination_reason=reason,
            ))

        emit(hire_date, "Hire")

        # Termination model.
        #
        # Tenure-at-exit is a mixture of two smooth components, not a hard
        # split, so the distribution has no artificial gaps:
        #   - an early-exit mode around months 8-11 (the first-year cliff that
        #     shows up in almost every real onboarding cohort), whose weight
        #     depends on hiring source;
        #   - a long right tail of ordinary later departures.
        term_date = None
        if rng.random() < attr_p:
            months = float(rng.normal(9.5, 2.9))
            months = min(max(months, 1.5), 20.0)
            term_date = add_days(hire_date, int(months * 30.4))
        elif rng.random() < 0.45:
            months = 11.0 + float(rng.gamma(shape=1.9, scale=12.0))
            term_date = add_days(hire_date, int(months * 30.4))

        # Interim events before termination / as-of.
        horizon = min(term_date or AS_OF, AS_OF)
        t = add_days(hire_date, int(rng.integers(280, 460)))
        while t < horizon:
            r = rng.random()
            if r < 0.30:
                order = ["Junior", "Mid", "Senior", "Lead"]
                if level in order and order.index(level) < 3 and rng.random() < 0.6:
                    level = order[order.index(level) + 1]
                    cur_salary *= float(rng.normal(1.14, 0.03))
                    emit(t, "Promotion")
                else:
                    cur_salary *= float(rng.normal(1.04, 0.02))
                    emit(t, "Pay Change")
            elif r < 0.42:
                new_mgr = f"MGR-{int(rng.integers(1, 61)):03d}"
                manager = new_mgr
                emit(t, "Transfer")
            else:
                cur_salary *= float(rng.normal(1.035, 0.015))
                emit(t, "Pay Change")
            t = add_days(t, int(rng.integers(300, 520)))

        if term_date and term_date <= AS_OF:
            tenure_days = (term_date - hire_date).days
            involuntary = rng.random() < (0.30 if tenure_days < 200 else 0.14)
            if involuntary:
                ttype = "Involuntary"
                reason = random.choice(TERMINATION_REASONS_INVOL)
            else:
                ttype = "Voluntary"
                reason = random.choice(TERMINATION_REASONS_VOL)
            emit(term_date, "Termination", reason, ttype)
            return term_date
        return None

    # (a) Legacy population
    legacy_n = 980
    for _ in range(legacy_n):
        emp_seq += 1
        emp_id = f"EMP-{emp_seq:05d}"
        family = pick(JOB_FAMILIES)
        seniority = pick(SENIORITY)
        location = pick(LOCATIONS)
        span = (ATS_START - HRIS_START).days
        hire_date = add_days(HRIS_START, int(rng.integers(0, span)))
        source = random.choices(
            ["Job Board", "Agency", "Sourced", "Careers Site", "Referral", "University"],
            weights=[0.30, 0.20, 0.17, 0.16, 0.11, 0.06], k=1)[0]
        attr_p = SOURCES[source]["attr_12m"]
        salary = JOB_FAMILIES[family][1] * SENIORITY[seniority][1] * float(rng.normal(0.94, 0.08))
        term = emit_career(emp_id, hire_date, family, seniority, location, source, attr_p, salary)
        employees.append(dict(
            employee_id=emp_id,
            application_id="",
            hire_source_channel=source,
            original_hire_date=hire_date,
            current_status="Terminated" if term else "Active",
            termination_date=term,
        ))

    # (b) ATS-sourced population
    hires = [a for a in applications if a["final_outcome"] == "Hired"]
    for app in hires:
        emp_seq += 1
        emp_id = f"EMP-{emp_seq:05d}"
        req = req_by_id[app["requisition_id"]]
        source = app["_true_source"]
        attr_p = SOURCES[source]["attr_12m"]
        hire_date = app["_hire_date"] or req["filled_date"] or AS_OF
        salary = req["budgeted_base_salary_eur"] * float(rng.normal(1.0, 0.05))
        term = emit_career(emp_id, hire_date, req["job_family"], req["seniority"],
                           req["location"], source, attr_p, salary)
        employees.append(dict(
            employee_id=emp_id,
            application_id=app["application_id"],
            hire_source_channel=app["source_channel"],   # the *recorded* source
            original_hire_date=hire_date,
            current_status="Terminated" if term else "Active",
            termination_date=term,
        ))

    return employees, events


# --------------------------------------------------------------------------
# Writers
# --------------------------------------------------------------------------

def write_csv(filename, rows, fields):
    os.makedirs(OUT_DIR, exist_ok=True)
    path = os.path.join(OUT_DIR, filename)
    with open(path, "w", newline="", encoding="utf-8") as fh:
        w = csv.DictWriter(fh, fieldnames=fields, extrasaction="ignore")
        w.writeheader()
        for r in rows:
            w.writerow({k: (iso(v) if isinstance(v, date) else v) for k, v in r.items()})
    print(f"  {filename:36s} {len(rows):>7,} rows")


def build_calendar(start: date, end: date):
    """
    A proper date dimension.

    Every BI model needs one: Power BI's time-intelligence functions require a
    marked date table, and having it in SQL too keeps the queries portable
    (no engine-specific date_trunc or generate_series).
    """
    rows = []
    d = start
    while d <= end:
        nxt = add_days(d, 1)
        month_start = date(d.year, d.month, 1)
        last_day = (date(d.year + (d.month // 12), (d.month % 12) + 1, 1) - timedelta(days=1))
        rows.append(dict(
            date_key=d,
            year=d.year,
            quarter=f"{d.year}-Q{(d.month - 1)//3 + 1}",
            month_number=d.month,
            month_start=month_start,
            month_end=last_day,
            year_month=f"{d.year}-{d.month:02d}",
            month_name=d.strftime("%b"),
            iso_week=d.isocalendar()[1],
            day_of_week=d.isoweekday(),
            is_weekend=1 if d.isoweekday() >= 6 else 0,
            is_month_end=1 if d == last_day else 0,
        ))
        d = nxt
    return rows


def main():
    print("Generating synthetic HR dataset (seed=%d)..." % SEED)
    reqs = build_requisitions()
    applications, events = build_applications(reqs)
    employees, emp_events = build_employees(reqs, applications)

    write_csv("dim_recruiter.csv",
              [dict(recruiter_id=r[0], recruiter_name=r[1], recruiter_location=r[2])
               for r in RECRUITERS],
              ["recruiter_id", "recruiter_name", "recruiter_location"])

    write_csv("dim_requisition.csv", reqs, [
        "requisition_id", "job_title", "job_family", "seniority", "department",
        "location", "recruiter_id", "hiring_manager_id", "opened_date",
        "openings", "budgeted_base_salary_eur", "status", "filled_date"])

    write_csv("fct_application.csv", applications, [
        "application_id", "requisition_id", "candidate_id", "source_channel",
        "applied_date", "final_stage", "final_outcome"])

    write_csv("fct_application_stage_event.csv", events, [
        "stage_event_id", "application_id", "stage_name", "stage_sequence",
        "entered_at", "exited_at", "stage_outcome"])

    write_csv("dim_employee.csv", employees, [
        "employee_id", "application_id", "hire_source_channel",
        "original_hire_date", "current_status", "termination_date"])

    write_csv("fct_employment_event.csv", emp_events, [
        "employment_event_id", "employee_id", "effective_date", "event_type",
        "department", "job_family", "seniority", "location", "manager_id",
        "fte", "base_salary_eur", "termination_type", "termination_reason"])

    write_csv("dim_date.csv",
              build_calendar(HRIS_START, date(2026, 12, 31)),
              ["date_key", "year", "quarter", "month_number", "month_start",
               "month_end", "year_month", "month_name", "iso_week",
               "day_of_week", "is_weekend", "is_month_end"])

    write_csv("ref_source_cost.csv",
              [dict(source_channel=k, cost_model=v["model"],
                    cost_amount=v["amount"], cost_note=v["note"])
               for k, v in SOURCE_COST.items()],
              ["source_channel", "cost_model", "cost_amount", "cost_note"])

    print("\nDone. CSVs written to %s" % OUT_DIR)


if __name__ == "__main__":
    main()
