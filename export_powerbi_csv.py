"""
Export the Power BI view layer as CSV files.

Why this exists: connecting Power BI to DuckDB means ODBC drivers and
connection strings, which is a lot of setup for no analytical benefit. The
views in sql/09_views_for_powerbi.sql define the model; this script runs them
and writes each result to CSV so Power BI can load them with Get Data > Text/CSV.

The SQL remains the source of truth. These CSVs are its output, not a
replacement for it.

Run:  python tests/export_powerbi_csv.py
Out:  powerbi/model_csv/*.csv
"""

from __future__ import annotations

import csv
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from run_sql_sqlite import load_db, translate, split_statements  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "powerbi", "model_csv")

# The model: five fact/bridge views plus two conformed dimensions, and the
# date dimension copied straight across.
VIEWS = [
    "dim_source_channel",
    "dim_job_family",
    "dim_seniority",
    "dim_location",
    "vw_hires",
    "vw_stage_dwell",
    "vw_headcount_monthly",
    "vw_movements_monthly",
    "vw_employee_tenure",
]


def main():
    os.makedirs(OUT, exist_ok=True)
    conn = load_db()

    # Build the views.
    created = 0
    for stmt in split_statements(open(os.path.join(ROOT, "sql", "09_views_for_powerbi.sql"),
                                      encoding="utf-8").read()):
        t = translate(stmt)
        if "CREATE VIEW" not in t.upper():
            continue
        try:
            conn.execute(t)
            created += 1
        except Exception as exc:
            print(f"  ! failed to create a view: {exc}")

    print(f"Created {created} views.\n")

    for name in VIEWS + ["dim_date"]:
        cur = conn.execute(f"SELECT * FROM {name}")
        rows = cur.fetchall()
        headers = [d[0] for d in cur.description]
        path = os.path.join(OUT, f"{name}.csv")
        with open(path, "w", newline="", encoding="utf-8-sig") as fh:
            # utf-8-sig: Power BI's CSV import guesses encoding and mangles
            # non-ASCII without the BOM.
            w = csv.writer(fh)
            w.writerow(headers)
            w.writerows(rows)
        print(f"  {name + '.csv':30s} {len(rows):>7,} rows  x {len(headers)} cols")

    print(f"\nWritten to {OUT}")


if __name__ == "__main__":
    main()
