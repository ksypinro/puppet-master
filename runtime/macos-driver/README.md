# macos-driver runtime

Native Swift command-line runtime for the `skills/macos-driver` skill. Requires macOS 15+ APIs and Swift 6. It uses only Apple frameworks and the system SQLite library.

Build from the repository root:

```sh
swift build --package-path runtime/macos-driver -c release
```

The executable is produced at `runtime/macos-driver/.build/release/macos-driver`. It is ignored by Git and must be built separately from installing the Markdown skill. The CLI currently implements doctor, running-app listing, one-window Accessibility snapshots, scoped ScreenCaptureKit PNG capture and bounded no-audio MP4 recording, AXPress, non-secure full-value replacement, and (on macOS 26+) AXScrollToVisible when advertised, source-labelled process CPU/RSS metrics, basic host CPU/VM sampling with explicit unavailable disk/network/energy values, a durable SQLite journal, read-only journal playback, and local evidence bundle export/import with deterministic action-state reduction. Capture receipts contain target/window/display/time provenance and checksums; the local artifact receipt does not prove host/model delivery. `macos-driver-fixture` is a SwiftUI test app with duplicate controls/windows, modal, delayed action, secure field, nested scroll content, geometry changes, and independent fixture receipts.

The Codex host policy denies `com.openai.codex`; the browser adapter also denies ChatGPT/Codex web hosts. Browser control uses a private persistent Node worker with pinned `playwright-core` 1.63.0; install its locked dependency with `npm ci --prefix runtime/macos-driver/browser`. The CLI does not launch a browser or discover endpoints. `browser.session.open` requires an explicitly supplied loopback CDP endpoint and one or more explicitly authorized target IDs. `browser.session.close` disconnects from borrowed browsers without closing them. Run the owned-profile qualification with `python3 runtime/macos-driver/browser/tests/integration.py`; it creates a disposable Chrome profile and closes only that owned profile.

Public browser requests use `request --stdin`. See [browser operations, ownership and recovery](browser/README.md) for the implemented dialogs, frames, popups, files, native handoff and separate AX profile APIs. Phase 7 is complete for the initial scoped Chromium route and owned native/rich-composer profiles. Implemented and fixture-qualified surfaces include dialogs, same-origin and cross-origin/OOPIF frame clicks, popup authorization, waits/cancellation, upload/download flows, native window handoff, and the AX native-form recipe. Headed/headless browser tests, seven crash boundaries, native form acceptance and native picker cancellation/handback pass. This qualification does not extend to unrelated applications or daily-profile consent/extension routes.

The public request and result shapes are defined in `Schemas/macos-driver.schema.json`; `request --file` and `request --stdin` use the canonical request envelope, and the convenience commands translate to that same dispatcher. Examples are in `Examples/`. The decoder enforces a 1 MiB input limit, schema version, known fields, field bounds, target provenance shape, and currently supported operations before an action can reach the UI adapter.

## Request shape

See `skills/macos-driver/references/runtime-status.md` for the public JSON action example. The runtime validates snapshot provenance and process generation, then commits a keyed HMAC request fingerprint and action intent before input. Raw text is not placed in the journal. If dispatch might have happened but a durable terminal receipt cannot be stored, the unresolved journal state prevents later mutations.

Native v2 currently routes a limited semantic AX allowlist through the service-owned worker, mutation lease, durable permit/report journal and receipt store. The route builds, but remains unqualified until scoped fixture and app evidence is recorded. Foreground move/click, physical key/hotkey, pixel-scroll and same-window drag routes now connect fresh AX-worker checks to the independent watchdog. Input units require worker authorization, a one-use durable permit and owned cleanup. After the fixed paste trigger, its two owned key releases retain sequence/deadline/cancellation checks without requiring fresh AX layout/focus reads; these routes remain unqualified. Clipboard paste is wired only with explicit supported_best_effort preservation, expected text/selection, foreground authorization and a verified US/ABC input source. Original supported representations remain in private memory; unresolved restoration fences new work. `native.action.status` reports the durable stage, permit and report; `native.action.cancel` requests cancellation but does not imply rollback. `native.action.reconcile` accepts only IDs of trusted stored action evidence. Authenticated no-dispatch evidence and native-form public receipt evidence have concrete providers; other actions remain pending or unavailable without sufficient causal proof. `profile.native.*` now runs its prepare/submit/reconcile workflow inside the persistent native service and holds one service-owned lease from preparation through submission. Profile records created by the former CLI-owned v1 path cannot be submitted through the v2 service; their read-only reconciliation remains available by matching process-start identity and independent public receipt evidence. A service restart expires an in-progress prepare lease; submit is refused, while reconciliation remains read-only.

## Request Accessibility permission

Run `macos-driver request-accessibility` to explicitly request the macOS Accessibility prompt for the runtime. Approve the listed application in System Settings → Privacy & Security → Accessibility, then run `macos-driver doctor` to check readiness. The permission request does not grant access by itself. Doctor remains nonprompting.

Phase 4 repair details and remaining qualification limits: [repair implementation status](../../docs/macos-driver/phase-4-plan/repair-implementation-status.md). The live runner has eight positive owned-fixture adapters; missing adapters and mandatory subvariants remain blocked/deferred.


C–E semantic core implementation gates pass offline; see the [completion record](../../docs/macos-driver/phase-4-plan/cde-completion-status.md). V2 supports guarded press, typed boolean/numeric operations, exact replacement, focus, UTF-16 range selection, restricted item selection and advertised reveal. New legacy `ui.action`/`action` mutations return `MIGRATION_REQUIRED`; historical results still replay. Nested viewport verification is geometric and does not prove overlay occlusion. Live qualification remains pending.


F–H implementation/offline gates: [completion record](../../docs/macos-driver/phase-4-plan/fgh-completion-status.md). The historical F–H run had eight positive fixture adapters including selected-text insertion/append. Unicode-event/IME insertion stays explicitly unavailable; real app/event/clipboard qualification is pending.

### I–K implementation and offline checks

See the [I–K completion record](../../docs/macos-driver/phase-4-plan/ijk-completion-status.md). Exact menu/modal single steps are routed through the same coordinator as other semantic actions. Scroll/search and menu adapters share one workflow lease and distinct durable child keys, observe between steps, and stop on unknown dispatch. These internal helpers require an application-specific observation adapter; they are not a general public app-launch or menu-title recipe. Window/container continuity witnesses bind retained AX objects across fresh snapshots; they never extend expired action-ref authority. Drag rechecks the destination or retained dragged source before drop and records owned release on interrupted prefixes.

The wrapper verifies `binary-info` (SHA-256, build and wire versions) before forwarding; `MACOS_DRIVER_BINARY_SHA256` optionally pins the executable. Current v2 profile/handoff behavior is implemented but unqualified; earlier Phase 7 live reports are historical evidence for the preceding contract. Owned fixture/browser, TextEdit/Finder/Calculator scratch workflows and available non-disruptive display checks are reopened; excluded disruptive and reserved cases remain deferred. Required subvariants and unresolved cleanup prevent an aggregate live pass; a cleanup failure stops later mutation cases.

### K runner continuation

The current runner implements 15 frozen-row adapters (12 positive and 3 refusal/replay). The request transport now supplies `request --stdin`; app-local focus/selection and pointer model/input ledgers provide independent evidence, and clipboard verification records representation hashes without payloads. A command-only fixture channel does not enable blocking fault barriers. Required subvariants remain mandatory; implemented adapters are not live passes.

Live qualification now requires explicit `--driver-binary` and `--fixture-binary` absolute paths matching `swift build --show-bin-path` for the recorded source build. A separate test build may use `--build-scratch-path` and `--fault-injection` only for the scoped faults suite. No scope file was created during the pending authorization request. See [K continuation status](../../docs/macos-driver/phase-4-plan/k-continuation-status.md) for remaining adapters and execution prerequisites.


### Operator recovery for a closed target

Use `recovery-inspect --action-id ID` against the original `MACOS_DRIVER_STATE_DIR` before considering recovery. The local `recovery-abandon --action-id ID --receipt-sha256 SHA256 --acknowledge-unknown-outcome` command requires human acknowledgement of that exact inspection. It applies to an expired terminal unknown outcome from either a single semantic call without input cleanup, or a nonzero input prefix with complete cleanup. Both require an affirmatively exited target, no pending profile/clipboard state, and exclusive desktop lease ownership with no held input. A new action always requires a separate acknowledgement. It writes a durable `operator_abandoned_unknown` disposition, then releases only the matching fence. It does not replay, change the historical receipt, establish acceptance, or qualify a failed test. See the [operator recovery contract](../../skills/macos-driver/references/runtime-status.md#closed-target-operator-recovery).

If the indexed journal directory no longer exists, for example because macOS purged a temporary folder, `recovery-inspect` cannot run. Use `recovery-inspect-lost --action-id ID --evidence /absolute/inspection.json` with a `recovery-inspect` result saved before the loss, then the matching `recovery-abandon-lost` command. See [lost-journal recovery](../../skills/macos-driver/references/runtime-status.md#lost-journal-operator-recovery). Without such a saved result the fence stays in place.

Phase 4 live runs keep each case's journal in `~/Library/Application Support/PuppetMaster/p4-journals/<id>`, outside macOS temporary storage. Confirmed cleanup deletes it. An unresolved journal stays there until an operator settles its action, and the case's `owned-resources.json` and `cleanup.json` name the folder. Do not delete a retained journal while the recovery index still lists its action as unresolved.

Watchdog execution and shutdown replies are checked before their emission or cleanup facts are used. A lost shutdown retains the confirmed emitted prefix with unknown cleanup. A possibly posted event without a valid emitter acknowledgement remains uncertain even when the confirmed prefix is empty. Offline interruption tests use fake emitters and private ledgers across every modifier, double-click and drag prefix; they do not establish real control-loss latency or live qualification.

### Scroll/reveal qualification adapter

The owned `A01-OP-scroll_reveal` fixture now has nested horizontal/vertical native
viewports, 200 virtual rows, recycled row views and an advertised macOS 26+
`AXScrollToVisible` anchor. Its nine-variant adapter uses fresh public viewport
observations for search decisions and independent app-local viewport/event records
for effect checks. Partial wheel delivery and container replacement require an
explicit fault-injection build in a scoped composite or regression campaign.
The composite scroll coordinator stops on partial, uncertain or unclean action
reports; terminal searches cannot dispatch again. This is implementation coverage,
not live qualification. Live execution remains deferred while the retained unknown
action fence is unresolved.

### Owned menu/modal qualification adapter

`A01-OP-menu_modal` now has eight variants backed by native AppKit popup menus,
submenus and owned sheets: nested menu (including explicit right-click context
opening), scoped duplicate labels, disabled item, owned dismissal, delayed callback,
cancel before invocation, stale window and unknown callback completion. Public
observations include optional bounded `parent_token` ancestry from the retained
registry. The adapter requires the actual popup/menu/window chain and fresh issued
references, then checks exact callback identities/counts against the independent
fixture oracle. It never resolves a command by title alone.

Unknown callback completion is exercised by an app-local callback that returns but
withholds its commit. The action remains unverified; bounded public observations
never trigger another press. This is distinct from losing an AX/worker response,
which would retain the runtime's unresolved-action fence. The unknown-callback
variant runs last. Cancellation uses an explicitly instrumented composite build;
production builds contain no enabled fault path. AppKit AX exposure and real timing
remain pending live validation. No system menu-bar or unrelated-dialog compatibility
is inferred from this owned fixture.

### Owned standard-drag qualification adapter

`A01-OP-standard_drag` has seven variants: accepted drop, model-rejected destination,
occluded source, moved source, changed geometry, cancellation at all seven prefixes
(0 through 6 units), and target exit. An owned AppKit card board handles real left
mouse down/drag/up events; only its release handler can transfer card A to column B.
Public board state is checked against independent input, commit and model records.
This tests an ordinary application drag gesture, not pasteboard/NSDraggingSession,
trackpad, multi-touch or cross-application dragging.

The default path is move/down/three drag moves/up. Geometry interference is checked
after preparation (zero dispatch) and after down followed by explicit cancellation;
automatic per-unit geometry and enablement guard failures are covered offline.
Cancellation does not imply rollback: the oracle checks whether an actual partial
drop occurred and forbids duplicate effects. Reusing a durable key is only a receipt
lookup, and must emit no input. Destination enabled state is required at preparation
and every guarded unit; the planner also requires the action's exact source and a
shared window for both endpoints.

The source-built `macos-driver-input-probe` is a read-only fixture helper, invoked
only by live drag campaigns to sample combined/HID left-button state. It emits no
input and requests no permission. Its executable hash and samples are retained.
Target exit now uses `K-expected-unknown-v1`: a real exit after preparation but
before emission must produce clean authoritative zero dispatch. The gate also
requires the current full offline proof set for post-down target loss, owned
release, preserved unknown history/fence and no replay. The gate reports offline
safety qualification separately; it grants no application-acceptance or recovery
authority. Unexpected live unknowns still stop the campaign and retain their fence.
Live execution remains deferred under the current operator decision.

### Paired crash recovery and held-input qualification

The two K03 adapters now cover four recoverable client/worker/supervisor crash
cuts and 126 cancelled prefixes across all modifier subsets, double-clicks and
stationary drag. Exact prefix, owned release, independent input-up and timing
evidence are required. Permanent watchdog/control-loss uncertainty is paired
with fake-emitter/socketpair/durable-restart proofs under `K-expected-unknown-v1`.
The gate requires both planes and unchanged historical receipts. These adapters
are implemented but live-unqualified; no existing recovery fence is cleared by
tests or by this contract.

### TextEdit K04 implementation

A narrowly scoped system TextEdit document-editor capability and owned create /
plain-text / Unicode / save / reopen adapter are implemented. The adapter checks
stale-draft refusal, duplicate-title refusal, exact saved bytes, document URL and
dirty state, with a separate read-only AX probe. The capability never applies to
other app paths, secure or protected fields, explicit disabled/read-only states,
or indeterminate AX failures. Dialogs outside the supported capability block.
K04 remains live-unqualified; the retained fence and existing execution scope
requirements remain in force.


### Finder K05 — implemented, live-unqualified

The shared-window adapter implements create/rename/open, duplicate names in separate scratch parents, and controlled rename-conflict cancellation. Only driver actions perform target operations. A bounded read-only Finder probe and filesystem identity/content snapshots provide independent evidence. Cleanup closes only the owned window, preserves uncertain state, and never terminates Finder. Unsupported AX/dialog/window mapping blocks qualification. Offline proof does not establish real Finder interoperability; the retained fence and offline-only execution scope remain in force.


### K08 available-display geometry — implemented, live-unqualified

The owned calibration grid covers both supported desktop/AX coordinate spaces across each available current display configuration, with independent AppKit/CG event and geometry evidence. Required refusals cover clipping, stale geometry, off-display/gap points and unproven window/image/Cocoa coordinates. No display settings are changed. Window-local/image-pixel input remains unsupported without trusted public transform provenance. Offline evidence does not qualify hardware; remaining K08 permission/session/IME/performance/device cases and the retained fence are unchanged.


### Real-app replacement races — implemented, live-unqualified

The reserved T26 adapter uses an owned TextEdit instance to replace same-title document windows and reuse the real editor AXIdentifier. Old close-button/editor actions must refuse before TTL expiry, with unchanged independent content; a fresh close-button press must work. It preserves seed identities and preexisting app windows and never bypasses recovery fences. Deterministic OS pointer/PID reuse is not claimed. Offline validation does not qualify real-app timing or reopen the reserved execution scope.


### Permission/session transitions — implemented, live-unqualified

The worker invalidates retained AX and prepared input authority on permission/session gaps and requires fresh observation after readiness returns. Unknown lock state refuses work; OS compatibility remains to be qualified. T07 has a resumable five-variant reserved-lab collector and independent read-only session watcher, with source/build/scope-bound import and zero stale-effect checks. It does not reset permissions, lock/logout/sleep, hold input across transitions, or bypass recovery fences. Live execution remains separately authorized and unqualified.

### Reserved IME qualification

The K08 IME collector records genuine fixture composition callbacks and verifies the unsupported `unicode_text` route refuses without mutation. It does not enable IME automation. Input-source guards now query the selected source rather than its underlying layout, so an active IME cannot masquerade as US/ABC for paste. See `docs/macos-driver/phase-4-plan/k08-ime-contract.md`; live source changes require reserved scope.

### Reserved Activity Monitor comparison

The T36 collector and read-only `macos-driver-activity-monitor-probe` capture the actual selected view/filter/refresh/PID row while an owned fixture performs bounded idle/CPU/memory workloads. Timed process counters are compared with explicit plausibility rules; Activity Monitor Memory is never relabeled RSS. No Quit, Force Quit, settings changes or process sampling is automated. See the K08 Activity Monitor contract; live compatibility remains unqualified.

### Reserved observer overhead benchmark

O03 has a matched CLI AX polling/scoped-recording collector with predeclared thresholds, isolated child accounting, target counter windows and independent workload/action events. Recording receipts expose actual readiness/finalization timestamps. Native action latency is measured after the resource window; persistent native-observer cost and OS encoder-service cost are not inferred. The complete scope and limits are in the K08 overhead contract. No live benchmark result is implied by an offline pass.

OS/device qualification uses a predeclared private plan and `qualify_macos_phase4.py --device-plan ... --device-configuration ...` on each target host. `tools/qualify_macos_devices.py` packages complete reports offline; `--device-campaign` imports the aggregate. See the [coverage contract](../../docs/macos-driver/phase-4-plan/k08-device-contract.md). Live compatibility remains unqualified.

Doctor now publishes `native_session.ready`, precise readiness `blockers`, and canonical `mutation_admission` diagnostics. These are point-in-time diagnostics, not dispatch authority. Live fixture qualification preflights these fields and retains the specific native error when readiness is lost later. Missing lock evidence remains unknown and refuses work.
