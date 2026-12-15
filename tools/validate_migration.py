"""Post-migration validation: prove the target matches the source before cutover.

Checks (each returns PASS/FAIL with evidence):
  1. Row counts per entity (after expected transformations and documented rejects)
  2. Order-independent content checksums over business columns
  3. Sampled deep comparison of individual records
  4. Orphan checks (referential integrity on the target)

Works with any DB-API connection: pyodbc for SQL Server / Azure SQL in real
runs, sqlite3 in tests. Exit code is non-zero on any FAIL so it can gate a
cutover step in CI/CD.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import random
import sys
from dataclasses import dataclass


@dataclass
class Check:
    name: str
    passed: bool
    detail: str


def _rows(conn, sql: str, params: tuple = ()) -> list[tuple]:
    cur = conn.cursor()
    cur.execute(sql, params)
    return [tuple(r) for r in cur.fetchall()]


def _norm(v) -> str:
    if v is None:
        return "\x00"
    if isinstance(v, float):
        return f"{v:.4f}"
    return str(v).strip()


def table_checksum(conn, sql: str) -> tuple[int, str]:
    """XOR of per-row SHA-256 digests: independent of row order, sensitive to any value change."""
    acc = 0
    n = 0
    for row in _rows(conn, sql):
        h = hashlib.sha256("|".join(_norm(v) for v in row).encode()).digest()
        acc ^= int.from_bytes(h[:16], "big")
        n += 1
    return n, f"{acc:032x}"


def compare(source, target, pairs: dict[str, tuple[str, str]], expected_delta: dict[str, int] | None = None,
            orphan_checks: dict[str, str] | None = None, sample_sql: tuple[str, str, str] | None = None,
            sample_size: int = 25, seed: int = 7) -> list[Check]:
    """pairs: name -> (source_sql, target_sql) returning the same business columns in the same order."""
    expected_delta = expected_delta or {}
    checks: list[Check] = []
    for name, (s_sql, t_sql) in pairs.items():
        s_n, s_sum = table_checksum(source, s_sql)
        t_n, t_sum = table_checksum(target, t_sql)
        delta = expected_delta.get(name, 0)
        checks.append(Check(f"{name}: row count", s_n - delta == t_n,
                            f"source={s_n} expected_rejects={delta} target={t_n}"))
        if delta == 0:
            checks.append(Check(f"{name}: checksum", s_sum == t_sum, f"source={s_sum[:12]} target={t_sum[:12]}"))

    for name, sql in (orphan_checks or {}).items():
        orphans = _rows(target, sql)[0][0]
        checks.append(Check(f"orphans: {name}", orphans == 0, f"{orphans} orphan rows"))

    if sample_sql:
        keys_sql, s_row_sql, t_row_sql = sample_sql
        keys = [k[0] for k in _rows(source, keys_sql)]
        random.Random(seed).shuffle(keys)
        mismatches = []
        for k in keys[:sample_size]:
            s = [_norm(v) for v in (_rows(source, s_row_sql, (k,)) or [()])[0]]
            t = [_norm(v) for v in (_rows(target, t_row_sql, (k,)) or [()])[0]]
            if s != t:
                mismatches.append(k)
        checks.append(Check("sampled deep compare", not mismatches,
                            f"{min(sample_size, len(keys))} sampled, mismatched keys: {mismatches[:10]}"))
    return checks


def report(checks: list[Check]) -> int:
    width = max(len(c.name) for c in checks)
    for c in checks:
        print(f"{'PASS' if c.passed else 'FAIL'}  {c.name:<{width}}  {c.detail}")
    failed = sum(not c.passed for c in checks)
    print(f"\n{len(checks) - failed}/{len(checks)} checks passed")
    return 1 if failed else 0


def main(argv=None) -> int:  # pragma: no cover - thin CLI over compare()
    ap = argparse.ArgumentParser(description="Validate a migration before cutover")
    ap.add_argument("--source", required=True, help="ODBC connection string for the legacy DB")
    ap.add_argument("--target", required=True, help="ODBC connection string for Azure SQL")
    ap.add_argument("--spec", required=True, help="JSON file with pairs / expected_delta / orphan_checks")
    a = ap.parse_args(argv)
    import pyodbc
    spec = json.load(open(a.spec))
    checks = compare(pyodbc.connect(a.source), pyodbc.connect(a.target),
                     {k: tuple(v) for k, v in spec["pairs"].items()},
                     spec.get("expected_delta"), spec.get("orphan_checks"))
    return report(checks)


if __name__ == "__main__":
    sys.exit(main())
