import sqlite3
from pathlib import Path

import pytest

from tools.generate_legacy_data import generate
from tools.migrate_schema import DriftError, discover, plan, split_batches
from tools.transform import ssn_last4, transform
from tools.validate_migration import compare

ROOT = Path(__file__).resolve().parent.parent


# --- transform ---------------------------------------------------------------
@pytest.fixture(scope="module")
def batch():
    return transform(generate(n_patients=30))


def test_one_patient_per_mrn(batch):
    assert len(batch.patients) == 30


def test_defects_rejected_with_reasons(batch):
    reasons = " | ".join(r["reason"] for r in batch.rejects)
    assert "does not match format" in reasons          # invalid DOB
    assert "unknown visit type" in reasons
    assert "unmappable lab" in reasons


def test_full_ssn_never_kept(batch):
    for ident in batch.identities.values():
        assert ident["ssn_last4"] is None or len(ident["ssn_last4"]) == 4


def test_ssn_last4():
    assert ssn_last4("912-34-5678") == "5678"
    assert ssn_last4("12-34") is None


def test_conditions_deduplicated_across_lab_rows(batch):
    keys = [(c["legacy_visit_no"], c["icd10_code"]) for c in batch.conditions]
    assert len(keys) == len(set(keys))


def test_icd10_and_loinc_normalized(batch):
    assert all("." not in c["icd10_code"] for c in batch.conditions)
    assert {o["loinc_code"] for o in batch.observations} <= {"4548-4", "2345-7", "13457-7", "718-7", "2160-0"}


# --- validation ----------------------------------------------------------------
def _db(rows):
    conn = sqlite3.connect(":memory:")
    conn.execute("CREATE TABLE p (mrn TEXT, dob TEXT)")
    conn.executemany("INSERT INTO p VALUES (?, ?)", rows)
    return conn


PAIRS = {"patients": ("SELECT mrn, dob FROM p", "SELECT mrn, dob FROM p")}


def test_validation_passes_when_identical():
    rows = [("MRN1", "1980-01-01"), ("MRN2", "1990-02-02")]
    checks = compare(_db(rows), _db(list(reversed(rows))), PAIRS)   # order must not matter
    assert all(c.passed for c in checks)


def test_validation_catches_changed_value():
    src = _db([("MRN1", "1980-01-01"), ("MRN2", "1990-02-02")])
    tgt = _db([("MRN1", "1980-01-01"), ("MRN2", "1990-02-03")])
    checks = {c.name: c.passed for c in compare(src, tgt, PAIRS)}
    assert checks["patients: row count"] and not checks["patients: checksum"]


def test_validation_catches_missing_row_and_orphans():
    src = _db([("MRN1", "1980-01-01"), ("MRN2", "1990-02-02")])
    tgt = _db([("MRN1", "1980-01-01")])
    tgt.execute("CREATE TABLE e (mrn TEXT)")
    tgt.execute("INSERT INTO e VALUES ('MRN9')")
    checks = {c.name: c.passed for c in compare(
        src, tgt, PAIRS, orphan_checks={"encounter->patient":
                                        "SELECT COUNT(*) FROM e WHERE mrn NOT IN (SELECT mrn FROM p)"})}
    assert not checks["patients: row count"] and not checks["orphans: encounter->patient"]


def test_expected_rejects_are_accounted_for():
    src = _db([("MRN1", "1980-01-01"), ("BAD", "13/45/1980")])
    tgt = _db([("MRN1", "1980-01-01")])
    checks = {c.name: c.passed for c in compare(src, tgt, PAIRS, expected_delta={"patients": 1})}
    assert checks["patients: row count"]


# --- schema migrations ---------------------------------------------------------
def test_repo_migrations_are_well_formed():
    migs = discover(ROOT / "sql" / "migrations")
    assert [v for v, *_ in migs] == sorted(v for v, *_ in migs)
    assert all(split_batches(p.read_text()) for _, _, p, _ in migs)


def test_split_batches_on_go_only():
    sql = "SELECT 1;\nGO\nSELECT 'GOOD';\n  go  \nSELECT 3;"
    assert split_batches(sql) == ["SELECT 1;", "SELECT 'GOOD';", "SELECT 3;"]


def test_drift_detection(tmp_path):
    (tmp_path / "V001__init.sql").write_text("SELECT 1;")
    migs = discover(tmp_path)
    assert plan(migs, {}) == migs
    with pytest.raises(DriftError):
        plan(migs, {1: "0" * 64})
    assert plan(migs, {1: migs[0][3]}) == []
