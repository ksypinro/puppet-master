# Runtime status and safe command use

The CLI currently lives at `runtime/macos-driver/.build/release/macos-driver`. Build from the repository root:

```sh
swift build --package-path runtime/macos-driver -c release
```

All commands return one JSON envelope with `schema`, `schema_version`, and `result`. Errors use `macos.driver.error` and include a stable error code. Do not parse presentation text.

The public protocol is defined by [the JSON Schema bundle](../../../runtime/macos-driver/Schemas/macos-driver.schema.json). Action requests reject unknown fields and unsupported action kinds, and the CLI reads at most 1 MiB plus one byte before rejecting oversized input.

## Available commands

```sh
macos-driver request --file /absolute/request.json
macos-driver request --stdin < request.json
macos-driver doctor
macos-driver apps --json
macos-driver observe --bundle-id com.example.App --pid 123 --window-title "Exact title"
macos-driver observe --bundle-id com.example.App --pid 123 --window-title "Exact title" --include-values
macos-driver screenshot --bundle-id com.example.App --pid 123 --window-title "Exact title" --output /tmp/window.png
macos-driver action --file /absolute/request.json
macos-driver process --bundle-id com.example.App --pid 123 --process-start-time-ns 1790467200000000000
macos-driver journal --limit 100
macos-driver summary --episode-id EPISODE_ID --limit 500
macos-driver artifacts --limit 100
macos-driver replay --limit 100
```

`doctor` calls `AXIsProcessTrusted()` without prompting and does not capture the screen. `observe` returns at most 1,500 nodes and depth 24 from one uniquely selected window. Values are omitted by default. `--include-values` returns ordinary text field/area and static-text values and still omits secure fields. Labels, bounds, and opted-in values can expose sensitive context, so use only the task's required app. Element refs are bound to a saved snapshot, process start time, bundle ID, PID, and exact window. Refs expire after 30 seconds. The local ref store retains keyed fingerprints for two minutes and never stores text field values.

Screenshots use ScreenCaptureKit on a currently visible app window. Existing output files are never intentionally overwritten. The receipt includes PNG dimensions and SHA-256. The runtime does not transfer images to the model; the calling host must attach the returned path and record its delivery.

`process` returns process CPU user/system time as cumulative nanoseconds converted from the Mach clock, plus RSS, virtual bytes, and pageins from `proc_pidinfo(PROC_PIDTASKINFO)`. The caller must use two identity-matched samples and their actual monotonic interval to calculate a rate. RSS is not footprint; these fields do not claim Activity Monitor's exact displayed sampling, disk/network, energy, or causality. The Activity Monitor app itself can be observed and captured with the ordinary app commands.

An action request example:

```json
{
  "schema": "macos.driver.action_request",
  "schema_version": 1,
  "request_id": "request-001",
  "idempotency_key": "episode-001-action-001",
  "target": {
    "pid": 123,
    "process_start_time_ns": "1790467200000000000",
    "bundle_id": "com.example.App",
    "window_title": "Example",
    "snapshot_id": "snapshot-id-from-observation",
    "ref": "snapshot-id-from-observation:0/2/1",
    "expected_role": "AXButton",
    "expected_title": "Apply",
    "expected_identifier": "fixture.apply"
  },
  "action": {"kind": "press"},
  "timeout_ms": 5000,
  "allow_foreground": true
}
```

For text replacement, use `{"kind":"replace_text","text":"new text","expected_value":"observed old value"}` on a readable, non-secure text field. Since AX values are omitted from observations, a host must obtain the old value from an authorized source before using this operation. If it cannot do so, it must not guess. Text content is HMAC-fingerprinted in the journal and is not stored as an event payload.

`press` uses the target's `AXPress` semantic action. `replace_text` replaces the full AX value; it does not synthesize keystrokes or use the clipboard. On macOS 26 and newer, `scroll_to_visible` invokes the target's `AXScrollToVisible` action only when the app advertises that exact action. It does not support wheel, trackpad, arbitrary direction/distance scrolling, or relative pointer input. Every action requires a fresh unique target, enabled state, an unchanged process/window identity, the target app frontmost, explicit foreground authorization, and a committed journal marker before dispatch. AX calls receive the remaining request deadline as their messaging timeout; an in-flight OS accessibility call cannot be actively cancelled, so timeout after dispatch is reported as uncertain. No key/button is held by these semantic operations, so there is no synthetic-input cleanup phase.

Ctrl-C/SIGINT stops the helper process. If interruption occurs after the dispatch marker and before a terminal journal receipt, the action remains unresolved, the exclusive lease is released as the process exits, and later mutations are blocked. The helper never retries an interrupted action automatically.

The scroll route uses AppKit's documented [`scrollToVisibleAction`](https://developer.apple.com/documentation/appkit/nsaccessibility-swift.struct/action/scrolltovisibleaction), which Apple marks available starting with macOS 26, and only when the target advertises it; the runtime reports the capability unsupported on older macOS releases and does not invent scroll gestures. Apple describes the [Accessibility action model](https://developer.apple.com/documentation/applicationservices/carbon_accessibility/actions) as actions an accessibility object exposes.

The fingerprint key and SQLite/WAL files live in `~/Library/Application Support/PuppetMaster/macos-driver/` with user-only permissions. `MACOS_DRIVER_STATE_DIR` may point at an absolute path for an isolated fixture run. The journal uses SQLite WAL and `synchronous=FULL`, HMAC-fingerprints request content and UI labels, reserves the idempotency key with the intent transaction, and commits a `dispatch_possible` event immediately before each AX input. If that marker cannot be committed, input is not sent. Unresolved outcomes block new mutations and remain retained. The event export is bounded to 500 records and carries event/run/session/episode/action/attempt IDs plus UTC and monotonic clocks. `summary` returns counts only and omits event details. Screenshot receipts with SHA-256 and request correlation are retained in the bounded `artifacts` manifest; manifest rows expire after 30 days. The runtime does not delete screenshot files, which remain caller-owned. Raw text is never stored. Completed action records expire after 30 days; unresolved outcomes are retained. Never delete the journal to clear that block. Preserve the journal and report the blocker. Native v2 causal reconciliation and the narrowly scoped operator disposition described below are separate recovery paths.

## Host policy boundary

The active Codex computer-use host explicitly denied access to `com.openai.codex`. This runtime applies that denial before AX observation, ScreenCaptureKit queries, or semantic actions. Do not use this CLI, AppleScript, another AX library, CDP, a shell script, or another backend to inspect or operate Codex. A future change to this boundary must come from the host's policy owner, not from an app-facing command-line flag.

Other app operations remain target- and task-scoped. The runtime reports host policy as `unknown` where it has no host verdict; unknown does not mean permission granted. Only capabilities explicitly reported supported are callable. The current release does not expose an override flag.

## Result interpretation

`dispatched` means the backend accepted an action request; it does not prove the intended state transition. `verified` currently applies only to text replacement whose value can be read back. AXPress remains `dispatched_unverified`; take a fresh observation to verify. `outcome_unknown` may mean the target acted before the call returned an error. Reconcile with fresh evidence; never repeat a non-idempotent action automatically.

`replay` reads journal records in chronological order. It does not execute commands or launch processes. It is not branching model replay and does not reproduce video or browser state.

## Core browsing

The driver starts a separate Chrome held to a list of sites, reads pages, and uses the mouse and keyboard in it; [core browsing](core-browsing.md) describes the operations, approvals and limits. It is qualified on local test pages with and without a visible window, not on particular websites. No model has been evaluated with it yet.

## Phase 7 browser and native profiles

Phase 7 is complete for the initial scoped Chromium route and owned native/rich-composer profiles. Implemented and fixture-qualified surfaces include dialogs, same-origin and cross-origin/OOPIF frame clicks, popup authorization, waits/cancellation, upload/download flows, native window handoff, and the AX native-form recipe. Headed/headless browser tests, seven crash boundaries, native form acceptance and native picker cancellation/handback pass. This qualification does not extend to unrelated applications or daily-profile consent/extension routes. See [public operations and constraints](../../../runtime/macos-driver/browser/README.md). `profile.reconcile` and `profile.native.reconcile` support observation-only profile recovery; arbitrary native actions still have no automatic reconciliation command.

## Native v2 rollout status

Native v2 uses strict `macos.driver.native_request` schema version 2. `request --stdin` and `request --file <absolute-path>` expose observation/expansion, actions, typed waits, action status/cancel/reconcile and session status/close. Legacy path-based v1 refs cannot authorize a new mutation; historical receipts still replay without a live executor. One fresh full observation expires the preceding action refs. Window/container continuity witnesses survive bounded snapshot renewal but grant no action authority: use the newly issued ref for every step.

Semantic routes support press, checkbox ensure, numeric set, focus, UTF-16 selection, item selection, nonsecure value replacement, selected-text insert/append and advertised AX reveal. Insert/append require exact text and selection; append requires an existing end caret. Invalid surrogate boundaries refuse. Event/IME Unicode insertion remains unsupported. Guarded foreground routes support move, left single/double and right clicks, physical keys/hotkeys, integral pixel-wheel steps and bounded same-window ordinary drag. Lines/pages, trackpad momentum, arbitrary gestures and background event injection remain unavailable. Input emission never proves application acceptance.

Explicit clipboard paste requires `clipboard_preservation=supported_best_effort`, an exact text/range baseline, foreground authorization and a current US/ABC layout. Supported original representations remain in memory; journal metadata contains no clipboard/text payload. Newer observed clipboard ownership is preserved. The pasteboard API supplies no atomic ownership reservation, and unknown restoration fences future mutation.

`menu` is one enabled exact-ref `AXMenuItem`/`AXMenuBarItem` invocation in the selected window, followed by caller observation of the chain. `modal` requires an exact sheet/affirmatively modal dialog advertising the selected AXConfirm/AXCancel action; unsupported dialogs refuse. Bounded internal menu/search/window helpers and coordinator adapters retain one lease and never replay an uncertain prefix. They do not provide a general title-based app recipe or an automatic public launch/close workflow. An AX invocation returning with `verification=unverified` does not prove that a delayed application callback completed.

`action.status` reads durable stage/permit/report. Cancellation acknowledgment means stopping future units was requested, not rollback or successful cleanup. Reconciliation accepts only IDs of trusted stored causal/no-dispatch evidence. Native-form public receipts have a concrete provider; arbitrary target state alone cannot resolve an uncertain action. Service-owned `profile.native.*` holds one lease from preparation through one submit; restart expires prepare authority, and changed draft/destination/window or repeated keys refuse. The migrated browser handoff binds a versioned worker-local exact window witness plus producer/process/worker identity, preserving the original authorized browser target. Its former Phase 7 evidence is historical and does not qualify the changed route.

Input replies retain the exact confirmed prefix when a later watchdog shutdown reply is lost or malformed; cleanup and outcome remain unknown. If an emitter call may have posted an event without returning a valid acknowledgement, `emitted_units` counts only the confirmed prefix and the next unit remains uncertain. Zero confirmed units in that case yields `dispatch=unknown`, even if owned releases completed. A valid shutdown cannot prove application acceptance. Malformed process replies cannot grant successful cleanup. These paths retain the durable recovery fence and prohibit replay.

The wrapper checks executable SHA-256, build version and native wire versions using nonprompting `binary-info`. A configured `MACOS_DRIVER_BINARY_SHA256` must match; repository defaults refuse binaries older than their source/schema. The supervisor independently checks service executable/start/protocol identity. Doctor lists operation/mechanism axes separately and keeps every changed native route **implemented_unqualified**. Exact source/binary/OS/app/operation/mechanism and admitted evidence are required before qualification can be exposed. Protected Codex services remain denied.

See the [Phase 4 I–K record](../../../docs/macos-driver/phase-4-plan/ijk-completion-status.md) and [current ledger](../../../docs/macos-driver/phase-4-qualification.json). The user reopened owned fixture/browser, TextEdit/Finder/Calculator scratch tests and available non-disruptive display checks. Other reserved cases remain deferred. Current-source live qualification is incomplete; offline acceptance cannot qualify real apps, event routing, clipboard races, hardware transitions or IME behavior.


### Closed-target operator recovery

`recovery-inspect --action-id ID` inspects an existing retained journal selected with `MACOS_DRIVER_STATE_DIR`. It reports the original receipt, a receipt-and-identity SHA-256, a fresh process-exit probe and any recorded operator disposition. It never dispatches an action.

`recovery-abandon --action-id ID --receipt-sha256 SHA256 --acknowledge-unknown-outcome` is a local operator command, outside the agent action protocol. **Obtain explicit human authorization for the named action after presenting its inspection.** General task permission or a desire to pass qualification is not acknowledgement of an unknown outcome. The command requires an expired terminal `dispatched/unknown` receipt of one of two kinds: a single semantic call with `verification=unknown` and `cleanup=not_required`, or a nonzero known input prefix with `verification=unverified` and `cleanup=complete`. Both require affirmative target-process exit, the canonical desktop lease with no held input, no pending profile recovery, only terminal clipboard ownership (`restored`, `ownership_changed`, or `abandoned_before_write`), and an exact matching recovery-index entry. Unknown dispatch, incomplete cleanup, live/reused PIDs and mismatched receipts refuse.

The command durably records `operator_abandoned_unknown` before releasing only that action's admission fence. It preserves the original receipt, idempotency key and unknown acceptance; it never replays or claims success. A crash between audit commit and fence release stays fenced and supports an exact idempotent retry. This administrative disposition is not trusted causal evidence and cannot pass a qualification case. Retain its inspection and disposition output alongside the original failure. Other unresolved actions remain fenced.

### Lost-journal operator recovery

Use this only when the indexed journal directory no longer exists. It is a weaker route than closed-target recovery, because the original receipt cannot be re-read.

`recovery-inspect-lost --action-id ID --evidence /absolute/inspection.json` takes a `recovery-inspect` result that was saved while the journal existed. It returns the index entry, the evidence digest, a fresh process-exit probe, the facts that can no longer be verified, and a `confirmation_sha256` that binds that entry to those exact evidence bytes. It changes nothing.

`recovery-abandon-lost --action-id ID --evidence /absolute/inspection.json --confirmation-sha256 SHA256 --acknowledge-unknown-outcome --acknowledge-lost-journal` is a local operator command, outside the agent action protocol. **Obtain explicit human authorization for the named action after presenting its lost-journal inspection.** Approval given before the journal was lost does not cover the facts that are now unverifiable.

The command requires all of the following:

- Every component below the nearest existing ancestor reports "no such file", and that ancestor is a real directory owned by the current user. An existing, unreadable, dangling-link or detached-volume path refuses with `JOURNAL_NOT_LOST`.
- The evidence names the exact action, and its report meets the same outcome and cleanup rules as closed-target recovery.
- The target process has affirmatively exited, and the caller holds the canonical desktop lease with no held input.

Four facts are unverifiable: the receipt digest (its request and target inputs were only in the journal), clipboard ownership, pending profile submissions, and idempotency history. Because idempotency keys are lost, never resubmit the original request on the assumption that a key will block it.

The command writes `operator_abandoned_unknown_journal_lost` to `lost-journal-dispositions/` beside the canonical recovery index, then releases only that entry. An interruption between the two stays fenced, and an exact retry finishes the release. The record keeps acceptance `unknown`, `receipt_authenticated` false and `replay_permitted` false. It never recreates the journal, replays the action or qualifies a test.

### Scroll/reveal offline update — 24 October 2026

Scroll workflow continuation now requires completed dispatch and complete cleanup;
partial or uncertain wheel reports terminate the search without retry. Terminal
search reuse performs no observation or dispatch. The owned nested/virtual scroll
fixture and nine-variant adapter are implemented, including actual advertised
semantic reveal on macOS 26+. Live qualification is pending: the retained unknown
action fence and user's offline-only decision still apply. Do not treat the new
adapter or passing offline tests as a qualified real-app scroll capability.

### Menu/modal offline update — 24 October 2026

All eight owned menu/modal adapter variants are implemented using AppKit menus and
sheets, including the explicit context-menu route. Observed nodes now optionally
include `parent_token` to expose retained ancestry; this is observation evidence,
not a caller-issued mutation authority. Menu resolution must retain exact window
continuity and validate the menu/popup parent chain. The workflow rechecks deadline
and cancellation after its final chain read, and uncertain presses do not count as
completed steps. A definitely undispatched modal action is reported as refused.

Live qualification remains deferred. In particular, native popup/sheet AX exposure,
selected-window behavior, callback timing and replacement need execution in an
authorized fresh cohort. Unknown callback completion stays unverified and is never
retried; this does not release any unresolved runtime fence or prove K complete.

### Standard-drag offline update — 24 October 2026

The owned card-board adapter implements all seven drag variants, with complete
prefix-cancellation coverage and independent drop/release checks. Destination
geometry and enabled state are rechecked at every unit. A delivered sequence is
not proof of an accepted drop, and cancellation is not proof of rollback.

Live validation remains deferred. Under `K-expected-unknown-v1`, the live target-exit
variant exits after preparation but before any emission and must prove clean zero
dispatch. Mandatory current offline tests cover permanent post-down loss, owned
release, immutable unknown history/fence and no replay. The gate requires both
planes; offline safety qualification does not establish application acceptance,
release runtime fences or waive live cleanup. Unexpected live unknowns still stop
the campaign. No drag gesture or input sampler has been run on the user's desktop
during this offline implementation.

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

### IME qualification boundary

Six reserved manual-composition/refusal variants are implemented; live IME qualification remains outstanding. `unicode_text` insertion remains unsupported and must not fall back to selected-text or clipboard mechanisms. Selected source identity (including active IMEs) is used by input guards; the underlying layout alone cannot authorize paste. The adapter does not certify semantic insertion into marked text or automatic candidate navigation. See the K08 IME contract for explicit disposable-environment scope and three-stage collection.

### Activity Monitor qualification adapter

T36 now has source-bound reserved collectors for idle, one/two CPU worker and touched-memory comparisons, wrong-generation refusal and unavailable-field semantics. The actual Activity Monitor view/filter/refresh/PID row is required, along with raw native observations, timed process counters and independent workload records. UI Memory and RSS retain separate meanings; unavailable energy/I/O/compressed/swap fields are never invented. No Activity Monitor mutation or process sampling is permitted by the collector. Live measurement, observer overhead and OS/device coverage remain unqualified.

### Observer overhead / latency measurements

The O03 adapter supports a declared CLI AX polling + scoped recording benchmark with 24–40 matched idle/active trials, predeclared release limits, noise controls, component accounting and retained distributions. Actual recording finalization timestamps are available in new recording receipts; old/missing values must not be replaced with zero. The native action latency probe is after the resource window. Persistent native notification-worker resource cost, action latency during capture, hardware/OS encoder costs and physical disk I/O remain outside that route's attribution. Live qualification and the OS/device matrix remain outstanding.
