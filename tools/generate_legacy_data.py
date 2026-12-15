"""Generate synthetic legacy PATIENT_VISITS rows (no real patient data, ever).

Deterministic (seeded) so tests and demos are reproducible. Injects the kinds
of defects real legacy data has, so the transform/reject path is exercised.
"""

from __future__ import annotations

import csv
import random
import sys
from datetime import datetime, timedelta

FIRST = ["Ana", "Ben", "Carla", "Dev", "Eli", "Fay", "Gus", "Hana", "Ivan", "Jo"]
LAST = ["Smith", "Lee", "Garcia", "Patel", "Nguyen", "Brown", "Okafor", "Kim", "Silva", "Cohen"]
VISITS = ["OFFICE", "CLINIC", "ER", "INPT", "TELE"]
DIAG = ["E11.9", "I10", "E78.5", "J45.909", "N18.3", "F41.1", "M54.5"]
LABS = {"A1C": ("%", 5.0, 11.0), "GLU": ("mg/dL", 70, 250), "LDL": ("mg/dL", 50, 190),
        "HGB": ("g/dL", 9, 17), "CREAT": ("mg/dL", 0.5, 3.0)}
COLUMNS = ["VisitNo", "MRN", "PatFirst", "PatLast", "PatDOB", "PatSSN", "PatGender", "VisitDate",
           "VisitType", "ProviderName", "DiagCode1", "DiagCode2", "DiagCode3", "LabCode", "LabValue", "LabUnit"]


def generate(n_patients: int = 50, seed: int = 42) -> list[dict]:
    rng = random.Random(seed)
    rows, visit_no = [], 100000
    start = datetime(2024, 1, 1)
    for i in range(n_patients):
        mrn = f"MRN{i:07d}"
        dob = datetime(1940, 1, 1) + timedelta(days=rng.randint(0, 29000))
        ssn = f"9{rng.randint(10, 99)}-{rng.randint(10, 99)}-{rng.randint(1000, 9999)}"  # 9xx: never a real SSN
        first, last, gender = rng.choice(FIRST), rng.choice(LAST), rng.choice("MF")
        for _ in range(rng.randint(1, 4)):
            visit_no += 1
            when = start + timedelta(minutes=rng.randint(0, 60 * 24 * 900))
            diags = rng.sample(DIAG, rng.randint(1, 3)) + ["", ""]
            for lab in rng.sample(list(LABS), rng.randint(1, 3)):   # one legacy row per lab result
                unit, lo, hi = LABS[lab]
                rows.append({"VisitNo": visit_no, "MRN": mrn, "PatFirst": first.upper(), "PatLast": last.upper(),
                             "PatDOB": dob.strftime("%m/%d/%Y"), "PatSSN": ssn, "PatGender": gender,
                             "VisitDate": when.strftime("%Y-%m-%d %H:%M:%S"), "VisitType": rng.choice(VISITS),
                             "ProviderName": f"Dr. {rng.choice(LAST)}", "DiagCode1": diags[0],
                             "DiagCode2": diags[1], "DiagCode3": diags[2], "LabCode": lab,
                             "LabValue": f"{rng.uniform(lo, hi):.1f}", "LabUnit": unit})
    # Inject realistic defects
    rows.append({**rows[0], "VisitNo": 999001, "PatDOB": "13/45/1980"})            # invalid date
    rows.append({**rows[1], "VisitNo": 999002, "VisitType": "WALKIN"})             # unknown visit type
    rows.append({**rows[2], "VisitNo": 999003, "LabValue": "PENDING"})             # non-numeric lab
    return rows


if __name__ == "__main__":
    out = sys.argv[1] if len(sys.argv) > 1 else "legacy_patient_visits.csv"
    with open(out, "w", newline="") as fh:
        w = csv.DictWriter(fh, fieldnames=COLUMNS)
        w.writeheader()
        w.writerows(generate())
    print(f"wrote {out}")
