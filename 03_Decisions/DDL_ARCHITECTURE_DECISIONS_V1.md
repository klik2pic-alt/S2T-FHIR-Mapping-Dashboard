# DDL Architecture Decisions v1

## Status and scope

- Status: `APPROVED_FOR_DDL_DESIGN`
- Baseline context: `BL-002` / `V2`
- Source system: `CATO`
- FHIR resource: `MedicationRequest`
- Authoritative workbook SHA-256: `adaaf27a6165a294f9dd5a710b17a362e757f47e9b3bf08b098577b989bc6239`
- Effective date: 2026-09-23

This record fixes the implementation-neutral architecture inputs for MVP DDL design. It does not authorize import execution and does not create or approve DDL, migrations, a database vendor, or an object-storage vendor.

## Approved decisions

| ID | Approved architecture decision | DDL consequence |
|---|---|---|
| `DDL-AD-01` | Use structured relational database storage for metadata, mappings, provenance, validation, governance, quarantine, and release-gate data. | These domains use normalized relational tables with enforced keys and critical invariants. |
| `DDL-AD-02` | Store authoritative workbook binaries in immutable object/file storage; keep content identity and retrieval metadata in the database. | Artifact rows are content-addressed by digest. Database locations are references, not the authoritative binary payload. |
| `DDL-AD-03` | Baseline version labels are unique within a baseline series defined by `source_system + fhir_resource + baseline_type`. | `baseline_series` owns that tuple; `baseline_version` is unique by series plus version label. |
| `DDL-AD-04` | Use governed reference tables for controlled values rather than database enums. | Controlled fields reference governed domain/value rows. Database enums are not used for governed business values. |
| `DDL-AD-05` | Governance guidance vocabularies (`guidance_scope`, `decision_topic_code`) are versioned governed metadata. | Guidance records reference exact versions of governed terms; raw workbook fields remain separate evidence. |
| `DDL-AD-06` | Artifact locations are append-only historical records. | Relocation or loss of availability adds a new location event/record and never rewrites prior location history. |
| `DDL-AD-07` | Current release-gate state is the latest non-superseded evaluation that still matches the current artifact digest and validation ruleset. | Gate evaluations store both artifact and ruleset identities and may supersede prior evaluations without deleting them. Current state is a derived projection. |
| `DDL-AD-08` | Use baseline-level authorization for MVP; finer-grained row/artifact authorization may be added later. | Ordinary application/API access must be baseline-scoped. The database role `s2t_fhir_governance_reader` is a separately privileged all-baselines governance/audit role and must not be granted to ordinary application identities. The API schema remains private and empty until reviewed baseline-filtered access is implemented. Row/artifact policy tables are deferred. |
| `DDL-AD-09` | Machine actions record the service principal and, when available, the initiating human principal. | Action/event tables provide required actor and nullable initiating-human foreign keys. |
| `DDL-AD-10` | JSON validation is importer-enforced with stored schema/version and integrity tests; database constraints enforce only critical structural invariants. | Raw and evidence JSON carry schema/version fields. DDL checks JSON shape/type and required envelope invariants, not the complete external JSON Schema. |
| `DDL-AD-11` | Governance documents are stored or referenced through immutable snapshots/digests, not only mutable repository paths. | The general artifact model supports immutable governance-document snapshots and their historical locations. |
| `DDL-AD-12` | `V2-BA-07` remains mandatory before import execution but is not a DDL blocker. | The schema supports separate original/upload names, physical names, digests, and append-only locations. Values must be reconciled before the first import is executed. |

## Authority boundary

These decisions supplement, and do not reopen, the approved V2 governance decisions in `03_Decisions/BASELINE_APPROVAL_CHECKLIST_V2.md`. Human governance owners retain authority over business meaning and release decisions. Technical owners may now translate this record and the MVP schema specification into proposed DDL, but must not execute an import until `V2-BA-07` is complete.

## Migration 032 — Candidate baseline approval and release gate

Migration 032 implements the authorized operation that records explicit
baseline approval and issues its linked gate. Migration 031 remains immutable.
Its Promotion checks consume that evidence. Mapping Governance questions and
mapping review are separate from baseline approval.

- Require an explicit `S2T_BASELINE_APPROVE` capability. Upload, mapping review,
  and Promotion grants do not confer baseline approval. The same authenticated
  human may approve and promote if granted both independent capabilities.
- Resolve the approving human from the governed session and bind approval to
  the exact current Candidate. Append the human approval and issue the release
  gate in one transaction. Keep them as separate append-only evidence records.
  The blocking `GOVERNANCE_APPROVED` result must link to the current approval.
- Reuse the existing governance, authorization, artifact, import, validation,
  and release gate structures in an incremental Migration 032. No new tables
  are approved. Mark a gate requirement as passed only when supported by
  authoritative persisted evidence.

The approved `PROVENANCE_RECONCILED` policy is automatic. The validator
observes SHA-256 and size from the same downloaded buffer it parses. Trusted
completion compares both against the registered artifact and records a
versioned receipt in the existing completion event. The receipt binds the
request, artifact, import, pinned validation, attempt, storage key, and
execution fingerprint. Reconciliation verifies this receipt, the historical
upload location and filename facts, and exact source lineage under the frozen
CATO v1 CLEAN_IMPORT contract. A reused artifact can retain the original name
from its first registration. Storage retention and current availability are
separate concerns. Approval performs no workbook download.

Historical Candidates without a qualifying receipt fail closed. There is no
manual attestation or receipt backfill. Use a new import through the updated
validator for the final application workflow. The approval command accepts the
exact Candidate baseline and lifecycle event plus a rationale. Its dedicated
read contract exposes blockers and existing approval/gate IDs for
reconciliation. Approval does not change Candidate or ACTIVE lifecycle.

Migration 032 implementation, TEST deployment, and scoped technical acceptance
are complete. Preflight and postdeploy passed 6/6. The live validation accepted
293 rows with zero warnings, errors, or quarantined rows, reused the artifact
manifest, and stored a v1 receipt in the v2 completion event. The replacement
Candidate was published through the existing UI and passed final verification
after Migration 033. [TEST evidence](../scripts/README.md#migration-032--governed-candidate-approval-and-provenance)

F4C.9C is the next functional milestone. It will present baseline approval
separately from mapping review, consume Migration 031's confirmation and
Promotion contracts, and verify the full application workflow end to end.

## Migration 033 — Provenance evaluator encoding repair

TEST confirmed that the deployed Migration 032 evaluator contained two
Windows-1252 misdecodings of the UTF-8 Governance Guidance sheet name. The
deployed body fingerprint is reproduced by altering only those two literals.
The TEST diagnostic resolved the same evidence IDs and reconciled 293 rows
with the correct spelling. The corrupted literals explain the inferred drop
to 247 and the observed final `P3205` rejection.

Migration 033 replaces only the private evaluator, using ASCII-only PostgreSQL
Unicode escapes that produce the original UTF-8 sheet name. Exact coordinate
and evidence checks are preserved. Implementation, TEST deployment, and scoped
technical acceptance are complete. TEST preflight and postdeploy passed. The
private evaluator returned `governedRowCount = 293` with unchanged function
metadata and retained-state fingerprints. The final Candidate verifier passed
with the exact ACTIVE identity intact and no baseline approval, passing gate,
or promotion. [TEST evidence](../scripts/README.md#migration-033--provenance-evaluator-encoding-repair)

For every manual SQL deployment through PowerShell, read the file with
`Get-Content $file -Raw -Encoding UTF8 | Set-Clipboard`. The five pre-pilot
concurrency scenarios retain their deferred status.
## Migration 034 — Optional profile on governed mapping reads

The workbook field `Profile where element is defined` is optional. The CATO
readers omit the JSON `profile` property only for element mappings with a null
or whitespace-only authoritative profile context. A non-empty context still
requires a supported projected value. The extended Medication Regimen label
continues to project as HDP. Status mapping and governance guidance continue
to project as LOCAL. A present JSON profile must match the projected enum.

Migration 034 replaces the two existing read RPCs. Existing grants, session
and lifecycle checks, node IDs, path uniqueness, hierarchy, accepted-count
checks, and provenance checks remain in force. This is a read-contract change
with no data backfill or validation configuration change. Resolving duplicate
normalized target paths and adding ACTIVE frontend row validation are separate
issues. [Deployment and acceptance procedure](../scripts/README.md#migration-034--optional-profile-governed-read-contract)
