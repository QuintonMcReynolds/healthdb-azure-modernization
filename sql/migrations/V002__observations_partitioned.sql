/*  V002 - Lab observations: the largest, fastest-growing table
    - Monthly range partitioning on effective_at (sliding-window archive/purge
      replaces the legacy row-by-row DELETE Agent job)
    - Clustered columnstore is NOT used: the workload is OLTP point lookups per
      patient; a rowstore clustered key on (effective_at, observation_id) aligns
      with the partition scheme and keeps inserts append-only.
*/
CREATE PARTITION FUNCTION pf_month (DATETIME2(0))
AS RANGE RIGHT FOR VALUES ('2024-01-01','2024-07-01','2025-01-01','2025-07-01','2026-01-01','2026-07-01','2027-01-01');
GO
CREATE PARTITION SCHEME ps_month AS PARTITION pf_month ALL TO ([PRIMARY]);
GO

CREATE TABLE clinical.observation (
    observation_id  BIGINT IDENTITY(1,1) NOT NULL,
    encounter_id    BIGINT        NOT NULL CONSTRAINT fk_observation_encounter REFERENCES clinical.encounter(encounter_id),
    patient_id      BIGINT        NOT NULL,          -- denormalized on purpose: hot query path is by patient
    loinc_code      VARCHAR(20)   NOT NULL,
    value_numeric   DECIMAL(18,4) NULL,
    value_unit      VARCHAR(20)   NULL,
    effective_at    DATETIME2(0)  NOT NULL,
    CONSTRAINT pk_observation PRIMARY KEY CLUSTERED (effective_at, observation_id) ON ps_month(effective_at)
) ON ps_month(effective_at);
GO

-- Partition-aligned index for "latest labs for this patient"
CREATE INDEX ix_observation_patient_code
    ON clinical.observation (patient_id, loinc_code, effective_at DESC)
    INCLUDE (value_numeric, value_unit)
    ON ps_month(effective_at);
GO

-- Sliding window: switch out the oldest partition instead of deleting millions of rows.
-- The staging table must match the source exactly (columns, clustered key, aligned
-- nonclustered indexes) and sit on the same filegroup, or SWITCH fails.
CREATE TABLE clinical.observation_archive_stage (
    observation_id  BIGINT        NOT NULL,
    encounter_id    BIGINT        NOT NULL,
    patient_id      BIGINT        NOT NULL,
    loinc_code      VARCHAR(20)   NOT NULL,
    value_numeric   DECIMAL(18,4) NULL,
    value_unit      VARCHAR(20)   NULL,
    effective_at    DATETIME2(0)  NOT NULL,
    CONSTRAINT pk_observation_archive_stage PRIMARY KEY CLUSTERED (effective_at, observation_id)
) ON [PRIMARY];
CREATE INDEX ix_stage_patient_code
    ON clinical.observation_archive_stage (patient_id, loinc_code, effective_at DESC)
    INCLUDE (value_numeric, value_unit) ON [PRIMARY];
GO

CREATE OR ALTER PROCEDURE clinical.usp_archive_oldest_observation_partition
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRAN;
        TRUNCATE TABLE clinical.observation_archive_stage;
        ALTER TABLE clinical.observation SWITCH PARTITION 1 TO clinical.observation_archive_stage;   -- metadata-only
        DECLARE @oldest DATETIME2(0) =
            (SELECT CAST(rv.value AS DATETIME2(0))
             FROM sys.partition_range_values rv
             JOIN sys.partition_functions pf ON pf.function_id = rv.function_id
             WHERE pf.name = 'pf_month' AND rv.boundary_id = 1);
        ALTER PARTITION FUNCTION pf_month() MERGE RANGE (@oldest);
    COMMIT;
    -- Next: export observation_archive_stage to cold storage (e.g., Parquet in Blob), then truncate.
END;
GO
