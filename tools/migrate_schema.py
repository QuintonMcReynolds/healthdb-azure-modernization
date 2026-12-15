"""Versioned schema migrations (Flyway-style) for SQL Server / Azure SQL.

- Scripts in sql/migrations named V###__description.sql run once, in order.
- Each applied script's SHA-256 is recorded in dbo.schema_version.
- If an already-applied script is edited later, the run FAILS (drift detection):
  fix forward with a new V### script instead of rewriting history.
- T-SQL batches are split on lines containing only GO.
- --dry-run prints the plan without touching the database (used in PR checks).
"""

from __future__ import annotations

import argparse
import hashlib
import re
import sys
from pathlib import Path

NAME_RE = re.compile(r"^V(\d{3})__([A-Za-z0-9_]+)\.sql$")
GO_RE = re.compile(r"^\s*GO\s*$", re.IGNORECASE | re.MULTILINE)

VERSION_TABLE_DDL = """
IF OBJECT_ID('dbo.schema_version') IS NULL
CREATE TABLE dbo.schema_version (
    version     INT           NOT NULL PRIMARY KEY,
    description NVARCHAR(200) NOT NULL,
    checksum    CHAR(64)      NOT NULL,
    applied_at  DATETIME2(0)  NOT NULL DEFAULT SYSUTCDATETIME()
)"""


class DriftError(RuntimeError):
    pass


def discover(folder: Path) -> list[tuple[int, str, Path, str]]:
    out = []
    for p in sorted(folder.glob("V*.sql")):
        m = NAME_RE.match(p.name)
        if not m:
            raise ValueError(f"bad migration file name: {p.name}")
        out.append((int(m.group(1)), m.group(2).replace("_", " "), p,
                    hashlib.sha256(p.read_bytes()).hexdigest()))
    versions = [v for v, *_ in out]
    if len(versions) != len(set(versions)):
        raise ValueError("duplicate migration version numbers")
    return out


def split_batches(sql: str) -> list[str]:
    return [b.strip() for b in GO_RE.split(sql) if b.strip()]


def plan(migrations, applied: dict[int, str]) -> list[tuple[int, str, Path, str]]:
    pending = []
    for v, desc, path, checksum in migrations:
        if v in applied:
            if applied[v] != checksum:
                raise DriftError(f"V{v:03d} was changed after it was applied "
                                 f"(db={applied[v][:12]} file={checksum[:12]}). Add a new migration instead.")
        else:
            pending.append((v, desc, path, checksum))
    return pending


def applied_versions(conn) -> dict[int, str]:
    cur = conn.cursor()
    cur.execute(VERSION_TABLE_DDL)
    cur.execute("SELECT version, checksum FROM dbo.schema_version")
    return {int(v): c for v, c in cur.fetchall()}


def apply(conn, pending) -> None:
    for v, desc, path, checksum in pending:
        cur = conn.cursor()
        for batch in split_batches(path.read_text()):
            cur.execute(batch)
        cur.execute("INSERT INTO dbo.schema_version (version, description, checksum) VALUES (?, ?, ?)",
                    (v, desc, checksum))
        conn.commit()
        print(f"applied V{v:03d} {desc}")


def main(argv=None) -> int:  # pragma: no cover
    ap = argparse.ArgumentParser()
    ap.add_argument("--conn", help="ODBC connection string (Entra auth: Authentication=ActiveDirectoryDefault)")
    ap.add_argument("--dir", default="sql/migrations")
    ap.add_argument("--dry-run", action="store_true")
    a = ap.parse_args(argv)
    migrations = discover(Path(a.dir))
    if a.dry_run:
        for v, desc, path, _ in migrations:
            print(f"V{v:03d} {desc}: {len(split_batches(path.read_text()))} batches")
        return 0
    import pyodbc
    conn = pyodbc.connect(a.conn, autocommit=False)
    pending = plan(migrations, applied_versions(conn))
    if not pending:
        print("schema is up to date")
    apply(conn, pending)
    return 0


if __name__ == "__main__":
    sys.exit(main())
