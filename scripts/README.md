# S2T FHIR Mapping Dashboard
## Runtime Test Scripts

This folder contains the runtime regression and concurrency test assets for the S2T FHIR Mapping Review workflow.

Current scope:

- Source system: `CATO`
- FHIR resource: `MedicationRequest`
- Review workflow governance
- Authentication and authorization
- Review session lifecycle
- Review event-chain integrity
- Concurrency serialization

## Migration 022 controlled acceptance package

The migration 022 lifecycle-foundation package was accepted in `S2T-FHIR-DDL-Test` on 2026-10-05:

- `022_preflight_readonly.sql`: Phase A, 15/15 PASS.
- `022_postdeploy_verification.sql`: Phase C, 11/11 PASS with fingerprints 101-109 unchanged.
- `022_runtime_tests_rollback.sql`: Phase D, 24 PASS, 0 FAIL, and T25-T26 `NOT RUN / FIXTURE REQUIRED`.

The runtime suite retained its outer transaction and final rollback. Runtime BEFORE/AFTER fingerprints matched, and no `TEST_022_*` or `T022-*` synthetic fixtures persisted.

Approved SHA-256 values:

- `022_preflight_readonly.sql`: `D24A085711B300091E8B321055C55D7ACE9DE903108A1040034EB9862B38726A`
- `022_postdeploy_verification.sql`: `1A4AEE1C6ECCCF28B87FA61DF2834D2641E3B873945BE5DF7F222B76A3F64AB1`
- `022_runtime_tests_rollback.sql`: `0950E5690BD6630C1462AA66452505273C5F88BA0E0E1901720989E8FD2CE67E`

## Migration 023/024 concurrency validation closure

Migration 023/024 backend concurrency validation is complete with result PASS.
C01 passed on retained replacement fixture
`T023-CONC-PACK-20261010-R2-C01`; the original canonical R1 C01 fixture retains
historical committed Candidate evidence from an invalid SQL Editor concurrency
attempt. C02-C07 passed on canonical fixture `T023-CONC-PACK-20261009-R1`.

The canonical verifier must not be summarized as “all PASS” because its R1 C01
result correctly exposes that retained historical evidence. See the audit-grade
record in `023_024_concurrency_validation_closure.md` for fingerprints, blocking
evidence, verifier results, and the Migration 024 Candidate Review scope.

---

# Files

## 1. runtime_regression_tests.sql

Path:

```text
scripts/runtime_regression_tests.sql
```

Purpose:

Runs the automated runtime regression suite for the governed Mapping Review workflow.

The suite is designed to be:

- Repeatable
- Non-destructive
- Transactional
- Safe for controlled runtime validation
- Self-cleaning through `ROLLBACK`

Current baseline:

```text
20 / 20 PASS
```

Coverage includes:

- Missing Supabase identity rejection
- Governed principal resolution
- `S2T_REVIEW_WRITE` authorization
- Active reviewer acceptance
- Review session creation
- Mandatory session enforcement for authenticated human review
- `REVIEWED` transition
- `NEEDS_FOLLOW_UP` transition
- `NOT_REVIEWED` / clear transition
- Blank review-note validation
- Review session closure
- Double-close protection
- Closed-session reuse protection
- Cross-actor session ownership protection
- Internal service review with `NULL` session
- Single current review per mapping
- Cross-mapping supersedes protection
- Cross-baseline supersedes protection
- Cycle detection
- Branching prevention
- Database unique-index enforcement

---

# Running the automated regression suite

## Step 1 - Open PowerShell

Navigate to the project directory:

```powershell
cd "D:\פרוייקטים Lovable\S2T-FHIR-Mapping-Dashboard"
```

## Step 2 - Connect to PostgreSQL

```powershell
& "C:\Program Files\PostgreSQL\17\bin\psql.exe" "host=aws-0-eu-central-1.pooler.supabase.com port=5432 dbname=postgres user=postgres.brnybpfcrfbbboslopap sslmode=require" -W
```

Enter the database password when prompted.

A successful connection should show:

```text
postgres=>
```

## Step 3 - Run the regression suite

Inside `psql`:

```sql
\i 'scripts/runtime_regression_tests.sql'
```

Expected result:

```text
overall_result | passed | failed | total
---------------+--------+--------+------
PASS           | 20     | 0      | 20
```

The final output must include:

```text
ROLLBACK
```

This confirms that all test data created by the suite was discarded.

---

# Expected automated baseline

Current established baseline:

```text
Runtime Regression Baseline
Date: 2026-09-27
Result: PASS
Passed: 20
Failed: 0
Total: 20
```

Any future migration affecting the Mapping Review workflow should be followed by a full rerun of this suite.

A regression should not be considered accepted if:

```text
failed > 0
```

---

# 2. concurrency_review_test.md

Path:

```text
scripts/concurrency/concurrency_review_test.md
```

Purpose:

Documents the manual two-session concurrency test for simultaneous review operations against the same mapping record.

This test verifies runtime locking behavior that cannot be fully validated inside a single SQL transaction.

Current baseline:

```text
CONCURRENCY-01 PASS
```

---

# Running the concurrency test

The concurrency test requires two separate `psql` sessions.

Follow the detailed procedure in:

```text
scripts/concurrency/concurrency_review_test.md
```

The test verifies:

```text
Session A
→ acquires mapping-level lock

Session B
→ attempts review on same mapping
→ waits on database lock

Session A
→ ROLLBACK

Session B
→ resumes successfully
```

Expected lock evidence:

```text
wait_event_type = Lock
blocking_pids    = {Session A PID}
```

Both sessions must end with:

```sql
ROLLBACK;
```

to ensure no concurrency test events remain persisted.

---

# Concurrency protection architecture

Review-event integrity is protected by two mechanisms.

## Runtime serialization

The review core uses row-level locking:

```text
FOR UPDATE
```

This ensures that competing review operations against the same governed mapping record are serialized.

## Database-level branch prevention

The database also contains:

```sql
CREATE UNIQUE INDEX mapping_review_event_superseded_once_uq
ON s2t_fhir.mapping_review_event (supersedes_event_id)
WHERE supersedes_event_id IS NOT NULL;
```

This prevents two review events from superseding the same parent event.

Together:

```text
Runtime locking
+
Database uniqueness invariant
```

protect the review event chain from concurrent branching.

---

# Governance rule introduced in Migration 019

Migration:

```text
supabase/migrations/019_require_review_session_for_authenticated_actions.sql
```

introduced the following governance rule:

```text
Authenticated human review actions require a Review Session.
```

The rule applies to:

```text
mark_authenticated_mapping_reviewed
mark_authenticated_mapping_needs_follow_up
clear_authenticated_mapping_review
```

The expected behavior is:

```text
Authenticated human review + NULL session
→ REJECT
```

with:

```text
SQLSTATE 22023
review session is required for authenticated review actions
```

The internal service path remains intentionally compatible with:

```text
session_id = NULL
```

through:

```text
s2t_fhir_api._record_mapping_review()
```

This preserves backward compatibility for governed internal/service review operations.

---

# Important safety rule

The automated regression suite and concurrency test were designed to be non-destructive.

Do not replace:

```sql
ROLLBACK;
```

with:

```sql
COMMIT;
```

during runtime testing unless persistent test data is explicitly required.

If a test aborts while inside a transaction and the `psql` prompt changes to:

```text
postgres=!>
```

run:

```sql
ROLLBACK;
```

before continuing.

---

# Test philosophy

The Mapping Review runtime test strategy validates both application behavior and database invariants.

The expected architecture is:

```text
Supabase Authentication
        ↓
Governed Principal Resolution
        ↓
S2T_REVIEW_WRITE Authorization
        ↓
Review Session
        ↓
Review Action
        ↓
Mapping Review Event
        ↓
Supersedes Chain
        ↓
Current Review Projection
```

The system is expected to fail closed when:

- No authenticated identity exists
- No governed principal exists
- The principal is disabled
- No active review-write authorization exists
- Authorization is ambiguous
- The Review Session is invalid
- The Review Session is closed
- The Review Session belongs to another actor
- A human review action omits the Review Session
- A supplied review note is blank

---

# Runtime verification coverage

The runtime verification performed on 2026-09-27 covered the following areas.

## Authentication

Verified:

```text
Missing Supabase JWT subject
→ authenticated principal resolution rejected
```

Verified:

```text
Valid Supabase JWT subject
→ governed principal resolved successfully
```

Runtime test principal:

```text
principal_id:
6637fe25-a71d-46f2-be18-32c994769ea4

display_name:
Runtime Test Reviewer

external_issuer:
supabase-auth

external_subject:
11111111-1111-1111-1111-111111111111
```

---

# Authorization

Review-write authorization uses:

```text
S2T_REVIEW_WRITE
```

The authorization guard verifies:

```text
principal_id matches
AND capability_code = S2T_REVIEW_WRITE
AND effective_at <= transaction_timestamp()
AND revoked_at IS NULL
```

Expected active grant cardinality:

```text
exactly 1
```

Verified behavior:

```text
0 active grants
→ REJECT

1 active grant
→ ACCEPT

more than 1 active grant
→ REJECT as ambiguous
```

---

# Authorization lifecycle

Runtime testing verified the full authorization lifecycle.

## Revoked authorization

Observed:

```text
active_review_write_grants = 0
```

Result:

```text
authenticated principal is not authorized for S2T review writes
```

Status:

```text
PASS
```

## Re-granted authorization

A new authorization row was created.

Observed:

```text
active_review_write_grants = 1
```

Result:

```text
authenticated review principal accepted
```

Status:

```text
PASS
```

The re-grant was performed inside a transaction and rolled back after verification.

---

# Review Session lifecycle

The following session lifecycle was verified:

```text
OPEN
→ review actions allowed
→ END SESSION
→ CLOSED
```

Verified behaviors:

```text
Open owned session
→ ACCEPT
```

```text
Closed session
→ REJECT
```

```text
Double close
→ REJECT
```

```text
Unknown session
→ REJECT
```

```text
Session owned by another actor
→ REJECT
```

---

# Session ownership

A second temporary authenticated reviewer was provisioned for runtime testing.

Actor A:

```text
6637fe25-a71d-46f2-be18-32c994769ea4
```

Actor B:

```text
6a48def5-0924-4bd4-84a1-595a091205d3
```

Actor A opened a Review Session.

Actor B:

- Was authenticated
- Had a valid governed principal
- Had active `S2T_REVIEW_WRITE`

Actor B attempted to close Actor A's session.

Result:

```text
open review session owned by this actor not found in the active baseline
```

Status:

```text
PASS
```

The temporary Actor B principal and grants were removed through `ROLLBACK`.

---

# Review workflow

The following state transition sequence was verified:

```text
REVIEWED
→ NEEDS_FOLLOW_UP
→ NOT_REVIEWED
```

Each transition generated a new immutable review event.

No existing event was overwritten.

Example logical chain:

```text
Previous Event
      ↓
REVIEWED
      ↓
NEEDS_FOLLOW_UP
      ↓
NOT_REVIEWED
```

Each new event stores:

```text
supersedes_event_id
```

pointing to the previous event.

---

# Current review projection

The view:

```text
s2t_fhir.current_mapping_review
```

was verified to expose the current head of each review chain.

The projection excludes events that have already been superseded.

Integrity test:

```text
At most one current review
per baseline_version_id + mapping_record_id
```

Result:

```text
0 violations
```

Status:

```text
PASS
```

---

# Review note validation

The review Core rejects blank notes when a note is supplied.

Test input:

```text
'   '
```

Expected result:

```text
review note must be nonblank when supplied
```

SQLSTATE:

```text
22023
```

Status:

```text
PASS
```

---

# Mandatory human Review Session governance

During runtime validation, a governance gap was identified.

Before Migration 019:

```text
Authenticated human reviewer
+ active S2T_REVIEW_WRITE
+ session_id = NULL
→ review event successfully created
```

This meant human review actions could bypass Review Session context.

The issue was classified as:

```text
Governance Gap
```

The authenticated wrappers were changed to reject:

```text
p_session_id IS NULL
```

Affected functions:

```text
s2t_fhir_api.mark_authenticated_mapping_reviewed
s2t_fhir_api.mark_authenticated_mapping_needs_follow_up
s2t_fhir_api.clear_authenticated_mapping_review
```

Expected error:

```text
review session is required for authenticated review actions
```

SQLSTATE:

```text
22023
```

Regression verification:

```text
mark_authenticated_mapping_reviewed + NULL
→ REJECT

mark_authenticated_mapping_needs_follow_up + NULL
→ REJECT

clear_authenticated_mapping_review + NULL
→ REJECT
```

Status:

```text
PASS
```

---

# Internal service backward compatibility

The internal service API remains intentionally compatible with:

```text
session_id = NULL
```

Internal API:

```text
s2t_fhir_api._record_mapping_review()
```

Internal actor:

```text
2fb03b24-4795-4b19-bf54-b1359593e0d0
S2T FHIR import service
```

Verified:

```text
Internal service actor
+ session_id = NULL
→ review event created successfully
```

Status:

```text
PASS
```

Therefore the governance model is:

```text
Authenticated human API
→ Review Session required

Internal governed service API
→ Review Session optional
```

---

# Event-chain integrity

Multiple integrity checks were performed against:

```text
s2t_fhir.mapping_review_event
```

## Cross-mapping links

Verified that no review event supersedes an event belonging to another mapping record.

Result:

```text
0 violations
```

Status:

```text
PASS
```

## Cross-baseline links

Verified that no review event supersedes an event belonging to another baseline version.

Result:

```text
0 violations
```

Status:

```text
PASS
```

## Cycles

Recursive cycle detection was performed against the complete review-event graph.

Result:

```text
0 cycles
```

Status:

```text
PASS
```

## Branching

Verified that no parent event has multiple successors.

Result:

```text
0 branch points
```

Status:

```text
PASS
```

---

# Database integrity controls

The following database protections were verified.

## Primary key

```text
mapping_review_event_pkey
```

Protects:

```text
mapping_review_event_id
```

## Foreign keys

Verified relationships include:

```text
actor_principal_id
→ principal
```

```text
baseline_version_id
→ baseline_version
```

```text
mapping_record_id
→ mapping_record
```

```text
review_session_id
→ review_session
```

```text
review_status_value_id
→ reference_value
```

```text
supersedes_event_id
→ mapping_review_event
```

## Review-note constraint

```text
mapping_review_event_note_ck
```

Ensures:

```text
review_note IS NULL
OR btrim(review_note) <> ''
```

## Self-supersede protection

```text
mapping_review_event_supersedes_ck
```

Prevents:

```text
supersedes_event_id = mapping_review_event_id
```

## Single-successor protection

```text
mapping_review_event_superseded_once_uq
```

Definition:

```sql
CREATE UNIQUE INDEX mapping_review_event_superseded_once_uq
ON s2t_fhir.mapping_review_event (supersedes_event_id)
WHERE supersedes_event_id IS NOT NULL;
```

This prevents branching at database level.

---

# Concurrency runtime verification

A real two-session concurrency test was performed.

## Session A

Started a transaction and executed:

```text
REVIEWED
```

against the selected mapping node.

The transaction remained open.

## Session B

Started a second transaction and executed:

```text
NEEDS_FOLLOW_UP
```

against the same mapping node.

The request waited for a database lock.

Observed:

```text
state = active
wait_event_type = Lock
wait_event = transactionid
blocking_pids = {Session A PID}
```

Baseline runtime evidence:

```text
Session B PID: 399209
Session A PID: 396062
```

After:

```sql
ROLLBACK;
```

in Session A:

```text
Session B resumed successfully.
```

Session B was then rolled back.

Status:

```text
CONCURRENCY-01 PASS
```

---

# Non-destructive runtime strategy

Runtime tests that create temporary data use:

```sql
BEGIN;
```

and finish with:

```sql
ROLLBACK;
```

This includes temporary:

- Review grants
- Review sessions
- Review events
- Temporary authenticated principals
- Concurrency test events

This prevents runtime validation from polluting governed production-like data.

---

# Migration 019

Migration file:

```text
supabase/migrations/019_require_review_session_for_authenticated_actions.sql
```

Purpose:

```text
Require Review Session context for authenticated human review actions.
```

Migration modifies only:

```text
mark_authenticated_mapping_reviewed
mark_authenticated_mapping_needs_follow_up
clear_authenticated_mapping_review
```

It does not modify:

```text
_record_mapping_review_core
_record_mapping_review
mapping_review_event.review_session_id
```

This preserves the internal service contract.

---

# Automated regression suite

Regression suite:

```text
scripts/runtime_regression_tests.sql
```

Properties:

```text
Transactional
Non-destructive
Repeatable
Self-cleaning
```

Established baseline:

```text
20 / 20 PASS
```

Result:

```text
overall_result = PASS
passed         = 20
failed         = 0
total          = 20
```

The suite ends with:

```text
ROLLBACK
```

---

# Manual concurrency suite

Concurrency documentation:

```text
scripts/concurrency/concurrency_review_test.md
```

Current result:

```text
CONCURRENCY-01 PASS
```

Concurrency remains separate from the automated SQL regression suite because a true concurrency test requires two independent database sessions.

---

# Recommended use after future migrations

After any migration affecting:

- Review authorization
- Review sessions
- Review events
- Review status handling
- Governed principals
- Review APIs
- Current review projection
- Review-event indexes or constraints

run:

```sql
\i 'scripts/runtime_regression_tests.sql'
```

Expected:

```text
20 / 20 PASS
```

If locking or event-chain behavior changed, also rerun:

```text
scripts/concurrency/concurrency_review_test.md
```

Expected:

```text
CONCURRENCY-01 PASS
```

---

# Failure handling

If the automated regression suite returns:

```text
FAIL
```

do not accept the migration until the failing test is understood.

If `psql` enters aborted transaction state:

```text
postgres=!>
```

run:

```sql
ROLLBACK;
```

before continuing.

If a concurrency test session remains blocked unexpectedly, inspect:

```sql
select
    a.pid,
    a.state,
    a.wait_event_type,
    a.wait_event,
    pg_blocking_pids(a.pid)
from pg_stat_activity a
where a.datname = current_database();
```

---

# Current verified status

As of:

```text
2026-09-27
```

the following runtime areas are verified:

```text
Authentication                    PASS
Governed principal resolution     PASS
Review authorization              PASS
Authorization revocation          PASS
Authorization re-grant            PASS
Review Session creation           PASS
Review Session closure            PASS
Double-close protection           PASS
Closed-session protection         PASS
Review Session ownership          PASS
Human session governance          PASS
REVIEWED transition               PASS
NEEDS_FOLLOW_UP transition        PASS
NOT_REVIEWED transition           PASS
Blank-note validation             PASS
Internal service compatibility    PASS
Current review uniqueness         PASS
Cross-mapping integrity           PASS
Cross-baseline integrity          PASS
Cycle detection                   PASS
Branch prevention                 PASS
Database unique enforcement       PASS
Concurrency serialization         PASS
```

Automated regression:

```text
20 / 20 PASS
```

Concurrency:

```text
CONCURRENCY-01 PASS
```

Overall runtime status:

```text
S2T Mapping Review Governance
RUNTIME VERIFIED
```

---

# Migration 025 — Candidate UI Read Contracts

Migration 025 is the backend read-contract checkpoint for future Candidate UI
integration. It adds:

- a cohesive authenticated Candidate/ACTIVE/evidence context RPC;
- server-computed Promotion readiness with stable blocker codes;
- current-user review and Promotion capability booleans;
- current-user Candidate review-session continuation discovery;
- Candidate lifecycle provenance appended to `governance_mapping_links`.

Promotion and readiness share a private non-mutating evaluator. The existing
Promotion trigger retains its Migration 023 lock acquisition order and calls the
shared evaluator only after locking the exact Candidate, ACTIVE, registry,
publication, artifact, import, validation, and gate rows. Promotion continues to
revalidate every expected identifier.

`ready=true` is observational only. It is never a lock, reservation, token, or
guarantee of future Promotion success.

Migration 025 does not:

- modify Migrations 023 or 024;
- change `promote_candidate_baseline(...)`;
- add mutation behavior;
- implement frontend integration;
- create a new independent validation-outcome policy.

Validation order:

1. `025_preflight_readonly.sql`
2. `025_candidate_ui_read_contracts.sql`
3. `025_postdeploy_verification.sql`
4. `025_runtime_tests_rollback.sql`
5. direct PostgreSQL multi-session stale/concurrency validation from
   `025_manual_deployment_runbook.md`

The preflight and postdeployment scripts are read-only. Runtime fixtures are
enclosed in one rollback-only transaction. Concurrency evidence must use
independent direct PostgreSQL/`psql` sessions, never Supabase SQL Editor tabs.

Migration 025 backend verification completed successfully in TEST on 2026-10-16:

- preflight, deployment, and all `12/12` postdeployment checks passed;
- the rollback-only runtime suite passed `29/29`, with full rollback restoration;
- same-series serialization passed on C05, including observed blocking and
  successful revalidation after the holding transaction rolled back;
- different-series independence passed between C05 and C06;
- stale-read validation passed with exact SQLSTATE `40001` and no partial writes;
- the six retained-evidence integrity checks passed.

The stale-read run uses the dedicated retained fixture namespace
`T025-STALE-20261016-R1`: series `02550000-0000-4000-8000-000000000001`, V1
`02550101-0000-4000-8000-000000000001`, V2
`02550201-0000-4000-8000-000000000001`, and V3
`02550301-0000-4000-8000-000000000001`. Its first provisioning attempt exposed
the backend-scoped empty placeholder left by the transaction-local
`s2t_fhir.finalizing_baseline` custom GUC after SP02 committed. Recovery retained
SP01/SP02 and ran SP03 and SP04 in separate fresh PostgreSQL backends, followed
by SP05-SP11 in another fresh connection. No C01-C06 fixture was mutated.

The retained final state is V1 `ACTIVE`, V2 `SUPERSEDED`, and V3 `CANDIDATE`,
with lifecycle/candidate-context/activation-context/relationship cardinalities
`5/3/1/1`. The fixture is retained TEST evidence and must not be cleaned up or
replayed through B1.

# Migration 031 — F4C.9B Promotion contract hardening

Technical verification is **CLOSED / PASS for the approved development scope**.
Migration 031 is deployed in TEST and immutable.

| Verification | Result |
| --- | --- |
| Preflight | 12/12 PASS |
| Postdeploy, initial and final | 16/16 PASS each |
| Runtime and rollback restoration | 25/25 PASS and restoration PASS; before/after fingerprint `a81e7d33da6660868b17ab14ddf93786` |
| Retained state | Real Candidate and ACTIVE identities unchanged; fingerprint `d8094a962fcc63babb8d343393d534a1` |
| `T031-CONC-1` rollback | Observed independent-session series lock wait, `00000`, exact restoration |
| `T031-CONC-1` commit | Observed series lock wait, `P3107`, one new activation, one supersession relationship, one ACTIVE |
| `T031-CONC-2` commit | Observed governance item lock wait, `P3104`, REJECTED successor retained, no new activation or lifecycle changes |

The [concurrency closeout](031_concurrency_test_plan.md#test-closeout--f4c9b-closed--pass-for-the-approved-scope)
records the five cases deferred to pre-pilot. Preserve `T031-CONC-1` and
`T031-CONC-2` as permanent synthetic TEST evidence. `T031-CONC-3` and
`T031-CONC-4` were not provisioned.

Migration 032 implements baseline approval and linked gate issuance using an
independent capability and atomic append-only workflow. F4C.9C will expose
that workflow in the application. [Architecture decisions](../03_Decisions/DDL_ARCHITECTURE_DECISIONS_V1.md#migration-032--candidate-baseline-approval-and-release-gate)

# Migration 032 — Governed Candidate approval and provenance

## TEST deployment and application smoke

Implementation, deployment, and scoped technical acceptance are **COMPLETE /
PASS**. TEST preflight and postdeploy both passed **6/6**. The preflight and
immediate postdeploy retained-state fingerprint was
`d8094a962fcc63babb8d343393d534a1`. The matching `candidate-import` Edge
Function was deployed to TEST project `brnybpfcrfbbboslopap` using Supabase CLI
3.5.0.

The new workbook imported and validated with 293 accepted rows and zero
warnings, errors, or quarantined rows. The `VALIDATION_COMPLETED` event has
schema version 2 and a version 1 `provenanceReceipt`. The registered and
observed byte size was 17,439, and both SHA-256 values were
`766d1b1e31d00eb6931d70db1ed84ae87c58b554a3e02dabc319497c42696e05`.
`artifactManifestReused` was true. The existing application UI then
successfully published the replacement Candidate.

| Evidence identity | TEST value |
| --- | --- |
| Version | `TEST-M032-PROVENANCE-01` |
| Request | `4f8541bd-05bc-4ff3-9911-8d5c6ed036fc` |
| Current Candidate baseline | `4fc4a479-c131-4fad-ba0b-207208958250` |
| Current Candidate lifecycle event | `781741f8-d75a-4e5d-b6a4-acab0b8f2722` |
| Superseded previous Candidate baseline | `02ae7fba-e819-4491-9fc8-b1f08a40e739` |
| Unchanged ACTIVE baseline | `8d088953-0f9c-5795-a365-f4b41ba6a493` |
| Unchanged ACTIVE lifecycle event | `743e665a-f32c-5a1c-b84c-409ea42c8fa6` |
| Artifact | `e349b145-1359-4914-a5b9-5e5db00f2a1f` |
| Import run | `0c2800c2-901c-4680-9bf6-5953b6317406` |
| Pinned validation run | `de0afe08-553b-4213-be74-2ed08203f402` |
| Provenance receipt event | `39dec921-e2e0-4a59-98ed-1e5bd5c76b67` |

The initial read-only post-publication verification surfaced `P3205` from two
corrupted Governance Guidance sheet-name literals. After Migration 033, the
final TEST run returned **PASS**. It confirmed `request_published`,
`candidate_current`, `previous_superseded`, `active_unchanged`,
`receipt_matches`, `provenance_recognized`, `no_baseline_approval`,
`no_passing_gate`, and `no_promotion`. [Final verification SQL](032_test_candidate_verification_readonly.sql)

The Migration 032 deployment fingerprint was taken before intentional
Candidate replacement. The separate Migration 033 baseline was taken after
publication. The full application Approval and Promotion workflow remains
pending under F4C.9C, the next functional milestone.

## Deployment and runtime procedures

Apply only under an approved TEST deployment. Quiesce Candidate validation
traffic and let active attempts finish or their leases expire. Run
`032_preflight_readonly.sql`. Apply Migration 032, run
`032_postdeploy_verification.sql` and compare the retained-state fingerprint
with preflight, then deploy the matching candidate-import
Edge version before reopening validation. The database intentionally removes
the legacy completion signature. Old Edge code against 032 and new Edge code
against 031 cannot complete validation. Keep validation paused on a rollout
failure and restore a compatible forward deployment. Do not reintroduce
receipt-free completion. Staged root and replay evidence remains intact.

The version 2 completion event contains a version 1 `provenanceReceipt`
with observed SHA-256 and size and exact request, artifact, import, pinned
validation, attempt, object key, and execution fingerprint. Only the existing
trusted service completion ACL can submit this evidence. A historical
Candidate without a receipt cannot be approved through this path.

`approve_candidate_for_promotion(uuid,uuid,text)` requires
`S2T_BASELINE_APPROVE` and atomically appends the human approval and its
qualifying gate. `get_candidate_approval_state(uuid,uuid)` provides scoped
read-only reconciliation. Reuse of an existing approval requires the same
actor, normalized rationale, current Candidate, and exact evidence. This
does not provide command-level idempotency.

`032_runtime_tests_rollback.sql` refuses to run where a CATO MedicationRequest
series already exists. Use a migrated scratch database for the synthetic
end-to-end acceptance, never the retained application Candidate. Run the
whole script in one direct session or one session-preserving SQL Editor batch.
The default case tests the successful flow and focused failures. To test
historical completion and same-count wrong-coordinate evidence, use a fresh
session for each and prepend one of the following to the complete script:
`select set_config('s2t_fhir.test032_case','legacy',false);` or
`select set_config('s2t_fhir.test032_case','coordinate',false);`.
Require the final runtime-and-restoration PASS. The five Migration 031
concurrency cases remain deferred to pre-pilot.

# Migration 033 — Provenance evaluator encoding repair

Implementation, deployment, and scoped technical acceptance are **COMPLETE /
PASS**. TEST preflight, SQL deployment, and postdeploy succeeded.

The TEST diagnostic reconciled all 293 coordinates using the correct source
and the exact evidence IDs. The deployed function contained two Hebrew sheet
names misdecoded as Windows-1252. Its normalized body MD5
`c2669c35af903b5464d2e15c70e7c479` is reproduced by misdecoding only those two
literals. The 247 surviving coordinates are inferred from the 46 lost
Governance Guidance matches. The observed result was `P3205`.

Migration 033 uses ASCII-only PostgreSQL Unicode escapes for the two
literals. The local regression reproduced the corrupted body fingerprint and
`P3205` at body line 188. TEST postdeploy confirmed exact Unicode bytes, both
ASCII-escaped literals, and zero corrupted literals. The private evaluator
returned `governedRowCount = 293`. Owner, ACLs, and security settings were
preserved. [Migration 033 SQL](../supabase/migrations/033_candidate_provenance_unicode_fix.sql)

| TEST fingerprint | Value |
| --- | --- |
| Corrected function body MD5 | `1188f4dd4134dcb4c1f7cbf1570f8827` |
| Function metadata, unchanged across 033 | `06ca77e846636a14857ff6ec90d0b12d` |
| Retained state, unchanged across 033 | `d5dd0b6edc10dad68193251e033d684a` |

| Immutable migration file | SHA-256 |
| --- | --- |
| `032_candidate_approval_and_provenance.sql` | `321bb4d0c94d5988adacf50b7a8eac278cca3e54035b2c0b0f323be917d740d9` |
| `033_candidate_provenance_unicode_fix.sql` | `2fa0fc103830d73a3ed05cb276125bad7258051f5ddd664f36035fc1f415e185` |

For every manual SQL deployment through PowerShell, explicitly read UTF-8:

```powershell
Get-Content $file -Raw -Encoding UTF8 | Set-Clipboard
```

1. In the TEST SQL Editor, run [033 preflight](033_preflight_readonly.sql) as
   a database operator. Require `PASS` and record the metadata and retained
   state fingerprints.
2. Copy Migration 033 from the repository using the UTF-8 command and apply
   the entire transaction in TEST.
3. Run [033 postdeploy](033_postdeploy_verification.sql). Require `PASS`,
   `governed_row_count = 293`, and both fingerprints equal to preflight.
   This confirms the current Candidate and ACTIVE pairs and absence of
   approval, gate issuance, and Promotion for the Candidate.
4. Rerun the [032 post-publication verifier](032_test_candidate_verification_readonly.sql)
   and require `PASS` before marking that TEST smoke complete.

The five Migration 031 concurrency scenarios remain **DEFERRED TO PRE-PILOT**:
Governance superseded rollback control, Candidate replacement rollback control
and committed winner, and release gate change rollback control and committed
winner. [Concurrency closeout](031_concurrency_test_plan.md#test-closeout--f4c9b-closed--pass-for-the-approved-scope)

# Migration 034 — Optional profile governed read contract

The [migration](../supabase/migrations/034_optional_profile_governed_read_contract.sql)
changes only the no-argument ACTIVE mapping reader and the Candidate mapping
reader with the exact baseline and lifecycle UUID pair. JSON keeps omission as
the representation for an unassigned element profile. See the
[architecture decision](../03_Decisions/DDL_ARCHITECTURE_DECISIONS_V1.md#migration-034--optional-profile-on-governed-mapping-reads).

## Scratch verification

Use a disposable local database migrated through 034 with no CATO
MedicationRequest series. Run [the rollback suite](034_runtime_tests_rollback.sql)
in a fresh direct PostgreSQL session and require the success row after rollback.
In a separate fresh session, run `SET s2t_fhir.test034_case = 'unsupported';`
before running the suite again. The existing import finalization GUC requires
fresh sessions for these independent runs. The suite exercises the SQL import,
validation completion, publication, review, and governed reader RPCs. It
supplies synthetic rows at the staging boundary. Workbook parsing, Storage and
Edge transport are outside this suite.

Local scratch results: the mixed-profile and unsupported-profile cases passed
with rollback restoration. An assigned-only ACTIVE payload matched the
Migration 016 reader output on the same scratch evidence. The two readers
retained their catalog identities, owners, ACLs and security settings.

## Controlled TEST deployment

1. Confirm the target is S2T-FHIR-DDL-Test, project `brnybpfcrfbbboslopap`,
   Migration 033 is in place, and the Preview frontend is at `0376e5c` or later.
2. Run [the reader fingerprint query](034_reader_fingerprint_readonly.sql).
   Require both routines and a successful ACTIVE read. Save the complete
   result and both current definitions from `pg_get_functiondef`. Confirm the
   definitions correspond to Migration 016 for ACTIVE and Migration 023 for
   Candidate. Investigate any unexpected drift before applying the migration.
3. Copy the migration through PowerShell with
   `Get-Content $file -Raw -Encoding UTF8 | Set-Clipboard`.
   Apply the single transaction in the TEST SQL Editor.
4. Rerun the fingerprint query. Compare ownership, ACLs, function settings,
   and the ACTIVE payload fingerprint with the pre-deployment output. Expect
   only the two reader body fingerprints to change.
5. As an authorized TEST operator, run the
   [read-only retained-Candidate verifier](034_test_candidate_verification_readonly.sql).
   Require 293 distinct nodes, 238 omitted profiles, zero identity, hierarchy,
   or payload mismatches, the exact current Candidate and ACTIVE events,
   recognized provenance, and incomplete review. The transaction uses the
   existing TEST reviewer identity for the Candidate RPC and the anon role for
   the ACTIVE RPC. The subject claim is transaction-local and is never emitted.
6. In Preview, confirm the retained Candidate opens in the governed table,
   assigned and unassigned mappings render, the ACTIVE table still renders,
   and the approval workflow still reflects actual review progress.

A failure inside the deployment transaction rolls back both reader
replacements. If verification fails after commit, pause acceptance and compare
the captured definitions and metadata. Use a separately reviewed forward
migration to restore the two previous definitions or correct the specific
fault. Preserve all retained evidence and lifecycle state.
