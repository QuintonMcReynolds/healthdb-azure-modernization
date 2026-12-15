# ADR 0001: Azure SQL Database (serverless GP) as the target, not Managed Instance or SQL on a VM

- Status: Accepted
- Date: 2026-12-15

## Context
The legacy `ClinicDB` runs on SQL Server 2014 on-premises. An assessment of `sql/legacy/01_legacy_schema.sql` found three
features that do not exist in Azure SQL Database:

| Legacy dependency | Where | Azure SQL DB support |
|---|---|---|
| Cross-database view (`BillingDB.dbo.CHARGES`) | `vw_VisitCharges` | No three-part names |
| Linked server `OPENQUERY(LABSRV, ...)` | `vw_ExternalLabs` | No linked servers |
| SQL Agent job (nightly purge) | `msdb` | No SQL Agent |

## Options
1. **SQL Server on an Azure VM**: lift-and-shift with zero code change. We still patch the OS, configure HA, and manage backups.
2. **Azure SQL Managed Instance**: near-100% compatibility (Agent, linked servers, cross-DB). The minimum footprint costs
   hundreds of dollars a month, and provisioning takes hours.
3. **Azure SQL Database**: fully managed, with built-in HA, PITR backups, and auto-tuning. Serverless can pause when idle. We
   have to replace the three dependencies above.

## Decision
Option 3, Azure SQL Database, General Purpose **serverless** (`GP_S_Gen5_1`, auto-pause 60 min). Each dependency is redesigned rather than
emulated:

- **Cross-database billing view**: billing data moves into the same database in a `billing` schema. If Billing must stay
  separate, use Elastic Query (read-only) or an API boundary. Three-part names are not supported.
- **Linked-server lab feed**: an Azure Data Factory pipeline or Function lands lab results through FHIR or HL7. The database stops
  reaching out to other servers.
- **SQL Agent purge job**: an Elastic Job, or an Azure Automation runbook that calls
  `clinical.usp_archive_oldest_observation_partition`. Partition SWITCH replaces row-by-row deletes.

## Consequences
- Lowest operational burden and cost. There is no OS to patch, and the demo costs near zero when idle.
- The three dependency rewrites become explicit work items in the runbook.
- If a future workload needs CLR, Service Broker, or many cross-DB queries, revisit this ADR in favor of Managed Instance.
