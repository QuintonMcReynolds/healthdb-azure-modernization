"""Transform legacy PATIENT_VISITS rows into the normalized target model.

One wide legacy row (patient + visit + up to 3 diagnoses + 1 lab) becomes:
  patient, patient_identity, encounter, condition(s), observation

Bad rows are not silently dropped: they go to a reject list with a reason, so
the migration report can show exactly what did not move and why.
"""

from __future__ import annotations

from dataclasses import dataclass, field
from datetime import date, datetime

VISIT_CLASS = {"OFFICE": "ambulatory", "CLINIC": "ambulatory", "ER": "emergency",
               "ED": "emergency", "INPT": "inpatient", "ADMIT": "inpatient", "TELE": "virtual"}
# Legacy lab codes -> LOINC
LAB_TO_LOINC = {"A1C": "4548-4", "GLU": "2345-7", "LDL": "13457-7", "HGB": "718-7", "CREAT": "2160-0"}


@dataclass
class Batch:
    patients: dict[str, dict] = field(default_factory=dict)      # keyed by MRN
    identities: dict[str, dict] = field(default_factory=dict)
    encounters: dict[int, dict] = field(default_factory=dict)    # keyed by legacy VisitNo
    conditions: list[dict] = field(default_factory=list)
    observations: list[dict] = field(default_factory=list)
    rejects: list[dict] = field(default_factory=list)


def parse_dob(s: str | None) -> date:
    return datetime.strptime((s or "").strip(), "%m/%d/%Y").date()


def parse_visit(s: str | None) -> datetime:
    return datetime.strptime((s or "").strip(), "%Y-%m-%d %H:%M:%S")


def ssn_last4(ssn: str | None) -> str | None:
    digits = "".join(c for c in (ssn or "") if c.isdigit())
    return digits[-4:] if len(digits) == 9 else None


def transform(rows: list[dict]) -> Batch:
    b = Batch()
    seen_conditions: set[tuple[int, str]] = set()
    for r in rows:
        try:
            mrn = (r["MRN"] or "").strip().upper()
            if not mrn:
                raise ValueError("missing MRN")
            dob = parse_dob(r["PatDOB"])
            if dob > date.today():
                raise ValueError("birth date in the future")
            visit_at = parse_visit(r["VisitDate"])
            vclass = VISIT_CLASS.get((r["VisitType"] or "").strip().upper())
            if vclass is None:
                raise ValueError(f"unknown visit type {r['VisitType']!r}")
        except (ValueError, KeyError) as e:
            b.rejects.append({"visit_no": r.get("VisitNo"), "reason": str(e)})
            continue

        gender = (r["PatGender"] or "U").strip().upper()[:1]
        b.patients.setdefault(mrn, {"mrn": mrn, "birth_date": dob,
                                    "gender": gender if gender in "MFOU" else "U"})
        b.identities.setdefault(mrn, {"mrn": mrn, "first_name": (r["PatFirst"] or "").strip().title(),
                                      "last_name": (r["PatLast"] or "").strip().title(),
                                      "ssn_last4": ssn_last4(r["PatSSN"])})
        visit_no = int(r["VisitNo"])
        b.encounters.setdefault(visit_no, {"legacy_visit_no": visit_no, "mrn": mrn,
                                           "encounter_start": visit_at, "encounter_class": vclass,
                                           "provider_name": (r["ProviderName"] or "").strip() or None})
        for rank, col in enumerate(("DiagCode1", "DiagCode2", "DiagCode3"), start=1):
            code = (r.get(col) or "").strip().upper().replace(".", "")
            if code and (visit_no, code) not in seen_conditions:   # legacy repeats diagnoses per lab row
                seen_conditions.add((visit_no, code))
                b.conditions.append({"legacy_visit_no": visit_no, "icd10_code": code, "rank_on_claim": rank})

        lab = (r.get("LabCode") or "").strip().upper()
        if lab:
            loinc = LAB_TO_LOINC.get(lab)
            try:
                value = float(r["LabValue"])
            except (TypeError, ValueError):
                value = None
            if loinc is None or value is None:
                b.rejects.append({"visit_no": visit_no, "reason": f"unmappable lab {lab}={r.get('LabValue')!r}"})
            else:
                b.observations.append({"legacy_visit_no": visit_no, "mrn": mrn, "loinc_code": loinc,
                                       "value_numeric": value, "value_unit": (r.get("LabUnit") or "").strip(),
                                       "effective_at": visit_at})
    return b
