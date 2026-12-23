# K — Qualification, one evidence slice at a time

Output: retained evidence for the exact frozen matrix. A live module is passed only after execution and oracle comparison; implementing its case definitions is insufficient. Existing deferred work requires its scope to be reopened by the user before execution.

Common prerequisites: F03 runner, J integration, current source/build hashes, owned scratch root, independent oracle and a declared scope file. Run one module/case subset first; retain first failures and fixes. No paid model calls are required to qualify the native runtime. Use explicitly recorded binary paths rather than an automatically selected stale release build.

## K01 — Complete offline and schema regression

**Depends on:** J03. **Files:** focused tests created in A–J, `tools/test_phase4_*.py`, runner offline suite.

**Procedure:** build current package; run all new focused Swift test classes, then the full current Swift suite; run Phase 4 Python tests and affected existing runner tests. Check nonzero test inventory against the matrix. Exercise crash reducers with deterministic seeds, invalid schemas, fail-closed capability checks and replay with a poisoned executor. Hash inputs before/after. Fix failures in their owning module; rerun affected tests and then the complete offline set.

**Commands:** `swift test --package-path runtime/macos-driver`; `python3 -m unittest discover -s tools -p 'test_phase4_*.py'`; then the implemented runner's `--suite offline --run-dir <absolute-new-dir>`.

**Pass:** all required offline cases pass, no input emitter invoked, existing v1 contracts still pass, and evidence records exact inventory. **Does not prove:** live AX timing, event routing or application behavior.

## K02 — Owned positive native interaction matrix

**Depends on:** K01/F03. **Procedure:** use owned fixture only and a declared foreground session. Execute suites `semantic`, `input`, `text`, `composite` separately. For each operation: record baseline; observe through the driver; select issued refs; perform one bounded action; wait through the driver; collect independent fixture state; compare intended target/effect count; verify cleanup. Test both new desired state and already-satisfied ensure. Repeat the frozen deterministic seeds; repeated runs do not replace missing variants.

**Coverage:** advertised press/reveal; toggle/numeric setter; focus/selection; replace/insert/append; explicit clipboard paste; required pointer variants; key/hotkey; nested scroll/search; menu/cancel; drag. Each row records exact mechanism and app/control implementation.

**Pass:** all declared supported positive rows pass actual model/event/state oracles; no global success inferred from one form submission. An unavailable advertised reveal action is unsupported for that target, so add a genuinely supporting fixture before claiming a positive reveal pass. **Blocker:** AX permission absent → blocked, no automatic grant/reset.

## K03 — Owned refusal, interruption and recovery matrix

**Depends on:** K02/D–I fault support. **Procedure:** execute `--suite faults` with deterministic barriers at every relevant cut. Cover deep/failed traversal, duplicate targets, same-process replacement, stale ref/geometry, disabled/read-only/secure controls, focus/draft interference, same-key conflicts, journal failure, worker/client/supervisor failure and cancellation after each held-input prefix. Some replacement cases remain deferred until explicitly reopened; record those rows accordingly.

**Oracle assertions:** zero target effects for pre-dispatch refusal; one committed effect after the fixture commit; no additional effect from recovery; exact emitted prefix plus owned releases; cancel/status latency within A01 bounds; original receipt unchanged on replay. Runtime must remain unknown where its public evidence is insufficient even when the private oracle knows the answer.

**Teardown:** live lost-response cases must eventually expose a genuine public fixture receipt or authoritative no-dispatch evidence so the admission fence can be reconciled without deleting state. Permanently unknowable cases can be tested with fake emitters; do not bypass a live unresolved fence by switching directories. If a live case cannot be reconciled, stop subsequent mutation cases and retain the blocker. If its target has already exited and public evidence is irrecoverably lost, a separately authorized closed-target operator disposition may restore admission for subsequent work. This is an administrative acknowledgement of unknown outcome, never a passing case or substitute for causal evidence. The failed campaign stays failed; any later qualification uses a fresh run and full original requirements.

**Expected-unknown contract:** apply [K-expected-unknown-v1](k-expected-unknown-contract.md). Permanently unknowable post-dispatch losses qualify through mandatory, current deterministic safety tests with fake emitters. Their live counterparts must be recoverable or authoritatively undispatched. The drag target-exit variant pairs a real exit after preparation/before emission with named offline post-down guard, dispatcher, release, journal/fence and no-replay tests. Both planes are required; neither proves live post-down timing. The gate publishes offline safety qualification separately from application acceptance and runtime readiness. An expected-unknown label or operator abandonment never waives a live unresolved fence or incomplete cleanup.

**Implemented paired recovery adapters:** the contract extension defines four recoverable client/worker/supervisor cuts and 18 held-input variants (126 prefix cases). Permanent loss remains mandatory offline evidence; a live unknown receipt never passes by designation. See the exact cuts, timing checks and coverage limits in the contract.

**Pass:** every required fault cut and cleanup case passes; no wrong-target/duplicate/false-success defect. A timeout blamed on the fixture is still a failed case unless the expected conservative result and timing bounds were met.

## K04 — TextEdit scratch-document qualification

**Depends on:** K03/J02/H/I; user reopens deferred T32 scope. **Files:** `tools/macos_phase4_textedit.py`, `NativeDocumentEditorCapability.swift`, the read-only `DriverTextEditProbe`, and app case manifest. See the [implemented K04 contract](k04-textedit-contract.md); implementation does not mark this live module passed.

**Procedure:**
1. Record OS/TextEdit version, chosen plain-text encoding/newline policy and owned unique scratch filename. Inventory existing documents for preservation; do not close or alter them.
2. Through the driver, create/select an owned document, enter the Unicode/multiline test payload, choose plain text if needed and save through observed menu/dialog controls to the scratch path. Programmatic shell writes may prepare unrelated fixture data but must not perform the target create/type/save action.
3. Use the filesystem oracle to compare saved bytes/encoding, and UI evidence to confirm document path and dirty state. Reopen the owned document through the driver if required for persistence evidence.
4. Exercise changed-draft/duplicate-title variants in owned windows; refuse ambiguous actions. Close only owned documents and handle their sheets according to the test's declared intent.

**Pass:** exact saved content plus path/UI evidence, no mutation to existing documents, no hidden typing or filesystem fallback. **Blocker workaround:** if a required menu/dialog operation is unsupported, add its narrowly scoped semantic/key capability through E/G/I and rerun; do not count a shell-saved file as success.

## K05 — Finder scratch-tree qualification

**Depends on:** K03/J02/I02; user reopens deferred T33 scope. **Files:** `tools/macos_phase4_finder.py`, the read-only `DriverFinderProbe`, and app case manifest. See the [implemented K05 contract](k05-finder-contract.md); live qualification remains outstanding.

**Procedure:** create an owned scratch parent and sentinel files as setup; record their filesystem identities. Through Finder controls/menus/keys, create the target folder, rename the selected owned item and open it. Re-observe after each operation. Independent filesystem checks confirm expected names, identities/content and absence of unintended moves/deletes. Exercise duplicate display names in distinct owned parents and a controlled rename-conflict dialog. Cleanup only owned windows/items; never quit Finder or clear a user's desktop.

**Pass:** actual Finder-driven create/rename/open, exact filesystem/UI agreement, conflict handled once and unrelated sentinels unchanged. **Blocker workaround:** scoped frontmost keys/menu commands are acceptable only through their qualified driver routes; shell `mkdir`/`mv` cannot satisfy the action under test.

## K06 — Calculator qualification

**Depends on:** K03/E02/E01; user reopens deferred T34 scope. **Files:** `evals/macos-driver/phase4/apps/calculator.py` and app manifest.

**Procedure:** record Calculator version, mode and locale. Discover controls from live AX and perform `(12+8)*3` through the intended observed control sequence, using parentheses where supported or an explicitly recorded equivalent staged computation. Verify intermediate 20 and final displayed 60 with fresh evidence; record operations and command count. Resolve repeated labels within exact control scopes. Test disabled/wrong-mode/ambiguous control refusal on supported owned setup. Preserve any user state according to the reserved test scope; do not clear an ordinary user's pending calculation without that scope.

**Pass:** final and intermediate display evidence agree with the independent arithmetic oracle and action trace. Merely computing 60 in the harness is insufficient. **Blocker workaround:** add an explicit mode-selection recipe if needed; do not guess key labels or silently change mode.

## K07 — Existing profile, browser handoff and evidence regression

**Depends on:** K03/J02; relevant owned browser prerequisites. **Procedure:** run the owned native form, headed native picker handoff and offline journal/export/replay checks against the new runtime. Reuse meaningful existing tests (`browser/tests/native-integration.py`, `browser/tests/native-handoff.py`, affected Phase 10 native/replacement runners) after J02 migration; select their owned suites deliberately. Verify source/build identity and Chrome/native route versions in new reports. Confirm no lease deadlock between browser preparation and native action, and no executor access during offline replay.

**Pass:** zero regression in existing scoped behavior, one submit/acceptance, correct browser tab/window return, and preserved historical replay. **Boundary:** this does not rerun Phase 9 or inherit its model qualification for a changed tool contract; record evaluation impact for later separately.

## K08 — Required environment/permission/geometry/input-source qualification

**Permission/session adapter:** the resumable reserved-lab collector and source-bound import gate implement [T07 checkpoints](k08-session-contract.md). No transition is automatically caused; live qualification remains deferred.

**Real-app replacement adapter:** `tools/macos_phase4_replacement.py` uses an owned TextEdit close/reopen lifecycle; see the [replacement contract](k08-replacement-contract.md). The reserved live scope remains deferred.

**Geometry adapter:** `tools/macos_phase4_geometry.py` and `FixtureCalibrationView.swift`; see the [available-display geometry contract](k08-geometry-contract.md). Implemented with offline proof; live calibration and the other K08 rows remain unqualified.

**Depends on:** K02/K03 and explicit reopening of applicable deferred lab cases. **Procedure:** declare one OS/build and required display/layout/input-source matrix. Run T09 calibration for promised image/window coordinate mappings, applicable T07 session/permission invalidation, and text composition cases promised by H03. Use a reserved account/VM/hardware; do not reset the daily account's TCC, reconfigure its keyboard layout or force lock/logout for convenience. Distinguish simulated tests from real transitions.

**Pass:** only the declared environments' applicable required rows pass with valid oracles and cleanup. Real missing permission must refuse before work; session/process/geometry changes invalidate authority. Absent required hardware or reserved scope means blocked/deferred, not pass. Optional additional environments stay unqualified without blocking the one-build claim. **Handoff:** list exact support exclusions for L01.

The reserved IME adapter implements six manual lifecycle/unsupported-route refusal variants under [the K08 IME contract](k08-ime-contract.md). It records actual AppKit callbacks and selected input-source identity, imports only source/build/scope-bound evidence, and never promotes refusal evidence to automatic composition support. Live collection remains deferred.

The T36 [Activity Monitor adapter](k08-activity-contract.md) compares the actual owned PID row against timed process counters across idle, one/two CPU workers and touched-memory phases. It preserves Memory/RSS differences and unavailable I/O/energy fields, binds source/build/scope evidence, and never invokes Activity Monitor actions. Live measurement remains reserved and unqualified.

The O03 [observer/latency adapter](k08-overhead-contract.md) implements repeated counterbalanced off/AX/capture/combined CLI-route measurements with predeclared limits, host-noise controls, independent workload/action events and explicit role accounting. Native action latency is a post-window probe; persistent-native-observer resource attribution and under-recording action latency remain outside this route. Live results are still required.

### OS/device coverage adapter

The [OS/device contract](k08-device-contract.md) defines a predeclared release matrix, runner host/build bindings, portable executable and oracle evidence, and strict per-configuration aggregation. Use `qualify_macos_devices.py` to package completed reports and `--device-campaign` to import. All 35 underlying cases plus offline safety proof are required on every declared OS build/architecture/device model. Missing configurations or exclusions never count as passes. No live execution is authorized by this implementation.
