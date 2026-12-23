# A — Freeze scope, contracts and test seams

Read the [master plan](../phase-4-completion-plan.md) first. Output of this phase: compiling types, strict examples and a frozen acceptance matrix; no live input.

## A01 — Freeze the completion matrix and engineering limits

**Depends on:** the existing Phase 4 analysis. **Files:** add `phase-4-plan/acceptance-matrix.json` and `phase-4-plan/decisions.md` beside this file. Read `implementation-and-validation.md` P03 and first-release item 2, `test-plan.md` T04–T07/T09/T15–T26/T32–T34, and the deferred backlog.

**Steps:**
1. Give each required operation its own row: observe/resolve, press, ensure boolean, numeric value, focus, text/range selection, replace, insert, append, key/hotkey, foreground move/click, clipboard paste, scroll/reveal, menu/modal, standard drag, cancel and reconcile.
2. Separate positive support from mandatory refusal cases. Require left single/double and right click; keep middle/triple/modifier/long-press variants optional until explicitly added and qualified. Specify which key/modifier set and text modes form the first supported tier.
3. Add cross-cutting rows for same-instance identity, incomplete trees, disabled/read-only/secure targets, policy denial, interference, duplicate keys, crashes and cleanup. Map each row to a module and original test ID.
4. Add real-app rows for TextEdit/Finder/Calculator and required environment rows. Copy existing deferral status rather than treating them as optional passes.
5. Freeze master-plan limits and exact version policy. Record supported OS build selection as a qualification input, not a fabricated constant.

**Row shape:** `case_id`, `operation`, `required`, `original_test_ids`, `owner_module`, `environment`, `oracle`, `preconditions`, `expected_dispatch`, `expected_verdict`, `status`, `evidence`. Start every status at `not_run` or `deferred`.

**Acceptance:** every P03 deliverable and required native release capability maps to at least one positive row and relevant negative rows; no required row has `unsupported` as its expected successful behavior. Review against the source docs. **Stop:** do not write runtime code in A01.

## A02 — Define the v2 native wire contract

**Depends on:** A01. **Files:** add `S/NativeContracts.swift`, `SC/native-control-v2.schema.json`, `EX/native-v2-*.json`, `T/NativeContractTests.swift`; change the shared decoder only enough to recognize the new version without dispatching it.

**Steps:**
1. Define typed request envelopes for `native.observe`, `native.expand`, `native.action`, `native.wait`, `native.action.status`, `native.action.cancel`, `native.action.reconcile`, `native.session.status` and `native.session.close`. Internal worker commands use a separate non-public enum, never arbitrary shell/AX attribute execution.
2. Define discriminated action payloads for the A01 operation set. Require delivery constraints, an opaque ref, expected state where overwriting, timeout and idempotency key. Coordinate actions additionally require named coordinate space and geometry generation. Text payloads require mode and mechanism; disallow ambiguous `type`.
3. Define result axes separately: dispatch (`not_dispatched`, `may_have_dispatched`, `dispatched`), outcome, verification, cleanup, emitted units and evidence IDs. Define `already_satisfied` only for ensure operations. Name redacted typed errors and unavailable reasons.
4. Specify request fingerprinting: same version, operation, semantic payload and authorization constraints; preserve v1 fingerprint behavior for old records. Define request-ID handling explicitly. Do not include ephemeral connection IDs in the semantic fingerprint.
5. Reject unknown keys, bool-as-number, NaN/infinity, oversized strings/arrays, invalid ranges, unknown enum values and invalid action/field combinations before service startup.

**Acceptance:** `NativeContractTests` validates valid examples against both schema and decoder; invalid pairs fail identically. Current v1 browser/media schemas remain unchanged. **Stop:** new operations return a truthful not-implemented result until their modules land; no success stub.

## A03 — Introduce injectable backend and scheduler interfaces

**Depends on:** A02. **Files:** add `S/AXBackend.swift`, `S/NativeRuntimeInterfaces.swift`, `T/Support/FakeAXBackend.swift`, `T/Support/FakeNativeClock.swift`, `T/NativeInterfaceTests.swift`.

**Steps:**
1. Define worker-local `AXHandle`, typed attribute values/results and backend methods for attribute/action discovery, indexed children, writability, action invocation, typed write, ownership and equality. Preserve error code plus safe context; no raw document text in errors.
2. Define clock, cancellation-token, event-emitter, journal-store and process-identity protocols. Event emitter reports attempted/emitted prefix, never application acceptance.
3. Implement fakes with a call log, graph nodes, per-call faults, identity replacement and barriers. Include a poisoned dependency that fails if unexpected input or AX work occurs.
4. Specify executor confinement: AX handles and CF objects remain on the worker executor; only value-type DTOs cross IPC. Do not use unchecked Sendable to silence ownership mistakes.

**Acceptance:** `NativeInterfaceTests` demonstrates no real AppKit/AX event invocation; fakes can simulate known absence, timeout, duplicate children and changed object identity deterministically. **Handoff:** publish the exact interface signatures before B/C/D start.
