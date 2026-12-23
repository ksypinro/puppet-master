# L — Qualification ledger and final completion audit

Output: an auditable completion claim tied to evidence. Do not change Phase 10/release status merely because Phase 4 passes.

## L01 — Machine-readable ledger and capability matching

**Depends on:** all K results, including explicit blocked/deferred rows if the gate cannot close. **Files:** `docs/macos-driver/phase-4-qualification.json`, `tools/check_macos_phase4_gate.py`, `tools/test_phase4_gate.py`, capability loader from J03.

**Steps:**
1. Load the frozen A01 matrix and every run report; require each mandatory case exactly once in the selected qualified cohort or explicitly resolve repeated runs with retained failure/fix history. Do not select only favorable rows from incompatible builds.
2. Validate environment, schema/runtime/fixture/source hashes, source unchanged flag, oracle identity, artifact existence/integrity, result, timing and cleanup. A report written by the driver is not itself the independent application oracle.
3. Calculate separate `implementation_complete`, `scoped_semantics_qualified`, `native_route_qualified`, `real_apps_qualified`, `phase4_complete` and `release_ready` fields. The last remains governed by the wider release plan, not Phase 4. All required deferred/blocked/inconclusive/missing cases keep `phase4_complete=false`.
4. Expose qualification only for the exact current matching build/environment/operation/mechanism. A stale or modified ledger cannot confer status. Document that local hashes provide integrity checking, not a cryptographic certification by an external reviewer.

**Acceptance:** tampered/missing artifacts, changed source, wrong app version, optional-only passes, skipped required rows, unsupported-as-pass and cleanup failure all keep the gate closed. A complete synthetic report set tests the positive reducer, labelled mock. The actual complete flag requires real K evidence.

## L02 — Final source/evidence audit and documentation update

**Depends on:** L01. **Files:** `task.md`, `implementation-and-validation.md`, runtime README, skill runtime-status reference, this plan's checklist/handoffs.

**Procedure:** map each P03 deliverable and native first-release capability to code, focused tests and live evidence. Inspect direct AX/CGEvent mutation call sites to ensure they cannot bypass coordinator/lease/permits; inspect policy refusal, uncertain-result handling and cleanup paths. Verify old native refs cannot mutate, current profiles use the new core and unsupported variants remain explicit. Check real-app workflows used the driver for the action rather than shell setup. Confirm the required deferred rows were actually reopened and passed before closing the gate.

Update documentation with exact source/build/OS/app matrix, current limits, known unsupported cases and report links. If evidence is incomplete, write the precise remaining module/case IDs and keep Phase 4 partial. Preserve prior qualification reports as historical evidence.

**Pass:** a reader can independently follow every completion claim to its oracle-backed artifact and reproduce the frozen suite. No statement equates emitted input with application success, cancellation with rollback, AX read-back with document persistence, or model review with human review. The final user summary states what is implemented, what passed, what remains and whether Phase 4 is actually complete.
