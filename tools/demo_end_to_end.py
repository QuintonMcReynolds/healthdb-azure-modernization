"""Local end-to-end rehearsal of the migration (no Azure, no SQL Server needed).

legacy rows -> transform -> load target -> reconcile -> validate -> report
Uses SQLite as a stand-in for both sides so anyone can run it in seconds:
    python -m tools.demo_end_to_end
"""

from __future__ import annotations

import sqlite3
import sys

from tools.generate_legacy_data import COLUMNS, generate
from tools.transform import transform
from tools.validate_migration import compare, report


def build_source(rows):
    src = sqlite3.connect(":memory:")
    src.execute(f"CREATE TABLE PATIENT_VISITS ({', '.join(c + ' TEXT' for c in COLUMNS)})")
    src.executemany(f"INSERT INTO PATIENT_VISITS VALUES ({','.join('?' * len(COLUMNS))})",
                    [tuple(str(r[c]) for c in COLUMNS) for r in rows])
    return src


def build_target(batch):
    tgt = sqlite3.connect(":memory:")
    tgt.executescript("""
        CREATE TABLE patient (patient_id INTEGER PRIMARY KEY, mrn TEXT UNIQUE, birth_date TEXT, gender TEXT);
        CREATE TABLE encounter (encounter_id INTEGER PRIMARY KEY, legacy_visit_no INTEGER UNIQUE,
                                patient_id INTEGER REFERENCES patient, encounter_start TEXT, encounter_class TEXT);
        CREATE TABLE observation (observation_id INTEGER PRIMARY KEY, encounter_id INTEGER REFERENCES encounter,
                                  loinc_code TEXT, value_numeric REAL, effective_at TEXT);""")
    for p in batch.patients.values():
        tgt.execute("INSERT INTO patient (mrn, birth_date, gender) VALUES (?,?,?)",
                    (p["mrn"], p["birth_date"].isoformat(), p["gender"]))
    pid = dict(tgt.execute("SELECT mrn, patient_id FROM patient"))
    for e in batch.encounters.values():
        tgt.execute("INSERT INTO encounter (legacy_visit_no, patient_id, encounter_start, encounter_class) VALUES (?,?,?,?)",
                    (e["legacy_visit_no"], pid[e["mrn"]], e["encounter_start"].isoformat(sep=" "), e["encounter_class"]))
    eid = dict(tgt.execute("SELECT legacy_visit_no, encounter_id FROM encounter"))
    for o in batch.observations:
        tgt.execute("INSERT INTO observation (encounter_id, loinc_code, value_numeric, effective_at) VALUES (?,?,?,?)",
                    (eid[o["legacy_visit_no"]], o["loinc_code"], o["value_numeric"], o["effective_at"].isoformat(sep=" ")))
    tgt.commit()
    return tgt


def main() -> int:
    rows = generate(n_patients=200)
    batch = transform(rows)
    src, tgt = build_source(rows), build_target(batch)
    print(f"legacy rows: {len(rows)}  ->  patients={len(batch.patients)} encounters={len(batch.encounters)} "
          f"conditions={len(batch.conditions)} observations={len(batch.observations)} rejects={len(batch.rejects)}")
    for r in batch.rejects:
        print(f"  reject visit {r['visit_no']}: {r['reason']}")
    # visits rejected entirely (bad patient/visit data) never become encounters;
    # a visit with only a bad lab still migrates, minus that one observation
    rejected_new_visits = sum(1 for r in batch.rejects if r["visit_no"] not in batch.encounters)
    print()
    checks = compare(
        src, tgt,
        pairs={
            "encounters": ("SELECT DISTINCT VisitNo FROM PATIENT_VISITS", "SELECT legacy_visit_no FROM encounter"),
            "observations (A1C)": (
                "SELECT VisitNo, ROUND(CAST(LabValue AS REAL), 4) FROM PATIENT_VISITS "
                "WHERE LabCode='A1C' AND VisitNo NOT IN ('999001','999002','999003')",
                "SELECT e.legacy_visit_no, ROUND(o.value_numeric, 4) FROM observation o "
                "JOIN encounter e USING (encounter_id) WHERE o.loinc_code='4548-4'"),
        },
        expected_delta={"encounters": rejected_new_visits},
        orphan_checks={
            "encounter->patient": "SELECT COUNT(*) FROM encounter WHERE patient_id NOT IN (SELECT patient_id FROM patient)",
            "observation->encounter":
                "SELECT COUNT(*) FROM observation WHERE encounter_id NOT IN (SELECT encounter_id FROM encounter)",
        },
        sample_sql=("SELECT DISTINCT VisitNo FROM PATIENT_VISITS WHERE VisitNo < '999000'",
                    "SELECT MIN(VisitDate) FROM PATIENT_VISITS WHERE VisitNo = ?",
                    "SELECT encounter_start FROM encounter WHERE legacy_visit_no = ?"),
    )
    return report(checks)


if __name__ == "__main__":
    sys.exit(main())
