# S2T FHIR Mapping Dashboard roadmap

## Completed backend foundations

- [x] Migration 023 Candidate lifecycle, Candidate Review, Candidate
  Governance, and Promotion foundation deployed.
- [x] Migration 024 scoped Candidate Review actor-validation correction
  deployed. The correction changes only the three private Candidate Review
  cores; authenticated wrapper authorization through `S2T_REVIEW_WRITE` remains
  intact.
- [x] Migration 023/024 concurrency validation complete. C01 passed on retained
  replacement fixture `T023-CONC-PACK-20261010-R2-C01`; C02-C07 passed on
  canonical fixture `T023-CONC-PACK-20261009-R1`.
- [x] Migration 025 Candidate UI read contracts deployed and fully verified in
  TEST: postdeployment `12/12`, rollback runtime `29/29` with full restoration,
  same-series serialization, different-series independence, stale-read exact
  SQLSTATE `40001` with no partial writes, and retained-evidence integrity all
  passed.
- [x] F4C.9B / Migration 031 Promotion contract hardening deployed in TEST.
  Technical verification is **CLOSED / PASS for the approved development
  scope**. Preflight passed `12/12`, initial and final postdeploy each passed
  `16/16`, and runtime passed `25/25` with full rollback restoration.

Migration 025 introduces backend read contracts only: cohesive Candidate/ACTIVE
context, shared server-computed Promotion readiness, current-user capability
visibility, Candidate review-session continuation, and Candidate lifecycle
provenance on governance mapping-link reads. It does not implement the frontend,
does not change the public Promotion signature, and does not modify immutable
Migrations 023 or 024.

The audit-grade closure record is
`scripts/023_024_concurrency_validation_closure.md`. The deployed Migration 023
and 024 SQL files are immutable and are not altered by this documentation
checkpoint.

Migration 025 stale-read closure uses the dedicated retained fixture
`T025-STALE-20261016-R1` (series
`02550000-0000-4000-8000-000000000001`; V1/V2/V3
`02550101-0000-4000-8000-000000000001`,
`02550201-0000-4000-8000-000000000001`, and
`02550301-0000-4000-8000-000000000001`). Initial provisioning exposed the
backend-scoped empty placeholder left by the transaction-local
`s2t_fhir.finalizing_baseline` custom GUC after SP02. SP01/SP02 were retained;
SP03 and SP04 were recovered in separate fresh PostgreSQL backends, then
SP05-SP11 completed in another fresh backend. Final retained state is V1
`ACTIVE`, V2 `SUPERSEDED`, V3 `CANDIDATE`, with exact `5/3/1/1`
lifecycle/candidate-context/activation-context/relationship cardinalities and
all six integrity checks passing. No C01-C06 fixture was mutated.

## Migrations 032 and 033 TEST closeout

- [x] Migration 032 implementation, deployment, and scoped technical acceptance
  complete. Preflight and postdeploy passed 6/6. The deployed Edge Function
  validated 293 accepted rows with zero warnings, errors, or quarantined rows.
  Validation recorded a v1 provenance receipt in the v2 completion event,
  reused the artifact manifest, and the existing UI published the replacement.
- [x] Migration 033 implementation, deployment, and scoped technical acceptance
  complete. TEST preflight and postdeploy passed. ASCII-only PostgreSQL Unicode
  escapes repaired two Windows-1252-misdecoded sheet-name literals. The final
  Candidate verifier passed with 293 reconciled rows, the previous Candidate
  superseded, the ACTIVE identity unchanged, and no approval, passing gate,
  or promotion on the Candidate. See the
  [TEST evidence and UTF-8 deployment procedure](scripts/README.md#migration-033--provenance-evaluator-encoding-repair).

## Future product work

- [ ] F4C.9C is the next functional milestone. Integrate baseline Approval and
  the Migration 031 confirmation and Promotion contracts into the UI, then
  verify the full application Approval and Promotion workflow end to end.
- [ ] Candidate diff and change detection.
- [ ] Review carry-forward and invalidation policy.
- [ ] Governance blocking policy.
- [ ] Candidate workflow UI and product integration.

The [Migration 031 TEST closeout](scripts/031_concurrency_test_plan.md#test-closeout--f4c9b-closed--pass-for-the-approved-scope)
records three independent-session passes, both fingerprints, and five
concurrency scenarios deferred to pre-pilot. `T031-CONC-1` and
`T031-CONC-2` remain permanent synthetic TEST evidence. `T031-CONC-3/4`
were not provisioned. Application-driven baseline approval and gate issuance
remain open.

## Migration 034 — Optional profile governed read contract

Frontend Phase 1 is synchronized to Lovable Preview at `0376e5c`. The ACTIVE
table rendered in All Profiles and under HDP. Phase 2 implements the matching
backend read contract. TEST deployment and retained-Candidate acceptance remain
pending. The existing Table-only CATO setting is outside this change.
