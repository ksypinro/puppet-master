# Phase 4 C–E completion record

Date: **17 October 2026**. Status: **C05, D01–D05 and E01–E04 passed their implementation gates**. The earlier C01–C04 gates remain passed. **Full Phase 4 remains incomplete and unqualified.**

## Modules and evidence

| Module | Completed scope | Focused coverage in the final suite |
|---|---|---|
| C05 | Invalidation, process/session identity, observer cleanup, dropped/unsupported notification polling, bounded observe/expand | NativeInvalidationTests: 12; NativeAXSnapshotterTests: 3; NativeWorkerTests: 11; NativeWorkerDeadlineTests: 3 |
| D01 | Immutable original receipts before live validation; separate current verification; migration and redaction | NativeReceiptTests: 7 |
| D02 | Canonical shared lease, immediate contention refusal, cross-journal recovery, crashed owner | NativeSchedulerTests: 6 |
| D03 | One-use permits, state transitions, durable cut points, validated immutable reports and rejected-conflict diagnostics | NativeDispatchTests: 7; worker and semantic failure coverage |
| D04 | Targeted independent cancellation, bounded worker containment, client EOF/SIGINT handoff | NativeCancellationTests: 4; NativeWorkerTests: 11; NativeWorkerDeadlineTests: 3; input safety coverage |
| D05 | Trusted evidence provenance, independent causal/state/cleanup axes, unresolved admission fences | NativeReconciliationSafetyTests: 6; public-receipt verifier case |
| E01 | Fresh typed read-only predicates, parent budgets, clipped ancestor visibility, public receipt baselines | NativeVerifierTests: 8; NativeWorkerDeadlineTests: 3 |
| E02 | Advertised press, typed boolean ensure/numeric writes, immediate fresh preconditions | NativeSemanticActionTests: 9; NativeSemanticSafetyTests: 3 |
| E03 | Exact replacement, focused receiver/window identity, UTF-16 ranges, supported item selection | NativeTextActionTests: 6; NativeFocusSelectionTests: 7; schema contract cases |
| E04 | Advertised reveal with viewport proof, stale reparent refusal, retirement of legacy mutation bypass | NativeRevealTests: 5; NativeLegacyMigrationTests: 1; registry and schema contract cases |

The focused counts overlap across modules. They are not additive qualification-case counts. All focused cases are included in the **221-test Swift suite**.

## Material repairs found by acceptance work

- Notification registration had suppressed fallback polling. Dropped events now trigger bounded fresh reads; late reads cannot publish success after the original deadline.
- Late process-termination events now require matching PID, process start and observation generation. Unavailable event identity leaves fresh-process polling authoritative.
- Retained AX handles had bypassed fresh parent membership validation. Every registered parent edge is checked before use; reparenting requires a new observation.
- Receipt replay now also happens inside the service before worker/lease validation, closing the race after the CLI lookup. Diagnostics and native error codes survive replay. Migration failure rolls back and preserves existing keys/history.
- Dispatch reports bind the complete durable permit identity and reject inconsistent unit facts. Conflicting late reports cannot overwrite the original and are retained as diagnostic events.
- Client loss requests cancellation through the supervisor; report/cleanup ownership survives. A cancellation acknowledgment cannot turn delivered work into non-dispatch.
- No-dispatch evidence with unfinished cleanup no longer clears the recovery fence.
- Worker queue waiting, writes, header reads and body reads now share one monotonic deadline. Partial traffic cannot renew it. A native wait uses its declared budget plus at most 500 ms response grace rather than a fixed six-second transport timeout.
- Semantic preconditions are checked again after capability discovery. Text matching uses exact UTF-16 units; canonical Unicode equivalence cannot satisfy an exact replacement baseline/readback. Focus verifies the actual receiver and selected window.
- Visibility clips all bounded ancestor viewports; overlap with the outer window alone cannot prove reveal success.
- A distinct `select_item` v2 operation implements restricted writable row/tab selection. It never substitutes drag or press. Examples freeze focus, range/item selection, replacement and reveal shapes.
- Legacy path/label re-resolution and direct AX mutation implementations were removed. New legacy actions return `MIGRATION_REQUIRED`; historical v1 records remain readable.

## Final retained verification

```sh
python3 tools/qualify_macos_phase4.py --suite offline \
  --run-dir evals/macos-driver/phase4/runs/2026-10-17-cde-completion
python3 tools/check_macos_phase4_gate.py \
  --report evals/macos-driver/phase4/runs/2026-10-17-cde-completion/phase4-qualification.json
```

[Final source-bound report](../../../evals/macos-driver/phase4/runs/2026-10-17-cde-completion/phase4-qualification.json): **pass**, sources unchanged, cleanup complete.

- SwiftPM: **221 tests passed**, exit 0.
- Phase 4 Python runner/gate regression suite: **9 tests passed**, exit 0.
- Report retains exact commands, stdout/stderr artifacts and their SHA-256 hashes.
- `git diff --check`: passed. Native v2 schema/examples are checked by NativeContractTests in the Swift suite.
- Gate reducer exits 2 as expected: remaining unchecked modules F01–L02 keep implementation/full completion false. Its only report-validation error is the explicit list of those unfinished modules; no source-inventory mismatch is present.

## Qualification limits and next module

These are fake AX/clock/observer-lease tests, isolated SQLite/lease/socket tests and owned no-op/headless process checks. No real AX mutation, event posting, fixture UI workflow or deferred app/hardware/session case was executed. Simulated app counters prove state-machine behavior, not real application-model acceptance.

The ledger still has **0/36 required live matrix cases passed**. TextEdit/Finder/Calculator, real crash/permission/session transitions and the existing deferred tests remain pending. No full Phase 4 or product release-readiness claim follows from these implementation gates.

**Next: F01**, followed by F02/F03 in order, then the remaining G–L modules. Preserve existing live-test deferrals.
