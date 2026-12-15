# healthdb-azure-modernization

[![ci](https://github.com/QuintonMcReynolds/healthdb-azure-modernization/actions/workflows/ci.yml/badge.svg)](https://github.com/QuintonMcReynolds/healthdb-azure-modernization/actions/workflows/ci.yml)

This project migrates a legacy on-prem SQL Server clinical database to **Azure SQL Database**, end to end: assessment,
target data model, security, performance tuning, HA/DR, infrastructure as code, and a tested migration validator. All data is **synthetic**.

> Built as a portfolio project for database solution architecture work: Azure SQL, T-SQL performance, and healthcare data.

## Architecture

```mermaid
flowchart LR
  subgraph OnPrem["On-prem (legacy)"]
    L[(ClinicDB<br/>SQL Server 2014)]
    B[(BillingDB)]
    LAB[[LABSRV linked server]]
    AG[SQL Agent purge job]
  end

  subgraph Azure["Azure (target)"]
    direction LR
    subgraph VNet["VNet 10.40.0.0/16"]
      APP[App / API<br/>managed identity]
      PE((Private<br/>endpoint))
    end
    SQL[(Azure SQL DB<br/>ClinicalDB<br/>serverless GP)]
    DR[(Geo-secondary<br/>failover group)]
    KV[Key Vault<br/>CMK for TDE]
    LAW[Log Analytics<br/>audit + Query Store + deadlocks]
    EJ[Elastic Job<br/>partition SWITCH archive]
    ADF[ADF / Function<br/>lab feed]
  end

  L -- "extract → transform.py → load" --> SQL
  B -. "merged into billing schema" .-> SQL
  LAB -. replaced by .-> ADF --> SQL
  AG -. replaced by .-> EJ --> SQL
  APP -- "Entra ID auth, TLS 1.2" --> PE --> SQL
  SQL -- async geo-replication --> DR
  KV -- TDE key --> SQL
  SQL -- diagnostics --> LAW
```

## What is in here

| Area | What it shows | Where |
|---|---|---|
| Legacy assessment | Heap table, varchar dates, clear-text SSN, repeating columns, cross-DB view, linked server, Agent job | `sql/legacy/` |
| Target data model | Normalized FHIR-aligned model (patient, encounter, condition, observation), with PHI in its own schema | `sql/migrations/V001` |
| Large tables | Monthly range partitioning with a sliding-window archive (`SWITCH` + `MERGE`, metadata-only) | `sql/migrations/V002` |
| Security | Row-level security, dynamic data masking, least-privilege roles, Entra-only auth, CMK TDE, private endpoint, auditing | `V003`, `infra/terraform`, ADR 0003 |
| T-SQL tuning | Before/after case study: implicit conversion, non-SARGable predicates, covering index, Query Store hints | `sql/perf/` |
| Operations | Query Store top-N, plan forcing, blocking chains, waits, deadlock capture, RCSI | `sql/ops/` |
| Migration tooling | Transform with reject reasons, order-independent checksum validator, Flyway-style runner with drift detection | `tools/` |
| HA/DR | RPO/RTO targets, failover group, PITR, LTR, and a DR test schedule | ADR 0002, Terraform |
| Deployment model | SQL DB vs. Managed Instance vs. SQL on a VM, with the reasoning | ADR 0001 |
| Cutover | Phased runbook, a timed cutover table with go/no-go checks, and rollback | `docs/migration-runbook.md` |
| CI/CD | Lint, tests, end-to-end rehearsal, migrations applied to real SQL Server 2022, Terraform validate, OIDC deploy | `.github/workflows/` |

## Run it

```bash
pip install pytest ruff
pytest -q                          # 13 tests
python -m tools.demo_end_to_end    # migrate 1,000+ legacy rows and validate: 6/6 checks pass
python -m tools.migrate_schema --dry-run
```

Sample output of the rehearsal:

```
legacy rows: 1004  ->  patients=200 encounters=488 conditions=949 observations=1001 rejects=3
  reject visit 999001: time data '13/45/1980' does not match format '%m/%d/%Y'
  reject visit 999002: unknown visit type 'WALKIN'
  reject visit 999003: unmappable lab LDL='PENDING'

PASS  encounters: row count            source=490 expected_rejects=2 target=488
PASS  observations (A1C): checksum     source=983ac0a39de8 target=983ac0a39de8
PASS  orphans: encounter->patient      0 orphan rows
PASS  sampled deep compare             25 sampled, mismatched keys: []
```

To run against real SQL Server locally, see `local/README.md`. To deploy to Azure: run the `deploy` workflow (plan first). The default SKU is serverless
with auto-pause and a $20 budget alert. The failover group is off by default because it doubles cost.

## Design decisions in one paragraph each

**Why Azure SQL Database and not Managed Instance?** Only three legacy features block SQL DB: a cross-database view, a linked server,
and an Agent job. Each is better redesigned than emulated. Merge billing into a schema, move the lab feed to ADF, and run the purge with Elastic Jobs
using partition SWITCH. That keeps the platform fully managed and far cheaper. ADR 0001 lists what would change the decision.

**Why reject rows instead of fixing them silently?** A migration you can't audit is one you can't sign off. Every row that
doesn't move carries a reason. The validator subtracts documented rejects, then requires exact checksums on everything else.

**Why checksums that ignore order?** Source and target return rows in different orders, and the target has new surrogate keys. XOR of
per-row SHA-256 over the business columns catches any changed value without sorting millions of rows.

## Data
All patients, SSNs (9xx prefix, which is never issued), and clinical values are generated by `tools/generate_legacy_data.py`. No real PHI.
