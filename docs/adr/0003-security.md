# ADR 0003: Security model for PHI

- Status: Accepted
- Date: 2026-12-15

## Context
The legacy table stores full SSNs in clear text, uses one shared SQL login, and has no row-level controls. The target must support
HIPAA safeguards and federal Public Trust expectations: least privilege, auditability, and encryption.

## Decisions
| Control | Implementation | File |
|---|---|---|
| No passwords | Entra ID only (`azuread_authentication_only = true`). Apps use managed identities. | `infra/terraform/main.tf` |
| Network isolation | Public network access disabled. A private endpoint and private DNS zone. | `infra/terraform/main.tf` |
| Encryption at rest | TDE with a customer-managed key in Key Vault (RSA 3072, yearly rotation, purge protection) | `infra/terraform/main.tf` |
| Encryption in transit | TLS 1.2 minimum | `infra/terraform/main.tf` |
| Data minimization | Full SSN is not migrated. Only `ssn_last4` is kept, and it is masked. | `tools/transform.py`, `V001` |
| Separation of PHI | `phi` schema, separate from `clinical`. Readers get `clinical` only. | `V001`, `V003` |
| Least privilege | Roles `clinical_reader`, `clinical_writer`, and `phi_reader` (the only role with UNMASK) | `V003` |
| Row-level security | Facility predicate from `SESSION_CONTEXT('facility_id')`, with FILTER and BLOCK predicates | `V003` |
| Dynamic data masking | Names and SSN last-4 are masked for everyone without UNMASK | `V001` |
| Audit | Server auditing to Log Analytics (`SQLSecurityAuditEvents`). Defender for SQL is enabled. | `infra/terraform/main.tf` |
| CI/CD identity | GitHub Actions uses OIDC federated credentials. No stored secrets. | `.github/workflows/deploy.yml` |

## Known limits
- Dynamic data masking is a presentation control, not encryption. Ad-hoc query users with inference attacks can still
  learn masked values. If DBAs must never see a column, use Always Encrypted.
- RLS relies on the application setting `SESSION_CONTEXT` correctly and read-only (`@read_only = 1`).
