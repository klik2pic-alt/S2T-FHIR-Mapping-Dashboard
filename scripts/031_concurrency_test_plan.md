# Migration 031 two-session concurrency verification

TEST only. Provisioning and each committed winner require approval for the new
disposable fixtures. No fixture teardown is provided. Never substitute the
retained F4C.9A Candidate, its ACTIVE version, C01–C07, or the Migration 025
retained stale fixture for a T031 fixture.

## TEST closeout — F4C.9B CLOSED / PASS for the approved scope

Migration 031 is deployed in TEST and immutable. Preflight passed **12/12**,
initial and final postdeploy each passed **16/16**, and runtime passed
**25/25** with full rollback restoration. The before/after runtime fingerprint
was `a81e7d33da6660868b17ab14ddf93786`. The retained-state fingerprint was
unchanged at `d8094a962fcc63babb8d343393d534a1`. The real Candidate and
ACTIVE identities were unchanged.

| Executed case | Result | Observed evidence |
| --- | --- | --- |
| T031-CONC-1 rollback | PASS | Independent-session series lock wait, SQLSTATE `00000`, exact fixture restoration. |
| T031-CONC-1 commit | PASS | Series lock wait, SQLSTATE `P3107`, exactly one new activation, one supersession relationship, and one ACTIVE baseline. |
| T031-CONC-2 commit | PASS | Governance item lock wait, SQLSTATE `P3104`, REJECTED successor persisted, and no new activation or lifecycle changes. |

The product owner approved this reduced development-phase acceptance scope.
The following cases were **DEFERRED TO PRE-PILOT**:

- Governance superseded rollback control.
- Candidate replacement rollback control.
- Candidate replacement committed winner.
- Release gate change rollback control.
- Release gate change committed winner.

`T031-CONC-1` and `T031-CONC-2` are permanent synthetic TEST evidence.
Preserve their committed state. `T031-CONC-3` and `T031-CONC-4` were not
provisioned and are outside this closeout. The remaining instructions and
result matrix describe test procedures and expected outcomes for separately
authorized future work.

## Historical evidence and reuse

| Existing evidence | Reuse for 031 |
| --- | --- |
| 023 concurrency design, provisioning, verifier and test plan | Reuse the series-isolation design, independent backends, lock observer, rollback-first sequence and exact post-state verification. |
| 023/024 closure and C01-R2 rollback harness | Historical evidence. Original C01-R1 exception remains recorded. |
| C03 review versus replacement and C04 governance mapping-link versus replacement | Different workflows. C03 lacks a gate; C04 does not exercise the release-approval action lock. |
| C05 promotion versus promotion and C06 promotion versus replacement | Reuse sequencing only. The historical gates predate 031's linked approval requirement. Preserve their rows. |
| C07 different-series independence and the earlier review concurrency guide | Prior evidence only. |
| 025 stale-test provisioning, resume scripts and verifier | Reuse the one-finalization-per-backend pattern and V1 ACTIVE / V2 Candidate / V3 unpublished layout. The retained R1 fixture is already consumed. |
| 031 rollback runtime suite | 25/25 verified in TEST. Its same-transaction replay proves classification and cardinality for that replay, separate from the wait and visibility tests below. |

Publication still uses its own error contract, including raw `40001` for
applicable publication staleness. The waiting operation in this plan always
invokes the **public promotion wrapper**. Assert its exact SQLSTATE, not an
error substring or raw legacy `40001`. Deadlocks, timeouts, ambiguous
classifications, and missing wait observations are failed or inconclusive runs.

## Fixture design and approval boundary

Cases 1–4 use independent `T031-CONC-1` through `T031-CONC-4` series with
UUID prefixes `0311` through `0314`. Each contains V1 ACTIVE, V2 Candidate
with completed review and a passing gate linked to its current approval, and
unpublished V3 with committed import. Two fixture-only principals model the
authenticated callers. The generator uses the hash-pinned historical template
and inserts linked approvals for V1 and V2, including before V1's seed
activation. It emits files locally.

Provisioning commits synthetic principals/capabilities, series/registry,
artifacts/imports/mappings, publication and review, validation/gates and
approval evidence, and V1's activation. Five stages run in **five fresh
backends**. In particular, stages 02, 03 and 04 each finalize exactly one
baseline and must run in different direct sessions because of the finalization
GUC placeholder. Stage 05 contains several guarded transaction checkpoints.
Stop on any error. Already committed stages remain evidence. Inspect the
prefix with owner-side reads before any recovery. Keep the generated files and
do not restart the whole package against a partial fixture.

For a separately approved future fixture only, from the backend workspace
root in PowerShell with the direct TEST connection already configured, set
`$approvedScenario` to the approved case number. The completed development
checkpoint has no pending provisioning work.

```powershell
$fixtureDir = New-Item -ItemType Directory -Path (Join-Path $env:TEMP ('t031-conc-' + [guid]::NewGuid()))
& ./scripts/031_concurrency_prepare_fixture.ps1 -Case $approvedScenario -OutputDirectory $fixtureDir.FullName
foreach ($stage in 1..5) {
  $file = Join-Path $fixtureDir.FullName ('031-conc-{0}-stage-{1:00}.sql' -f $approvedScenario,$stage)
  & psql -X -v ON_ERROR_STOP=1 -d "$env:TEST_DATABASE_URL" -f $file
  if ($LASTEXITCODE -ne 0) { throw "Stop: fixture $approvedScenario stage $stage failed" }
}
```

## Lock and result matrix

| Case | Session A holds | B must wait on | B after A rollback | B after approved A commit |
| --- | --- | --- | --- | --- |
| 1. Same Candidate | Successful governed V2 promotion, transaction still open | A on the same series | `00000`; B checks deferred constraints and rolls back | `P3107` already applied; exactly one V2 activation, V1 superseded, and exactly one ACTIVE |
| 2. Approval successor | Exact governance item row lock and uncommitted REJECTED successor; no series lock | A at the governance stage, after B obtains its earlier locks | `00000`; B rolls back | `P3104` governance incomplete; only the rejection persists |
| 3. Candidate replacement | Governed V3 publication replacing V2, transaction open | A on the same series | `00000`; B rolls back | `P3101` stale Candidate; V3 Candidate, V2 superseded, V1 ACTIVE unchanged |
| 4. Gate change | Rollback control: old gate row lock alone. Commit run: explicit series-first operator lock and a FAILED successor evaluation | A on the old gate in the control, or on the series in the commit run | `00000`; B rolls back | `P3105` release gate blocked; the FAILED successor gate and its results persist, V1 ACTIVE unchanged |

The baseline activation integrity trigger acquires the series lock and locks
the exact current Candidate lifecycle event before proceeding. It takes the
Candidate version, prior ACTIVE version and lifecycle event, registry, exact
publication context, baseline artifact, artifact and import locks, then
validation and expected gate locks. It calls the shared readiness evaluator
after obtaining those locks. The later governance trigger takes the exact
gate result, governance item and approval action locks in that order and
evaluates again. In case 2 A holds the item without asking for any lock that B
holds. B's initial predicate can see the old approval while A's successor is
uncommitted. The post-lock predicate runs through a fresh READ COMMITTED
statement snapshot and can see the successor after A commits. Promotion's
governance trigger explicitly requires READ COMMITTED.

The old-gate-only control in case 4 isolates the gate row wait. The commit run
uses a privileged append-only gate write with an explicit series-first
operator protocol. The database schema and existing owner-side write pattern
support it. This package does not establish a browser gate-update API or
prove that every external gate writer follows that lock order. A gate writer
that takes child/parent locks out of order could deadlock with promotion.
Testing a FAILED successor exercises the exact `P3105` branch. A replacement
PASSED gate with a different ID is also stale but need not map to `P3105`.
The four tests establish the specified ordering and visibility only under the
observed execution, not general freedom from deadlocks or higher-isolation
behavior.

## Manual two-session sequence

Use direct PostgreSQL sessions, not a transaction pooler. Two SQL Editor tabs
do not establish durable independent backend affinity across Runs. The
historical R1 C01 exception is evidence of why that matters.

For each case open **two PowerShell windows** in the backend workspace root.
Set the case number in both. Choose `rollback` first. Use `commit` only when
the specific winner and its retained evidence have been approved.

Session A:

```powershell
$scenario = 1
$release = 'rollback'
$env:PGAPPNAME = "t031-conc-$scenario-a"
psql -X -v ON_ERROR_STOP=1 -v scenario=$scenario -v worker=a -v release=$release -d "$env:TEST_DATABASE_URL"
```

Session B:

```powershell
$scenario = 1
$release = 'rollback'
$env:PGAPPNAME = "t031-conc-$scenario-b"
psql -X -v ON_ERROR_STOP=1 -v scenario=$scenario -v worker=b -v release=$release -d "$env:TEST_DATABASE_URL"
```

1. In **both** psql sessions run `\i scripts/031_concurrency_capture.psql`.
   This is the read-only prerequisite. It checks the isolated namespace,
   committed replacement import, unused lifecycle, and exact authenticated
   readiness/approval. Record both distinct PIDs and confirm identical
   Candidate, ACTIVE and gate IDs. Capture uses the fixed synthetic subjects
   internally; no token is involved. Obtain the pristine evidence row in A
   before a run by setting `\set release rollback` and running
   `\i scripts/031_concurrency_verify.psql`. Then restore the chosen
   `release` setting in A so it matches B.
2. In **A** run `\i scripts/031_concurrency_a.psql`. Wait until the script
   returns its “Hold A open” instruction. Leave the transaction open. A has
   flushed deferred constraints. In **B** run
   `\i scripts/031_concurrency_b.psql`. Leave it waiting.
3. In **A** set `\set b_pid <B's recorded numeric PID>`, then run
   `\i scripts/031_concurrency_observe.psql`. Capture the rows showing the
   expected B application name, an active lock wait, and A in
   `pg_blocking_pids(B)`, plus tuple/transaction lock diagnostics. The wait
   often appears as `transactionid`, so corroborate it with A's acquisition
   path and the relation/tuple evidence when available. If B already returned,
   the wait is absent, the blocker is wrong, or a timeout occurred, roll back
   A and treat the run as inconclusive or failed.
4. In **A** type `ROLLBACK;` for the rollback control, or type `COMMIT;`
   only for the explicitly approved winner after the wait was verified. B
   prints its exact observed and expected SQLSTATE, checks deferred
   constraints if the RPC succeeded, and always issues its own rollback.
   If interrupted, explicitly roll back any open session before proceeding.
5. In **A** after B has ended, run
   `\i scripts/031_concurrency_verify.psql` with the actual release mode.
   Require `evidence_result=PASS`, B's exact SQLSTATE and the recorded lock
   wait as separate evidence. Save all three. For rollback controls the
   final identities and counts must match the pristine evidence row. For
   commit variants preserve the exact winner rows and do not replay that
   consumed case. The verifier is scoped to the original psql capture.

If the authorization to commit a scenario winner is absent, stop at its
rollback result. Classifying a concurrent loser against newly committed state
requires the corresponding approved commit run.
