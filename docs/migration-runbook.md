# Migration runbook: ClinicDB (SQL Server 2014) → Azure SQL Database

The runbook is written as it would be for a production cutover. Each phase has an owner, an exit criterion, and a rollback.

## Phase 0: Assessment
- [ ] Run Azure Migrate or the **Data Migration Assistant** against `ClinicDB`, and record the blocking issues. Expected: the
      linked server, the cross-DB view, and the SQL Agent job (see ADR 0001).
- [ ] Inventory consumers. Check connection strings in app config, SSIS packages, reports, and `sys.dm_exec_sessions` sampled
      over 2 weeks (`program_name`, `host_name`, `login_name`).
- [ ] Baseline the workload. Capture the top 50 queries by CPU and duration from Query Store (`sql/ops/01_query_store_and_dmvs.sql`),
      peak DTU/vCore need, data size, and growth rate.
- [ ] Profile data quality. Look for invalid dates, unknown codes, and orphans. Every defect class gets a transform rule or a
      documented reject (`tools/transform.py`).
- **Exit:** the dependency list is signed off, and the target SKU is sized from the baseline.

## Phase 1: Build the target
- [ ] `terraform apply` (private endpoint, Entra-only auth, CMK TDE, auditing).
- [ ] `python -m tools.migrate_schema --conn "$TARGET"` applies V001–V003. The schema version is recorded with checksums.
- [ ] Create Entra users and groups for the roles (`V003` comments). Apps use managed identities.
- **Exit:** a dry-run load and `tools/validate_migration.py` pass on a full copy of production data in a non-prod environment.

## Phase 2: Rehearse (at least twice)
1. Restore the latest production backup to staging.
2. Run the full load (ADF copy or `bcp` → staging tables → `tools/transform.py` logic set-based in T-SQL).
3. Run validation: row counts, checksums, orphans, and a sampled deep compare.
4. Replay the baseline queries. Compare duration and CPU against Phase 0. Fix regressions with indexes or Query Store hints.
5. **Time each step.** The total sets the cutover window.
- **Exit:** two consecutive clean rehearsals. The cutover window fits the agreed maintenance window.

## Phase 3: Cutover (example: Saturday 22:00–02:00)
| T | Step | Go/No-go check |
|---|---|---|
| −7d | Change approved (CAB). Communications sent to users. | Approval recorded |
| −1d | Final rehearsal against yesterday's backup | Validation passes |
| 0:00 | Put the app in maintenance mode. Disable the legacy SQL Agent jobs. | No active sessions |
| 0:10 | Take a final tail-log backup and set legacy to `READ_ONLY` | Backup verified |
| 0:20 | Run the incremental load (rows changed since the rehearsal snapshot) | Load completes |
| 1:00 | Run `tools/validate_migration.py` against the target | **All checks PASS, or roll back** |
| 1:20 | Switch connection strings to the failover group listener. Run smoke tests. | Smoke tests pass |
| 1:40 | Enable Elastic Job (purge) and the lab-feed pipeline | First runs succeed |
| 2:00 | End maintenance mode. Hypercare begins. | |

## Rollback
- **Before the connection strings change:** point the app back at legacy, set legacy to `READ_WRITE`, and re-enable the Agent jobs. Nothing is
  lost because legacy was read-only.
- **After go-live:** no automatic way back, because new writes exist only in Azure. The decision is fix forward or
  reverse-sync. Keep a reverse-replication script for the first 72 hours, and keep legacy powered on for 30 days.

## Phase 4: Hypercare (2 weeks)
- Watch the Query Store regressed-queries report daily, plus deadlocks and blocking (diagnostic logs in Log Analytics) and DTU/vCore usage.
- Right-size after 2 weeks of real load.
- Decommission legacy after 30 days and sign-off. Archive a final backup according to records retention.
