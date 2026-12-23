# D — Journal, scheduler, cancellation and reconciliation

Output: every mutation has a durable owner and one dispatch authority. Read current `Journal.swift`, `RuntimeSupport.swift` and the existing journal fault tests before changing behavior.

## D01 — Store and retrieve original receipts before live validation

**Depends on:** A02. **Files:** `S/Journal.swift`, `S/NativeReceiptStore.swift`, `T/NativeReceiptTests.swift`.

**Steps:** add a transactional migration for versioned redacted canonical receipts and fingerprints; retain old records and keys. Perform same-key lookup after decode/access checks but before AX trust/target/snapshot checks. Identical requests return the stored result; differing fingerprints produce conflict. Persist verification and message fields rather than reconstructing them from one outcome string. For legacy rows with incomplete receipt data, return an explicitly legacy/incomplete representation; never invent lost fields. Do not persist raw new text or old clipboard content just to reproduce a receipt. Expose historical dispatch receipt separately from current verification status.

**Acceptance:** `NativeReceiptTests`: repeat after 30 seconds/target exit/helper restart; conflict; concurrent requests; lost response; migration from current DB; failed migration rolls back; redaction survives export. A poisoned AX backend must receive zero calls on receipt lookup. **Stop:** do not broaden journal pruning or retention in this module.

## D02 — Canonical desktop lease and serial admission

**Depends on:** D01/C02. **Files:** `S/NativeScheduler.swift`, `S/RuntimeSupport.swift`, `T/NativeSchedulerTests.swift`; audit existing browser/profile lease callers.

**Steps:** separate journal state paths from the production GUI-session lease location. Validate canonical lease ownership/modes. Add lease epochs and a serial mutation owner, including focus/draft/clipboard preparation. Add a canonical session recovery index pointing to outstanding action journals/epochs; failure to read an outstanding referenced journal fails closed. Update the index durably before granting dispatch authority, so changing `MACOS_DRIVER_STATE_DIR` cannot evade recovery. Reject or boundedly queue new mutations; declare the policy and use it consistently. Migrate existing browser/native profile input lease acquisition to this shared mechanism, avoiding nested locks by passing an internal scheduler context. Unknown prior dispatch or unresolved held input fences new work; read-only status/reconciliation remains available. Lease release on process death does not override unresolved journal/worker fencing.

**Acceptance:** competing native clients, browser versus native, separate state dirs, nested profile call, expired queue, crashed owner and uncertain recovery. Exactly one mutator can hold authority. Fake isolated test leases must not enable real emitter calls. **Stop:** service admission alone does not dispatch input.

## D03 — One-use dispatch permits and state machine

**Depends on:** D02/C03/C04/B01. **Files:** `S/NativeActionCoordinator.swift`, `S/NativeWorkerProtocol.swift`, `T/NativeDispatchTests.swift`.

**Steps:**
1. Define reducer transitions: received → admitted → intent committed → ready → dispatch possible → dispatch report → verification/cleanup. Rejection is possible only before any possible side effect; focus/clipboard changes get their own recorded steps.
2. Coordinator persists the one-use permit bound to action, worker, lease epoch and deadline before handing it to the worker/emitter. Worker deduplicates permits within its epoch and rechecks volatile guards before invoking AX. A replacement worker cannot reuse an old permit.
3. Persist native error and emitted prefix on return. Lost IPC acknowledgment remains possible dispatch; do not resend on reconnect. Allow affirmative worker evidence of no dispatch to resolve that permit without rewriting past facts.
4. Make late reports idempotent. Conflicting/duplicate terminal reports fail closed and are retained as diagnostics. Journal commit failure before the marker prevents work; after the marker it preserves uncertainty.

**Acceptance:** deterministic cut tests before/after intent, marker, permit send, call, app commit and receipt commit. Expected oracle count is 0 before dispatch and 1 after the fixture commit; ambiguous boundaries stay unknown. Recovery causes no increment. **Stop:** no retry loop around a mutating IPC exchange.

## D04 — Cancellation and hung-worker containment

**Depends on:** D03. **Files:** `S/NativeCancellation.swift`, supervisor/worker/coordinator integration, `T/NativeCancellationTests.swift`.

**Steps:** implement cancel by action/request identity on the independent control channel. Before permit issuance, revoke admission and record no dispatch. After possible dispatch, cancel future units and report cancellation acknowledged separately from action outcome. Deadline expiry uses the same stop path. A watchdog fences/terminates only an owned stuck worker and invalidates its refs. SIGINT/client disconnect follows an explicit documented policy: request cancel, perform bounded status handoff, retain recoverable action identity. The supervisor remains owner until receipt/cleanup is settled. Add hooks for G03 emergency release; until G03 lands, no synthetic held input is supported.

**Acceptance:** cancel before intent, after intent, after permit, during hung AX and after app commit; repeated cancel; late response; client death; supervisor crash; cancel latency target from A01. Verify no unrelated process is signaled. **Stop:** cancellation acknowledgment never means rollback.

## D05 — Evidence-driven reconciliation and admission fences

**Depends on:** D04; verifier evidence provider completes in E01. **Files:** `S/NativeReconciler.swift`, `S/Journal.swift`, `T/NativeReconciliationTests.swift`.

**Steps:** add append-only reconciliation records binding original action, public evidence and verifier version. Separate state satisfaction, causal acceptance and cleanup completion. Positive acceptance requires a new receipt/counter transition with sufficient identity/baseline evidence; an equal value alone cannot prove exactly-once causation. Evidence of definite non-dispatch must come from the fenced emitter/worker protocol, not absence of a visible result. Never accept a caller boolean saying success. Repeated/incompatible evidence is rejected or idempotent. Expose which fence remains and why; unreconcilable actions remain blocked rather than being cleared by deleting a database or choosing another state directory.

**Acceptance:** valid fresh receipt, preexisting receipt, wrong target/process/action, forged evidence, unchanged value, conflicting evidence and repeated reconciliation. Private oracle data cannot be supplied as public acceptance proof. **Handoff:** a later E01 verifier can supply authenticated internal evidence, without changing D05 semantics.
