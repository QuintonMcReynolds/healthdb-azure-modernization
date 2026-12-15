/*  V003 - Database security architecture
    Identity:  Microsoft Entra ID only (SQL auth disabled at the server in Terraform)
    Authz:     roles per job function; apps use managed identities, never passwords
    Row level: clinicians see only patients at their facility (RLS)
    Masking:   dynamic data masking on phi.* for non-privileged readers
    Encryption at rest: TDE with customer-managed key in Key Vault (Terraform)
    Auditing:  server audit to Log Analytics (Terraform) + SELECT audit on PHI
*/

-- Roles by job function
CREATE ROLE clinical_reader;
CREATE ROLE clinical_writer;
CREATE ROLE phi_reader;           -- unmasked identity data, tightly controlled
GRANT SELECT ON SCHEMA::clinical TO clinical_reader;
GRANT SELECT, INSERT, UPDATE ON SCHEMA::clinical TO clinical_writer;
GRANT SELECT ON SCHEMA::phi TO phi_reader;
GRANT UNMASK ON SCHEMA::phi TO phi_reader;
GO

-- App identities (Entra managed identities). Names match Terraform outputs.
-- CREATE USER [app-healthdb-api] FROM EXTERNAL PROVIDER;
-- ALTER ROLE clinical_writer ADD MEMBER [app-healthdb-api];

-- Row-level security: facility scoping via SESSION_CONTEXT set by the API
ALTER TABLE clinical.patient ADD facility_id INT NOT NULL CONSTRAINT df_patient_facility DEFAULT (1);
GO
CREATE SCHEMA security AUTHORIZATION dbo;
GO
CREATE FUNCTION security.fn_facility_predicate (@facility_id INT)
RETURNS TABLE WITH SCHEMABINDING
AS RETURN
    SELECT 1 AS allowed
    WHERE @facility_id = CAST(SESSION_CONTEXT(N'facility_id') AS INT)
       OR IS_ROLEMEMBER('db_owner') = 1;
GO
CREATE SECURITY POLICY security.facility_policy
    ADD FILTER PREDICATE security.fn_facility_predicate(facility_id) ON clinical.patient,
    ADD BLOCK  PREDICATE security.fn_facility_predicate(facility_id) ON clinical.patient AFTER INSERT
    WITH (STATE = ON);
GO

-- Database audit specification: who read identity data
-- (server audit object is created by Terraform / azurerm_mssql_database_extended_auditing_policy)
-- CREATE DATABASE AUDIT SPECIFICATION phi_access
--   FOR SERVER AUDIT [healthdb-audit]
--   ADD (SELECT ON SCHEMA::phi BY public) WITH (STATE = ON);
