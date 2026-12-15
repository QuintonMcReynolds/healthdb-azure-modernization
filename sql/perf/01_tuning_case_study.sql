/*  Tuning case study: "latest A1c for a patient" (dashboard query, ~40 calls/sec)

    PROBLEM (legacy shape)
      - Function on the column makes the predicate non-SARGable -> index scan
      - Implicit conversion: @mrn NVARCHAR vs mrn VARCHAR -> CONVERT_IMPLICIT, scan
      - SELECT * pulls every column -> key lookups

    Measure with: SET STATISTICS IO, TIME ON;  and the actual execution plan.
*/

-- BEFORE ---------------------------------------------------------------------
DECLARE @mrn NVARCHAR(20) = N'MRN0001234';
SELECT TOP (1) *
FROM clinical.observation o
JOIN clinical.patient p ON p.patient_id = o.patient_id
WHERE p.mrn = @mrn                                  -- NVARCHAR vs VARCHAR: implicit conversion
  AND YEAR(o.effective_at) >= 2025                  -- function on column: not SARGable
  AND o.loinc_code = '4548-4'                       -- Hemoglobin A1c
ORDER BY o.effective_at DESC;
-- Plan: Clustered Index Scan on observation (all partitions), warning on CONVERT_IMPLICIT.

-- AFTER ----------------------------------------------------------------------
DECLARE @mrn2 VARCHAR(20) = 'MRN0001234';           -- match the column type
SELECT TOP (1) o.value_numeric, o.value_unit, o.effective_at
FROM clinical.patient p
JOIN clinical.observation o
  ON o.patient_id = p.patient_id
 AND o.loinc_code = '4548-4'
 AND o.effective_at >= '2025-01-01'                 -- range predicate: SARGable, enables partition elimination
WHERE p.mrn = @mrn2
ORDER BY o.effective_at DESC;
-- Plan: Index Seek on uq_patient_mrn -> Index Seek on ix_observation_patient_code (covering, no lookup),
--       partitions 4-7 only. Logical reads drop from tens of thousands to single digits.

/*  Parameter sniffing note
    Patients range from 1 to 50,000 observations. If a plan compiled for a tiny
    patient is reused for a huge one, use Query Store hints rather than editing
    app code:
*/
-- EXEC sys.sp_query_store_set_hints @query_id = <id>, @query_hints = N'OPTION (OPTIMIZE FOR UNKNOWN)';
