/*  LEGACY SOURCE: "ClinicDB" on on-prem SQL Server 2014
    Deliberately reflects common legacy problems the migration must handle:
      - wide, denormalized table (patient + visit + lab data in one row)
      - dates stored as varchar, no foreign keys, heap table (no clustered index)
      - SSN stored in clear text
      - cross-database query to BillingDB and a linked server to a lab system
      - a SQL Server Agent job for nightly cleanup
    These are the instance-level and database-level dependencies that decide
    the Azure target (see docs/adr/0001-azure-sql-deployment-model.md).
*/
CREATE DATABASE ClinicDB;
GO
USE ClinicDB;
GO

CREATE TABLE dbo.PATIENT_VISITS (
    VisitNo        INT           NOT NULL,
    MRN            VARCHAR(20)   NOT NULL,
    PatFirst       VARCHAR(50)   NULL,
    PatLast        VARCHAR(50)   NULL,
    PatDOB         VARCHAR(10)   NULL,      -- 'MM/DD/YYYY' as text
    PatSSN         CHAR(11)      NULL,      -- clear text PHI
    PatGender      CHAR(1)       NULL,
    VisitDate      VARCHAR(19)   NULL,      -- 'YYYY-MM-DD HH:MM:SS' as text
    VisitType      VARCHAR(20)   NULL,
    ProviderName   VARCHAR(100)  NULL,
    DiagCode1      VARCHAR(10)   NULL,      -- repeating groups instead of a child table
    DiagCode2      VARCHAR(10)   NULL,
    DiagCode3      VARCHAR(10)   NULL,
    LabCode        VARCHAR(20)   NULL,      -- one lab per row => duplicated visit data
    LabValue       VARCHAR(20)   NULL,
    LabUnit        VARCHAR(20)   NULL
);  -- heap: no clustered index, no PK, no FKs
GO

-- Cross-database dependency (blocks Azure SQL Database; MI supports it)
CREATE VIEW dbo.vw_VisitCharges AS
SELECT v.VisitNo, v.MRN, b.ChargeAmount
FROM dbo.PATIENT_VISITS v
JOIN BillingDB.dbo.CHARGES b ON b.VisitNo = v.VisitNo;
GO

-- Linked-server dependency to an external lab system
CREATE VIEW dbo.vw_ExternalLabs AS
SELECT * FROM OPENQUERY(LABSRV, 'SELECT order_id, mrn, result FROM lab.results');
GO

-- SQL Server Agent job (Agent exists on MI and VMs, not on Azure SQL Database)
USE msdb;
GO
EXEC dbo.sp_add_job        @job_name = N'ClinicDB - nightly purge';
EXEC dbo.sp_add_jobstep    @job_name = N'ClinicDB - nightly purge', @step_name = N'purge',
                           @database_name = N'ClinicDB',
                           @command = N'DELETE FROM dbo.PATIENT_VISITS WHERE VisitDate < CONVERT(varchar(10), DATEADD(year,-7,GETDATE()), 120);';
EXEC dbo.sp_add_schedule   @schedule_name = N'nightly-0200', @freq_type = 4, @freq_interval = 1, @active_start_time = 020000;
EXEC dbo.sp_attach_schedule @job_name = N'ClinicDB - nightly purge', @schedule_name = N'nightly-0200';
EXEC dbo.sp_add_jobserver  @job_name = N'ClinicDB - nightly purge';
GO
