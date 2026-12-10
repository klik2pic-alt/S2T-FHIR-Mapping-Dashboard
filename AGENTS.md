# Repository engineering rules

These rules are durable constraints for future work in this repository.

- Applied database migrations are immutable. Correct deployed behavior with a
  later, scoped migration; never rewrite an applied migration to match the
  current database.
- For every manual SQL deployment through PowerShell, read the file explicitly
  as UTF-8 with `Get-Content $file -Raw -Encoding UTF8 | Set-Clipboard`.
- Concurrency tests that depend on backend/session affinity must use independent
  direct PostgreSQL/`psql` sessions. Supabase SQL Editor tabs are not evidence
  of stable session affinity.
- Operations that mutate the same baseline series must serialize on the
  baseline-series locking path. Operations on different baseline series must
  remain independently executable.
- Prefer rollback-only concurrency runs for blocking evidence. A committed
  winner/loser run is allowed only on an approved disposable fixture where the
  retained append-only evidence is acceptable.
- Retained failed or historical fixture evidence must not be deleted, rewritten,
  or normalized merely to make a verifier report green. Document the exception
  and validate the behavior on a separate retained replacement fixture.
- Migration 023/024 concurrency closure is recorded in
  `scripts/023_024_concurrency_validation_closure.md`. The original R1 C01
  exception is historical evidence, not a product regression.
- F4C.9B technical verification closed under a reduced, approved TEST scope.
  Use the closeout in `scripts/031_concurrency_test_plan.md` to distinguish
  executed passes from deferred pre-pilot work. Preserve `T031-CONC-1` and
  `T031-CONC-2` as permanent evidence. Provisioning `T031-CONC-3/4` requires
  separate pre-pilot approval.
- Baseline approval is independent of upload, mapping review, and Promotion.
  Migration 032 reuses existing tables and atomically appends explicit human
  approval and its evidence-backed release gate as separate records.
- Migrations 032 and 033 passed scoped TEST technical acceptance, including
  the final retained-Candidate provenance check. Migration 033 repaired two
  misdecoded sheet-name literals with ASCII-only PostgreSQL Unicode escapes.
  F4C.9C Approval and Promotion UI integration and the full application
  workflow remain pending. The five pre-pilot concurrency deferrals remain
  recorded in `scripts/031_concurrency_test_plan.md`.
