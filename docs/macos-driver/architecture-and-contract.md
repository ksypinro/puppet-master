# macOS driver architecture and contract

Status: implementation proposal, updated 2026-09-28. `macos-driver` names the proposed owned CLI; it is not an installed command or a completed implementation. JSON below defines intended behavior rather than reporting real observations.

## 1. Separate instructions, execution, and evidence

The skill teaches a model how to choose actions and interpret evidence. A runtime actually talks to macOS, keeps observers/recordings alive and validates requests. The LLM host makes images or video available to the model. These are independent components.

| Component | Owns | Must not assume |
|---|---|---|
| `SKILL.md` and focused references | Target selection, observe-act-verify workflow, interpretation and recovery | That describing a command implements it |
| CLI client | Argument parsing, request serialization, structured output, exit status | That its own TCC grants equal the execution host's grants |
| Signed GUI-session companion | AX observers, capture streams, target identity, UI scheduling, permission onboarding | That a logged-in account has an unlocked usable desktop |
| Backend adapters | Native Apple APIs, existing drivers and bounded command execution | That a successful call proves the user's goal |
| Journal and event store | Durable intent/receipts, deduplication, crash recovery and correlated event export | That JSONL export or an external logger can replace transactional state |
| Artifact/evidence manager | Capture lifecycle, hashes, provenance, reduction, bounded retention | That a file existing means it is finalized or readable |
| Telemetry collector | Timestamped process/system metrics and scoped diagnostics | That metric names from different tools have equal semantics |
| LLM host adapter | Files/JSON/media delivery and optional MCP mapping | That every model can inspect images/video |

A persistent companion is the preferred production design because AX observers need a run loop and video capture has a lifecycle longer than a single CLI call. An initial implementation can reuse a qualified existing host instead of implementing all native operations. Apple's AX observer model and service registration APIs support this decomposition. [AXObserver](https://developer.apple.com/documentation/applicationservices/axobserver), [SMAppService](https://developer.apple.com/documentation/servicemanagement/smappservice).

## 2. Deployment profiles

**Initial integration profile:** a thin owned CLI wraps a pinned Peekaboo or other qualified desktop backend; a bounded capture backend and telemetry adapters fill demonstrated gaps. Own schema normalization, verification and artifacts immediately. Never install all researched tools merely because they exist.

**Native production profile:** ship a signed Swift companion plus CLI. Use AX for semantics/actions, CoreGraphics for explicit input fallback and ScreenCaptureKit for capture. Keep telemetry backends replaceable; some SDK-exposed process APIs are explicitly unstable, as detailed in [system observability](system-observability.md). Swift is a recommendation for direct Apple framework access; Rust/Python implementations can satisfy the same contract.

**Test profile:** use XCTest/Appium for reproducible app tests where their lifecycle fits. It is a separately qualified adapter, not a universal replacement for desktop operation.

Proposed first support target: Apple silicon, macOS 15+ APIs, with initial live qualification on the actual macOS 26.5.1 machine. This is a development target, not a claim that every OS in that interval is supported today. Ship no qualified matrix until tests run. Prebuilt core operation should not require full Xcode. Source compilation and optional Instruments/XCTest diagnostics have separate developer-tool requirements. Do not copy the iOS skill's full-Xcode requirement into every Mac workflow.

## 3. Process topology and trust

Run UI work in the intended user's GUI session. Keep ordinary observation and UI control unprivileged. Add an administrative helper only for specifically supported system operations; it is not required for v1 screenshots, ordinary permitted AX or basic telemetry.

Choose authenticated XPC between owned signed components, or a permission-restricted UNIX socket when supporting multiple existing backends. The choice must include peer authentication, user/session checks, request limits and version negotiation. Apple documents XPC peer code-signing requirements; check their availability against the deployment SDK/OS. Do not invent a private audit-token accessor as a shortcut. [NSXPCConnection](https://developer.apple.com/documentation/foundation/nsxpcconnection), [Peer signing requirement](https://developer.apple.com/documentation/foundation/nsxpcconnection/setcodesigningrequirement(_:)).

The outer CLI accepts an argument vector or JSON file/stdin. Do not interpolate AX labels, OCR text, application names or model-provided text into shell/AppleScript/Lua source. Bind requests to a session created by an authenticated caller. A request field such as `authorized: true` is not an authorization system; authority comes from the host/caller policy and current user task.

A local interface does not need an unauthenticated HTTP listener. Remote execution should reach the same constrained service through an authenticated transport. SSH availability and GUI readiness remain separate. A cloud LLM requires an explicitly connected local executor and artifact delivery; it cannot operate a user's Mac merely by reading the skill.

## 4. Discover capabilities on separate axes

For each operation and target report five dimensions:

| Dimension | Example states |
|---|---|
| Implementation support | implemented, unsupported, unknown |
| Current permission/session readiness | ready, permission_required, session_unavailable, unknown |
| Qualification evidence | qualified, available_untested, documented_only |
| Host/model consumption | structured_text, image_supported, video_supported, unavailable, unknown |
| Host policy for the target/operation | permitted, denied, unknown |

An installed executable is only a candidate. A schema match is not a live UI test. A preflight screen grant is not a completed screenshot. Keep the backend name/version/build, help/schema fingerprint, host process identity, privacy context and qualification record in the capability response. Implementation support includes both required OS/API availability and the adapter's implemented operation; preserve those sub-reasons separately when needed.

`host_policy` is independent of macOS privacy readiness and the user's task scope. A route denied by the active host cannot be retried through another backend to evade that restriction. The Codex app-selection attempt in the [composer case study](codex-composer-case-study.md) demonstrates this distinction: policy denial occurred before AX or pixels were returned. A product should report this boundary rather than promising every installed app is available.

`doctor` must be non-prompting by default. Query capability without capturing the user's screen or escalating privilege merely to fill a report. An explicit onboarding command can guide grants; a read-only check must not silently reset TCC, enable SSH, install packages or register a daemon.

The core capability set should include `observe.ax`, `capture.image`, `capture.recording`, `interaction.ax_action`, `interaction.set_value`, `interaction.pointer`, `interaction.keyboard`, `interaction.scroll`, `telemetry.system`, `telemetry.process`, `diagnostics.sample`, and `artifact.read`. Advertise supported variants, such as exact-window background input and audio capture, separately. Browser adapters add independently qualified page/DOM operations and session attachment; their tab/frame/document identities do not replace desktop process/window identities. [Browser contract](browser-control.md), [app qualification](app-coverage.md).

## 5. Session and target identity

Bind target identity at four levels:

- **Host:** an opaque provisioned `host_id`, OS/build/architecture and `boot_id`; no hardware serial is necessary.
- **GUI:** UID plus an opaque `gui_session_id` tied to observed login/session generation. UID alone is insufficient after logout/login.
- **Process:** PID, source-provided start time and its clock/precision, bundle ID where available, executable identity and an owned process-generation token.
- **Window/element:** live window identity, geometry epoch, backend session/generation, snapshot ID and scoped element reference.

Process names are for display/search, not unique identity. Revalidate a PID before privileged diagnostics or mutation. If a backend cannot establish sufficient identity, expose the limitation and reject identity-sensitive operations rather than inventing a precise start time.

Serialize nanosecond timestamps, byte counters and other potentially 64-bit integers as decimal strings. JavaScript consumers cannot represent every integer above 2^53 exactly. Record the original clock and resolution: converting microseconds to nanoseconds changes representation, not measurement accuracy.

## 6. Shared observation envelope

```json
{
  "schema": "macos.driver.observation",
  "schema_version": 1,
  "session_id": "session-example",
  "snapshot_id": "snapshot-42",
  "target": {
    "host_id": "host-example",
    "boot_id": "boot-example",
    "gui_session_id": "gui-example",
    "process": {
      "pid": 1234,
      "start_time_ns": "1790467200000000000",
      "start_time_clock": "unix_epoch",
      "start_time_resolution_ns": "1000",
      "generation_token": "process-generation-7",
      "bundle_id": "com.example.DriverFixture"
    },
    "window_id": "window-17"
  },
  "observed_at": "2026-09-27T00:00:00Z",
  "collection_interval": {
    "clock_id": "boot-example:mach-continuous",
    "unit": "ns",
    "start": "82000000000",
    "end": "82060000000"
  },
  "backend": {"name": "example-adapter", "version": "proposal"},
  "geometry_epoch": "geometry-5",
  "elements": [
    {
      "ref": "element-9",
      "role": "AXButton",
      "identifier": "fixture.export",
      "label": "Export",
      "value": null,
      "state": {"enabled": true, "focused": false, "visible": null},
      "unknown_reasons": {"visible": "occlusion_not_measured"},
      "frame": {
        "space": "desktop_points_top_left",
        "x": 100, "y": 200, "width": 100, "height": 30
      },
      "actions": ["AXPress"]
    }
  ],
  "coverage": {
    "scope": "target_window",
    "returned_elements": 1,
    "total_elements": null,
    "truncated": true,
    "reason": "example_contains_one_element"
  },
  "artifacts": [],
  "coherence": {"atomic": false, "status": "partial"}
}
```

This example uses synthetic IDs and values. `desktop_points_top_left` denotes the canonical global logical-point space with the primary display's top-left origin and Y increasing downward; secondary displays may have negative coordinates. Record the origin-defining CoreGraphics display identity and current topology generation. Do not use `NSScreen.main` as a stable origin: its selection relates to the key window. Convert AppKit's coordinate orientation and capture pixels explicitly; do not assume they share this convention. A real observation records separate AX, image and telemetry intervals. Their collection is not an atomic transaction. Report missing sources, skew and mismatched generations. `null` plus a reason is different from false, zero, empty or success. An empty AX tree can mean incomplete permission/support/readiness rather than a blank screen. [Apple main-screen semantics](https://developer.apple.com/documentation/appkit/nsscreen/main).

Refs are valid only for the owning backend/session/process generation and applicable observation epoch. Resolve again after a relevant UI mutation. A root screen hash is useful evidence, but unrelated animation elsewhere should not invalidate a properly revalidated semantic target; enforce scoped preconditions rather than an unconditional full-desktop hash equality rule.

## 7. Canonical action request

Proposed generic entrypoint: `macos-driver request --file /absolute/request.json`. Convenience commands can be added later over the same protocol. They are not upstream Peekaboo/AXorcist syntax.

```json
{
  "schema": "macos.driver.action_request",
  "schema_version": 1,
  "request_id": "request-91",
  "session_id": "session-example",
  "lease_id": "lease-3",
  "target": {
    "host_id": "host-example",
    "boot_id": "boot-example",
    "gui_session_id": "gui-example",
    "process_generation_token": "process-generation-7",
    "window_id": "window-17"
  },
  "precondition": {
    "snapshot_id": "snapshot-42",
    "ref": "element-9",
    "require_unique": true,
    "require_enabled": true,
    "geometry_epoch": "geometry-5"
  },
  "action": {"kind": "ax_action", "name": "AXPress", "ref": "element-9"},
  "execution": {
    "allowed_delivery": ["semantic_background", "semantic_foreground"],
    "allow_foreground": true,
    "allow_foreground_side_effects": true,
    "allow_coordinate_fallback": false,
    "timeout_ms": 10000
  },
  "verification": {
    "predicate": {
      "kind": "element_exists",
      "identifier": "fixture.export_complete"
    },
    "stable_samples": 2
  },
  "consequence": "non_idempotent",
  "idempotency_key": "run-example-export-1"
}
```

Validate all fields before dispatch. `allowed_delivery` constrains the route: semantic background/foreground, process-targeted events, exact-window background events and foreground pointer/keyboard routes are separate capabilities. The adapter reports the concrete selected route. A true `allow_foreground` permits explicit activation/focus changes within already established task scope; it does not independently authorize unrelated actions. `allow_foreground_side_effects` also covers foreground UI exposed by the action itself, such as a menu or modal sheet. A false value must not be interpreted merely as “skip activate-app.” If the route cannot meet the requested constraints, refuse before dispatch. Screen coordinates require an explicit coordinate space, source artifact/snapshot, crop/scale mapping and fresh geometry. Input text should be separate structured data, with sensitive values kept out of routine logs.

Timeouts are durations interpreted by the server's monotonic clock, including its admission queue. Do not compare a remote client's monotonic timestamps directly with the Mac's. Bound observation, dispatch and verification separately under an overall deadline, and report which phase expired.

## 8. Action results and uncertain outcomes

```json
{
  "schema": "macos.driver.action_result",
  "schema_version": 1,
  "request_id": "request-91",
  "dispatch": "may_have_dispatched",
  "outcome": "outcome_unknown",
  "verification": {
    "status": "unknown",
    "reason": "target_did_not_respond_before_deadline"
  },
  "attempts": 1,
  "action_may_have_committed": true,
  "retry_safe": false,
  "post_snapshot_id": null,
  "recording_id": "recording-2",
  "next_operation": "observe_and_reconcile",
  "artifacts": []
}
```

Keep dispatch separate from verification. `dispatched` is not verified success. If the postcondition was already satisfied before any input, an ensure-style operation returns `already_satisfied` and `not_dispatched`. If it becomes satisfied after an uncertain call, report the observed state without claiming causation that the evidence cannot establish.

Recommended verification statuses: `satisfied`, `unsatisfied`, `unknown`, `not_requested`. Recommended errors: `PERMISSION_REQUIRED`, `SESSION_UNAVAILABLE`, `UNSUPPORTED`, `AMBIGUOUS_TARGET`, `STALE_SNAPSHOT`, `TARGET_LOST`, `CAPTURE_INCOMPLETE`, `BACKEND_UNHEALTHY`, `TIMEOUT_UNKNOWN`, `BUDGET_EXCEEDED`, `POLICY_DENIED` and `PROTOCOL_MISMATCH`.

Apple documents that an AX action can return `cannotComplete` after initiating modal processing. AppleScript timeout likewise does not cancel the target operation. Therefore replay safety cannot be derived from an error code alone. [AX action semantics](https://developer.apple.com/documentation/applicationservices/1462091-axuielementperformaction), [AppleScript timeout](https://developer.apple.com/library/archive/documentation/AppleScript/Conceptual/AppleScriptLangGuide/reference/ASLR_control_statements.html).

An idempotency key deduplicates requests at the controller boundary; it cannot make a nontransactional UI backend exactly-once. Persist an intent before dispatch and a receipt afterward. A crash between those writes creates an uncertain outcome requiring reconciliation. Reusing a key with different normalized request content is an error.

The [durability and recovery contract](observability-logging-and-replay.md) specifies transactional intent, event export, storage faults and retention. Revalidate the deadline, cancellation, lease ownership/epoch, session, policy and target after a potentially slow journal commit, immediately before dispatch. If required durable state is unavailable or corrupt, refuse new task mutations; narrowly scoped emergency release of owned input remains available. Never recover an unreadable journal as an empty history and retry a possibly committed action.

## 9. Recording, telemetry and shared timelines

An episode joins related evidence using `episode_id`, action IDs and process/session identities. Record UTC for human correlation and a named local monotonic clock for durations. Preserve native video presentation timestamps and an explicit mapping to the controller timeline; wall-clock proximity alone is not sufficient for subsecond claims.

Recording transitions: `requested -> starting -> recording -> stopping -> finalizing -> finalized`, with `failed` or `partial` terminals where appropriate. Start returning a handle does not prove the first frame was recorded. Stop returning does not prove the container was flushed. An LLM can request fresh snapshots during recording; it need not wait for the entire video to finish before interacting.

Telemetry begins with source-labelled samples and actual sample windows. Counter-based rates require a valid baseline; PID reuse resets it. Link UI actions to intervals, not merely nearest list rows. Correlation supports a hypothesis; it does not establish that the UI action caused a CPU spike.

See [capture design](capture-and-observation.md) and [telemetry design](system-observability.md) for schemas and source-specific behavior. A common episode manifest should reference rather than duplicate their detailed artifacts.

Driver health is a separate observability product: report stage latency, queues, dropped frames/events, capture/collector lag, recovery and cleanup status. The [logging specification](observability-logging-and-replay.md) defines event correlation and clock mappings. An optional run groups episodes; it does not replace host/session identity or an action's request key. Persist actual tool/media delivery receipts so a report can distinguish stored evidence from evidence received by the model.

## 10. Leases, cancellation and user coexistence

Use one owned mutation lane for global pointer/keyboard/clipboard state. Semantic operations that cannot affect shared focus may use per-process lanes after qualification. Read-only capture and telemetry can run concurrently with interaction, with bounded CPU/memory/disk budgets.

Leases prevent two cooperating controllers from issuing conflicting input; they do not prevent a person or unrelated app from changing focus. Detect and revalidate relevant state. Yield on interference that makes the target uncertain. A human stop mechanism should remain reachable without relying solely on the model's next tool call.

Cancellation stops future dispatch, terminates owned recording/collector work cleanly and finalizes evidence. Cleanup only releases synthetic held input owned by the request, according to the backend's supported lifecycle. A client disconnect does not prove an in-flight AX call stopped. Never kill the target app merely to cancel a blocked driver call. Document operations that cannot be interrupted safely.

On helper restart invalidate process-local refs and capture handles, inspect the journal, mark unfinished work uncertain and recover artifact status. Do not automatically resume input sequences whose preconditions are no longer known.

## 11. Evidence and artifact delivery

Store evidence outside the installed skill directory in a task-owned run directory. Every artifact gets a kind, absolute local path, MIME type, size, lifecycle state, producer/version, source scope, timestamps and SHA-256 once finalized. Derived frames/OCR/summaries identify their parent artifact and transformation settings. Keep raw and redacted derivatives distinct.

The host decides how media is delivered: local image viewer/tool, supported native video input, selected frames, or structured text. Do not put multi-megabyte base64 media into ordinary JSON logs. Remote hosts need an explicit authorized artifact transport, not an assumption that local paths are readable remotely.

Choose bounded retention and keep session credentials/secret fields out of public reports. Video or full-display capture may include unrelated content; choose the task-relevant scope and make the selected scope visible. This is a concrete property of capture, not a requirement to reconfirm every screenshot already authorized by a UI task.

Use [offline evidence replay](observability-logging-and-replay.md) to inspect this history without live desktop/browser handles. Reducer/parser replay and off-trace model evaluation have distinct contracts. Optional live reenactment is a new run with fresh identities and current authority; a historical log cannot supply a lease or grant permission. Preserve still-valid user authorization while checking the current target and policy. The [test plan](test-plan.md) and [model evaluations](evaluations.md) verify these boundaries independently.

## 12. Protocol evolution

Use major schema version negotiation. Reject unsupported action semantics; never guess a renamed flag. Optional observation fields can be additive if unknown fields are tolerated, but missing required identity/evidence cannot be synthesized. Store raw adapter output on normalization failure and return a bounded failure summary.

Record installed release and inspected commit separately. Help or source updates may precede a binary release. The owned facade should shield skills from upstream flag churn through pinned, tested adapters; the skill should still report the actual backend and known limitations.
