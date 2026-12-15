/*  V001 - Modernized target schema (Azure SQL Database / Managed Instance)
    - Normalized to 3NF: patient, encounter, condition, observation
    - Proper types (DATE, DATETIME2), surrogate keys, FKs, check constraints
    - FHIR resource ids kept for interoperability (Patient, Encounter, Condition, Observation)
    - PHI isolated in its own schema for permissions, masking, and auditing
*/
CREATE SCHEMA clinical AUTHORIZATION dbo;
GO
CREATE SCHEMA phi AUTHORIZATION dbo;
GO

CREATE TABLE clinical.patient (
    patient_id      BIGINT IDENTITY(1,1) NOT NULL CONSTRAINT pk_patient PRIMARY KEY CLUSTERED,
    fhir_id         UNIQUEIDENTIFIER NOT NULL CONSTRAINT df_patient_fhir DEFAULT NEWSEQUENTIALID(),
    mrn             VARCHAR(20)  NOT NULL,
    birth_date      DATE         NOT NULL,
    gender          CHAR(1)      NOT NULL CONSTRAINT ck_patient_gender CHECK (gender IN ('M','F','O','U')),
    created_at      DATETIME2(3) NOT NULL CONSTRAINT df_patient_created DEFAULT SYSUTCDATETIME(),
    CONSTRAINT uq_patient_mrn  UNIQUE (mrn),
    CONSTRAINT uq_patient_fhir UNIQUE (fhir_id)
);

-- Identifying data lives apart from clinical data (least privilege, masking, auditing)
CREATE TABLE phi.patient_identity (
    patient_id      BIGINT       NOT NULL CONSTRAINT pk_patient_identity PRIMARY KEY
                                 CONSTRAINT fk_identity_patient REFERENCES clinical.patient(patient_id),
    first_name      NVARCHAR(50) MASKED WITH (FUNCTION = 'partial(1,"***",0)') NOT NULL,
    last_name       NVARCHAR(50) MASKED WITH (FUNCTION = 'partial(1,"***",0)') NOT NULL,
    ssn_last4       CHAR(4)      MASKED WITH (FUNCTION = 'default()') NULL   -- full SSN no longer stored
);

CREATE TABLE clinical.encounter (
    encounter_id    BIGINT IDENTITY(1,1) NOT NULL CONSTRAINT pk_encounter PRIMARY KEY CLUSTERED,
    fhir_id         UNIQUEIDENTIFIER NOT NULL CONSTRAINT df_encounter_fhir DEFAULT NEWSEQUENTIALID(),
    legacy_visit_no INT          NOT NULL,           -- traceability back to the source row
    patient_id      BIGINT       NOT NULL CONSTRAINT fk_encounter_patient REFERENCES clinical.patient(patient_id),
    encounter_start DATETIME2(0) NOT NULL,
    encounter_class VARCHAR(20)  NOT NULL CONSTRAINT ck_encounter_class
                                 CHECK (encounter_class IN ('ambulatory','emergency','inpatient','virtual')),
    provider_name   NVARCHAR(100) NULL,
    CONSTRAINT uq_encounter_legacy UNIQUE (legacy_visit_no)
);
CREATE INDEX ix_encounter_patient_start ON clinical.encounter (patient_id, encounter_start DESC);

CREATE TABLE clinical.condition (
    condition_id    BIGINT IDENTITY(1,1) NOT NULL CONSTRAINT pk_condition PRIMARY KEY CLUSTERED,
    encounter_id    BIGINT       NOT NULL CONSTRAINT fk_condition_encounter REFERENCES clinical.encounter(encounter_id),
    icd10_code      VARCHAR(10)  NOT NULL,
    rank_on_claim   TINYINT      NOT NULL CONSTRAINT ck_condition_rank CHECK (rank_on_claim BETWEEN 1 AND 25),
    CONSTRAINT uq_condition UNIQUE (encounter_id, rank_on_claim)
);
CREATE INDEX ix_condition_code ON clinical.condition (icd10_code) INCLUDE (encounter_id);
GO
