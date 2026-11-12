"""
Test harness: run the DuckDB/PostgreSQL SQL against SQLite.

The analysis SQL in sql/ is written for DuckDB and PostgreSQL. This harness
executes the same statements against SQLite so the logic can be checked without
a server, by translating the handful of constructs SQLite lacks:

  * date subtraction           ->  julianday() difference
  * DATE 'literal'             ->  plain ISO string (SQLite compares these
                                   lexically, which is correct for ISO-8601)
  * PERCENTILE_CONT(p) WITHIN
    GROUP (ORDER BY x)         ->  a registered custom aggregate

Everything else -- CTEs, window functions, FILTER, VALUES lists, NTILE, RANK,
LEAD, FIRST_VALUE -- runs unmodified on all three engines.

Run:  python tests/run_sql_sqlite.py
"""

from __future__ import annotations

import csv
import os
import re
import sqlite3
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
RAW = os.path.join(ROOT, "data", "raw")
SQL_DIR = os.path.join(ROOT, "sql")


# ---------------------------------------------------------------------------
# Custom aggregate: continuous percentile, matching PERCENTILE_CONT semantics
# (linear interpolation between the two bracketing values).
# ---------------------------------------------------------------------------

class Percentile:
    def __init__(self):
        self.values = []
        self.p = 0.5

    def step(self, value, p):
        if value is not None:
            self.values.append(float(value))
        if p is not None:
            self.p = float(p)

    def finalize(self):
        if not self.values:
            return None
        xs = sorted(self.values)
        if len(xs) == 1:
            return xs[0]
        pos = self.p * (len(xs) - 1)
        lo = int(pos)
        hi = min(lo + 1, len(xs) - 1)
        frac = pos - lo
        return xs[lo] + (xs[hi] - xs[lo]) * frac


# ---------------------------------------------------------------------------
# Translation
# ---------------------------------------------------------------------------

DATE_LITERAL = r"DATE\s+'(\d{4}-\d{2}-\d{2})'"
CAST_DATE = r"CAST\(\s*([A-Za-z_][\w.]*)\s+AS DATE\s*\)"


def translate(sql: str) -> str:
    # 0. SQLite has no CREATE OR REPLACE VIEW. The harness builds a fresh
    #    in-memory database on each run, so a plain CREATE is equivalent.
    sql = re.sub(r"CREATE\s+OR\s+REPLACE\s+VIEW", "CREATE VIEW", sql,
                 flags=re.IGNORECASE)

    # 1. Percentiles -> custom aggregate.
    sql = re.sub(
        r"PERCENTILE_CONT\(\s*([\d.]+)\s*\)\s*WITHIN\s+GROUP\s*\(\s*ORDER\s+BY\s+([^)]+?)\s*\)",
        lambda m: f"pctl({m.group(2)}, {m.group(1)})",
        sql,
        flags=re.IGNORECASE,
    )

    # 2. "DATE 'x' - <n>" (cohort cut-offs) -> SQLite date() offset.
    sql = re.sub(
        DATE_LITERAL + r"\s*-\s*(\d+)\b",
        lambda m: f"date('{m.group(1)}', '-{m.group(2)} day')",
        sql,
        flags=re.IGNORECASE,
    )

    # 3. Date differences, in both orders of operand form.
    sql = re.sub(
        r"\(\s*" + CAST_DATE + r"\s*-\s*" + CAST_DATE + r"\s*\)",
        lambda m: f"(CAST(julianday({m.group(1)}) - julianday({m.group(2)}) AS INTEGER))",
        sql,
        flags=re.IGNORECASE,
    )
    sql = re.sub(
        DATE_LITERAL + r"\s*-\s*" + CAST_DATE,
        lambda m: f"(CAST(julianday('{m.group(1)}') - julianday({m.group(2)}) AS INTEGER))",
        sql,
        flags=re.IGNORECASE,
    )
    sql = re.sub(
        CAST_DATE + r"\s*-\s*" + CAST_DATE,
        lambda m: f"(CAST(julianday({m.group(1)}) - julianday({m.group(2)}) AS INTEGER))",
        sql,
        flags=re.IGNORECASE,
    )

    # 4. Remaining bare CAST(x AS DATE) -> the column itself (ISO strings).
    sql = re.sub(CAST_DATE, lambda m: m.group(1), sql, flags=re.IGNORECASE)

    # 5. Remaining DATE 'literal' -> plain string.
    sql = re.sub(DATE_LITERAL, lambda m: f"'{m.group(1)}'", sql, flags=re.IGNORECASE)

    return sql


def split_statements(sql: str):
    """Split on semicolons that are not inside a string literal or comment."""
    out, buf, in_str, in_comment = [], [], False, False
    i = 0
    while i < len(sql):
        ch = sql[i]
        nxt = sql[i + 1] if i + 1 < len(sql) else ""
        if in_comment:
            buf.append(ch)
            if ch == "\n":
                in_comment = False
        elif in_str:
            buf.append(ch)
            if ch == "'":
                in_str = False
        elif ch == "-" and nxt == "-":
            in_comment = True
            buf.append(ch)
        elif ch == "'":
            in_str = True
            buf.append(ch)
        elif ch == ";":
            out.append("".join(buf))
            buf = []
        else:
            buf.append(ch)
        i += 1
    if "".join(buf).strip():
        out.append("".join(buf))
    return [s for s in out if s.strip() and not all(
        line.strip().startswith("--") or not line.strip() for line in s.splitlines())]


# ---------------------------------------------------------------------------
# Load
# ---------------------------------------------------------------------------

def infer_type(values) -> str:
    """
    Infer a SQLite column type from the CSV values.

    This matters more than it looks. Without declared types every column has
    no affinity, so SQLite compares the text '1' against the integer 1 and
    finds them unequal -- which silently returns zero rows rather than an
    error. DuckDB's read_csv_auto infers types, so declaring them here keeps
    the harness faithful to the engine the SQL is written for.
    """
    seen = [v for v in values if v not in ("", None)]
    if not seen:
        return "TEXT"
    if all(re.fullmatch(r"-?\d+", v) for v in seen):
        return "INTEGER"
    if all(re.fullmatch(r"-?\d*\.?\d+(?:[eE][-+]?\d+)?", v) for v in seen):
        return "REAL"
    return "TEXT"


def convert(value: str, decl: str):
    if value == "" or value is None:
        return None
    if decl == "INTEGER":
        return int(value)
    if decl == "REAL":
        return float(value)
    return value


def load_db() -> sqlite3.Connection:
    conn = sqlite3.connect(":memory:")
    conn.create_aggregate("pctl", 2, Percentile)
    for fn in sorted(os.listdir(RAW)):
        if not fn.endswith(".csv"):
            continue
        table = fn[:-4]
        with open(os.path.join(RAW, fn), newline="", encoding="utf-8") as fh:
            rows = list(csv.DictReader(fh))
        if not rows:
            continue
        cols = list(rows[0].keys())
        types = {c: infer_type([r[c] for r in rows]) for c in cols}
        coldefs = ", ".join(f'"{c}" {types[c]}' for c in cols)
        conn.execute(f"CREATE TABLE {table} ({coldefs})")
        conn.executemany(
            f"INSERT INTO {table} VALUES ({', '.join('?' * len(cols))})",
            [[convert(r[c], types[c]) for c in cols] for r in rows],
        )
    conn.commit()
    return conn


def fmt(rows, headers, limit=12):
    if not rows:
        return "    (no rows)"
    widths = [max(len(str(h)), max((len(str(r[i])) for r in rows[:limit]), default=0))
              for i, h in enumerate(headers)]
    out = ["    " + " | ".join(str(h).ljust(w) for h, w in zip(headers, widths)),
           "    " + "-+-".join("-" * w for w in widths)]
    for r in rows[:limit]:
        out.append("    " + " | ".join(str(v).ljust(w) for v, w in zip(r, widths)))
    if len(rows) > limit:
        out.append(f"    ... {len(rows) - limit} more rows")
    return "\n".join(out)


def main():
    only = sys.argv[1] if len(sys.argv) > 1 else None
    conn = load_db()
    files = sorted(f for f in os.listdir(SQL_DIR)
                   if f.endswith(".sql") and not f.startswith("00_"))
    if only:
        files = [f for f in files if only in f]

    failures = 0
    for fn in files:
        print(f"\n{'=' * 78}\n{fn}\n{'=' * 78}")
        raw = open(os.path.join(SQL_DIR, fn), encoding="utf-8").read()
        for n, stmt in enumerate(split_statements(raw), 1):
            translated = translate(stmt)
            try:
                cur = conn.execute(translated)
                if cur.description is None:
                    # DDL (CREATE VIEW and friends) returns no result set.
                    print(f"\n  [{n}] OK -- statement executed (no result set)")
                    continue
                rows = cur.fetchall()
                headers = [d[0] for d in cur.description]
                print(f"\n  [{n}] OK -- {len(rows)} rows")
                print(fmt(rows, headers))
            except Exception as exc:
                failures += 1
                print(f"\n  [{n}] FAILED: {exc}")
                print("  ---- translated SQL ----")
                print("\n".join("  " + l for l in translated.strip().splitlines()[:40]))

    print(f"\n\n{'=' * 78}")
    print("FAILURES:" if failures else "All statements executed.", failures or "")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
