# Interaction subsystem and backend adapters

Research date: 2026-09-27. This document specifies a **proposed** subsystem for a model-agnostic `macos-driver`. It does not claim that this driver is implemented. Third-party syntax below was checked against pinned upstream documentation and selected source files; no third-party tool was installed or used to operate this desktop during this research.

The central design decision is to expose **intent, delivery mechanism, destination, and evidence separately**. “Press this button,” “send a mouse click,” and “the document was saved” are different claims. A reliable driver must preserve those differences all the way from its CLI/MCP tools to its logs.

## 1. Preserve the iOS driver's loop, expand its target model

The existing [iOS Simulator Driver](../../skills/ios-simulator-driver/SKILL.md) and its [controller contract](../../skills/ios-simulator-driver/references/controller-contract.md) already establish the right workflow: observe, select a unique target, make one transition, then verify a postcondition. Preserve the lease, snapshot references, typed errors, evidence artifacts, bounded waits, and prohibition on replay after an uncertain mutation.

A Mac requires additional identity and interference handling. One desktop can contain several apps, windows from several processes, system menus, attached sheets, multiple displays, different Spaces, and simultaneous physical user input. There is no equivalent of one Simulator's isolated input surface.

Every mutation must therefore carry the selected `session_id`, `host_id`, `boot_id`, `gui_session_id`, process identity, and relevant window/snapshot identity. The proposed process identity includes PID, start time with clock and source resolution, bundle ID where available, and a driver-owned generation token. Represent nanosecond timestamps as decimal strings where JSON-number precision would otherwise be lost; scaling a source timestamp does not improve its precision. A process-start timestamp distinguishes PID reuse; it is not a security authentication token. Bind the authenticated helper connection and executable identity separately.

Do not treat a bundle ID, window title, tree path, or screenshot label as a globally unique handle. A bundle may own several live processes or windows. A window ID may become invalid or be reused. A row occupying index 12 after scrolling may describe a completely different object.

## 2. Split operations by semantics

These are **proposed driver operations**, independent of any particular backend's names.

| Operation | Meaning | Evidence required |
|---|---|---|
| `activate` | Invoke the control's normal semantic action | Supported action on the intended live element; application postcondition |
| `pointer_click` | Deliver a particular mouse-button/count/modifier sequence | Current geometry, routing/focus, dispatch receipt, fresh semantic or visual result |
| `focus` | Request an element as the text/key receiver | Fresh receiver identity, not merely frontmost app |
| `set_value` | Replace a supported attribute using its native type | Settable attribute, exact destination, typed readback and relevant workflow state |
| `type_text` | Enter text using specified insertion semantics | Confirmed receiver; declared mechanism; partial-delivery accounting |
| `key` / `hotkey` | Deliver physical/logical keys or a shortcut | Receiver/window guards, held-input cleanup, observed shortcut effect |
| `scroll` | Move a particular container along an axis | Container identity, units/mechanism, actual viewport progress |
| `reveal` | Bring a known descendant into view | Supported reveal action or bounded container search; fresh visibility |
| `drag` | Press, move along a path, and release | Source/destination frames, foreground lease, cleanup and drop result |
| `set_selection` | Select item/text/range through supported semantics | Typed supported attribute/action; observed selection |

This prevents misleading abstraction. For example, the reviewed `ax-cli` documents `ax click` as `AXPress`, and `ax type` as replacement of the complete `AXValue`, without synthesized keystrokes. An adapter must map those to `activate` and `set_value`, respectively, rather than infer behavior from their command names. [Pinned ax-cli documentation](https://github.com/watzon/ax-cli/blob/191f7aebdb4f9f4e6da6f299bd6fc30c64de5b23/README.md).

## 3. Apple-native core

### Accessibility for semantic operations

Build the native semantic adapter around `AXUIElementCreateApplication`, attribute/action enumeration, typed attribute reads/writes, `AXUIElementPerformAction`, and bounded tree traversal. Ask the element for its supported actions and ask whether an attribute is settable. A role such as “button” is useful context but is not proof of supported `AXPress`. Preserve unsupported, no-value, invalid-element, permission, and messaging errors distinctly. [Apple AX API](https://developer.apple.com/documentation/applicationservices/axuielement_h).

Store role/subrole, identifier, label/description, value classification, enabled/selected/focused state, parent/container, frame, supported actions, and writable attributes. Missing information is `unknown`, not automatically false. Limit node count, depth, wall time, and attribute payload size; provide explicit pagination/expansion. Apple offers indexed attribute-array reads, useful for bounded traversal instead of requesting an entire large collection. [Apple indexed AX reads](https://developer.apple.com/documentation/applicationservices/1462060-axuielementcopyattributevalues).

Use a long-lived helper with an AX observer run loop. Subscribe to useful per-process events such as focus, window, destruction, value, and layout changes when supported. Notifications are invalidation hints and wakeups for fresh reads; they should not become the only source of truth. Apple requires an observer per observed app and registration of its run-loop source. An unsupported notification must leave polling available. [Apple notifications](https://developer.apple.com/documentation/applicationservices/axnotificationconstants_h), [notification registration errors](https://developer.apple.com/documentation/applicationservices/1462089-axobserveraddnotification).

Native AX calls can block on the target process. Place them behind bounded execution lanes; keep the cancellation, artifact, and input-cleanup control channel responsive. Configure an AX messaging timeout appropriate to the remaining deadline. Apple distinguishes a process-global default from a timeout attached to one accessibility object; equal object references do not automatically inherit an object-specific setting. [Apple timeout API](https://developer.apple.com/documentation/applicationservices/1459345-axuielementsetmessagingtimeout).

### CoreGraphics for events

Use modern `CGEvent` creation/posting APIs for pointer, keyboard, and wheel delivery. Posting is a dispatch operation: `CGEventPost` returns no application-level acknowledgment. The separate `CGEventPostToPid` API also does not establish that a particular field or window consumed the event. Model an exact-window background route as a separately qualified capability, not as an automatic consequence of having a PID. [Apple event posting](https://developer.apple.com/documentation/coregraphics/cgevent/post%28tap%3A%29?language=objc), [PID posting](https://developer.apple.com/documentation/coregraphics/cgevent/posttopid%28_%3A%29?language=objc).

Keep event synthesis distinct from event monitoring. The driver should request/probe only the permissions required by the active capability and execution host. Do not silently begin global key monitoring as part of ordinary typing or clicking. Permission and deployment details belong to the package's security documentation.

### Public API boundary

A native adapter can perform useful work entirely through public AX, AppKit, and CoreGraphics interfaces. Exact correlation between independently enumerated AX windows and graphics-window IDs may be ambiguous when multiple windows have the same title and bounds. Never upgrade such a heuristic match into an exact receipt. Return process-scoped authority, use another qualified mapping method, or refuse operations that require exact-window routing.

Keep any private window/Spaces bridge in an optional adapter with its own capability flag, compatibility matrix, and failure boundary. The earlier [third-party source review](../../.research/macos-cli-control-2026-09-27/third-party.md) identified selected private dependencies; “works with SIP enabled” does not establish a public-API-only implementation.

## 4. Snapshot references and target resolution

Element references should be opaque, producer-bound handles. The model must copy them from observations rather than manufacture them. A proposed reference record contains:

```json
{
  "schema": "macos.driver.element_ref",
  "schema_version": 1,
  "session_id": "session-17",
  "host_id": "host-a",
  "boot_id": "boot-opaque",
  "gui_session_id": "gui-opaque",
  "snapshot_id": "snapshot-42",
  "ref": "e17",
  "producer_id": "helper-8",
  "backend_id": "native-ax",
  "process": {
    "pid": 1234,
    "start_time_ns": "1780000000000000000",
    "start_time_clock": "unix_epoch",
    "start_time_resolution_ns": "1000",
    "generation_token": "process-generation-7",
    "bundle_id": "com.example.Editor"
  },
  "window_id": "window-91",
  "native_window_id": 91,
  "window_identity_strength": "exact",
  "observation_generation": 42,
  "role": "AXButton",
  "identifier": "saveButton",
  "allowed_operations": ["activate"],
  "raw_actions": ["AXPress"]
}
```

This is an illustrative record, not proof that all listed identity fields can be obtained for every target. Capability discovery must state whether process and window attestation are available. When the helper cannot establish the required identity, it returns an explicit limitation instead of filling in a plausible value.

Resolution order:

1. Verify the authenticated producer, session, process generation, and requested window boundary.
2. Resolve the live AX object within that boundary using the cached native reference and identity facts.
3. Re-read the minimum action-critical state: role, relevant identifier, enablement, supported action, frame/receiver where needed.
4. Reject ambiguity. Do not silently choose the first similarly labeled element.
5. Check the precondition immediately before mutation, then dispatch once.

Invalidate mutation eligibility after a target exits/relaunches, helper restarts, display geometry changes, navigation or scrolling changes the relevant subtree, or an action's outcome is uncertain. Retain the old record as historical evidence. A backend switch also invalidates refs; do not translate `e17` from one backend by position alone.

For stable UI, narrowly scoped revalidation is more practical than rejecting every incidental screen-pixel change. A clock changing in the menu bar should not invalidate an unrelated semantic save button. Conversely, a coordinate click needs the exact relevant geometry and region checked again.

## 5. Clicking and foreground behavior

### Semantic activation

`activate` invokes a supported action such as `AXPress` on the selected element. It does not imply hover, mouse-down/mouse-up, modifier state, double-click, drag, or native mouse gesture recognizers. The postcondition should describe application behavior: a selected state changes, a document appears, a menu opens, or an operation completes.

A checkbox should normally be activated and its resulting state checked; do not assume writing its value reproduces its application behavior. Apple's SDK explains that widget functionality may rely on activation even when other controls such as scrollbars expose writable values. The research folder retains the SDK excerpts and file hashes used here. [Apple value attribute](https://developer.apple.com/documentation/applicationservices/kaxvalueattribute), [local SDK evidence](../../.research/macos-driver-design-2026-09-27/interaction/apple-sdk/manifest.json).

### Pointer click

`pointer_click` must declare button, count, modifiers, coordinate space, destination, and delivery mode. For ordinary foreground input: acquire the desktop mutation lease, activate the intended app/window, wait for its focus/geometry, validate the hit point, and then emit the sequence. Changing focus is itself a visible side effect and belongs in the receipt.

Use AX hit-testing as one guard. Apple defines top-left screen coordinates and warns that hit-testing follows window z-order; a system-wide query is not restricted to the intended app. Therefore inspect the hit element's owner and window/container, and reject an overlay or another app. [Apple AX hit-testing](https://developer.apple.com/documentation/applicationservices/1462077-axuielementcopyelementatposition?language=objc).

A semantic frame does not establish pointer hittability. Account for clipping by ancestors, sheets, menus, floating panels, occlusion, animation, disabled controls, and exposed hit areas smaller than a container. Prefer a supported activation point if available; otherwise choose an interior point from the visible intersection and validate it. A coordinate click on a custom-drawn canvas requires a fresh screenshot and post-action visual evidence.

### Background is a set of capabilities

Distinguish `semantic_background`, `process_event_background`, `exact_window_event_background`, and `foreground_pointer`. Supporting one does not establish the others. An AX action may cause a menu, sheet, or app activation even when the caller did not explicitly focus the app. Track both delivery and permitted side effects.

The current Peekaboo click documentation describes background AX activation and separately qualified exact-window pointer routes; it binds snapshots to their producer and process/window identity. It also describes emitted-unit accounting and refuses invalid routes instead of injecting globally. Those are useful design precedents, but must be qualified against the installed client and helper. [Pinned click documentation](https://github.com/openclaw/Peekaboo/blob/1866bdc30a80363dce534afe1b8e6dc90f442162/docs/commands/click.md).

**No hidden downgrade:** a request requiring background operation must not fall back to foreground injection. An exact-window request must not fall back to an app-only route. A semantic-only request must not fall back to pixels. Return the missing capability and permitted alternatives. If the user's task already authorizes ordinary visible UI interaction, the planner can explicitly choose the foreground alternative without repeatedly asking permission for each routine step.

## 6. Scrolling, reveal, and virtualized views

Scrolling is a container operation, not simply “send wheel down.” A document can contain a vertical outer scroll view, a horizontal gallery, an independently scrolling sidebar, and an inner code editor.

The proposed planner should:

1. Identify the requested content and nearest relevant scroll container; preserve its ancestor chain.
2. Read visible descendants, axis, scrollbar ownership/orientation/range, and advertised actions.
3. Select one mechanism with explicit units: native numeric value, directional page action, increment/decrement action, or pixel/line wheel input.
4. Move by one bounded amount, then compare that container's visible descendants/content offset/scrollbar value and a targeted screenshot.
5. Stop at the target, a proven edge, no progress, a changed container, or the search budget.

Apple's `AXVisibleChildren` describes the subset currently in view and is recommended for scrollable or obscured children. It is useful evidence but cannot enumerate unmaterialized virtual rows. An absent item in the current AX snapshot therefore does not prove the item does not exist in the underlying application data. [Apple visible children](https://developer.apple.com/documentation/applicationservices/kaxvisiblechildrenattribute).

Use `AXScrollToVisible` only when the concrete target advertises/supports it. The action's existence in Apple's action catalog is not a guarantee that every application exposes it. If the target has no live element because its row is virtualized, use an app-provided search/filter when appropriate or a bounded scroll-and-observe search. [Apple action catalog](https://developer.apple.com/documentation/appkit/nsaccessibility-swift.struct/action?language=objc).

For virtual lists, record content keys/labels plus neighborhood context, not only reusable row object IDs. Discard stale row refs after scrolling. Detect repetition and no progress using a combination of visible content, scroll value, and region hash. Whole-screen pixel changes alone are unreliable because a cursor or unrelated animation may continue changing.

The reviewed Peekaboo scroll implementation documents numeric-scrollbar, directional AX, and constrained exact-window wheel routes, with partial/indeterminate outcomes and no route replay after accepted work. Its `--amount` is route-dependent, so the facade should not represent it as a guaranteed number of screen pixels or pages. [Pinned scroll documentation](https://github.com/openclaw/Peekaboo/blob/1866bdc30a80363dce534afe1b8e6dc90f442162/docs/commands/scroll.md).

Apple's wheel API explicitly distinguishes measurement units and cautions that large deltas can behave unexpectedly. Prefer measured small steps. A scroll-wheel sequence is also not a promise of native trackpad momentum, multi-touch, magnification, or rotation; negotiate those as separate capabilities. [Apple wheel event API](https://developer.apple.com/documentation/coregraphics/cgeventcreatescrollwheelevent?language=objc).

After any partial scroll, observe before calculating the remainder. Do not replay the full requested distance through a second backend.

## 7. Text entry, shortcuts, and clipboard

Expose the desired text semantics explicitly:

| Mode | Appropriate when | Main caveat |
|---|---|---|
| `replace_value` | A supported field should contain exactly a value | May bypass key/input/autocomplete behavior |
| `insert_text` | Text should be inserted at current selection | Requires a known live receiver and supported insertion method |
| `key_sequence` | The app must see keys/shortcuts or an input method must participate | Layout, focus, modifiers, composition, and partial sequences matter |
| `paste` | The app's paste behavior is intended | Mutates clipboard and may trigger app-specific paste handling |

Do not combine replacement and append semantics under an unqualified `type` abstraction. Split clearing, text entry, and Return/Submit into independently auditable transitions whenever they have different effects. Verify multiline text, composed characters, emoji, right-to-left text, and non-US layouts in the qualification suite.

Apple permits a Unicode string to be attached to a keyboard event but warns that frameworks can ignore it and translate from virtual keycode/event state themselves. Therefore “Unicode event constructed” is insufficient evidence that every app received the desired text. [Apple Unicode keyboard events](https://developer.apple.com/documentation/coregraphics/cgevent/keyboardsetunicodestring%28stringlength%3Aunicodestring%3A%29?language=objc).

Before keyboard injection, confirm the actual focused element belongs to the intended process/window and is appropriate for entry. Frontmost app alone is insufficient; focus may be in a search box, a sheet, an editor, or a transient menu. Preserve secure-field classification without exposing the field contents. For secrets, verify masked/focus/subsequent workflow state rather than logging or comparing plaintext through model-visible output.

The current Peekaboo `type` docs describe multiple delivery mechanisms and differentiate confirmed changes from dispatched-but-unverified work. Its optional dispatch-acceptance flag does not convert event delivery into evidence that text arrived. Adapt the canonical outcome, not merely exit status or a top-level success flag. [Pinned typing documentation](https://github.com/openclaw/Peekaboo/blob/1866bdc30a80363dce534afe1b8e6dc90f442162/docs/commands/type.md).

For direct value replacement, require settable/type evidence, issue one write, then read the same target back within a bound. An exact string match establishes field content, not server submission, framework input events, or persistence. Peekaboo's direct-value command currently rejects secure fields and documents that replacement is unsuitable when keystrokes, IME behavior, autocomplete, or undo grouping are required. [Pinned value documentation](https://github.com/openclaw/Peekaboo/blob/1866bdc30a80363dce534afe1b8e6dc90f442162/docs/commands/set-value.md).

Clipboard handling needs its own lease, evidence, and restoration policy. Record which pasteboard generation the driver changed. Restore only if it still owns the written generation; preserve a newer clipboard value written by the user or another app. Never log the entire previous clipboard just to support cleanup. Consider unavailable/lazy/custom pasteboard representations an explicit restoration limitation.

## 8. Coordinate transforms

Define the contract's `desktop_points_top_left` space as top-left-oriented desktop logical points for input. Every screenshot/video frame should carry a mapping from its pixel space to that canonical space, including crop origin, content rectangle, output resize/letterboxing, display/window bounds, and geometry generation. Window-relative coordinates need their own named space. Do not allow a bare `(x,y)` whose meaning changes with incidental flags.

For a simple axis-aligned crop without padding or rotation, a valid mapping is:

```text
desktop_x = crop_origin_x + image_x * captured_width_points / image_width_pixels
desktop_y = crop_origin_y + image_y * captured_height_points / image_height_pixels
```

For padding, rotation, or other transforms, use an explicit affine mapping and valid-content mask. A stitched multi-display image may need piecewise mappings. Reject points in synthetic gaps, shadows excluded from the target, padding, or unsupported transformed regions.

Retina displays do not justify dividing every coordinate by two. Different displays/capture settings can have different scales; a window may move between them or straddle them. AppKit exposes explicit backing-coordinate conversions. Use actual capture metadata and appropriate coordinate conversion rather than an inferred universal scale. [Apple NSScreen coordinate conversions](https://developer.apple.com/documentation/appkit/nsscreen).

Include negative global coordinates for displays left/above the primary display. Distinguish AppKit coordinate orientation from AX/CG conventions. Add tests for display arrangement changes, mirroring, rotation, scaled modes, a dock/menu bar on another display, full-screen windows, and captures that include window decorations or shadows.

A frame from a screen recording is historical evidence. Before clicking a point chosen from that frame, capture/revalidate the present destination. Do not let a model reuse an old video coordinate as though it represented live screen state.

## 9. Verification, timeout, and cancellation

### Three independent conclusions

Keep these fields independent:

1. **Dispatch:** not sent, accepted, partially sent, or unknown.
2. **Observed effect:** changed, unchanged, unknown, or not observable with this capability.
3. **Postcondition:** satisfied, unsatisfied, or unknown.

A save button may disappear while the save fails. A field may already contain the requested value before mutation. A spinner disappearing is not the same as server acceptance. Formulate the postcondition at the smallest level that actually establishes the user's intended transition.

Use notification-driven wakeups plus bounded polling. Store both UTC timestamps and monotonic timestamps with `clock_id`; deadlines must be monotonic. State the sampling interval and allowed lag between AX and pixels. Settle the relevant region/predicate rather than waiting for the whole machine to become idle. CPU, network, or animation activity may legitimately continue.

Peekaboo's dedicated verifier provides a useful precedent: ternary satisfied/unsatisfied/unknown outcomes, consecutive stable samples, and fresh native state. The facade still needs to express broader application postconditions when a simple AX attribute does not establish completion. [Pinned verifier documentation](https://github.com/openclaw/Peekaboo/blob/1866bdc30a80363dce534afe1b8e6dc90f442162/docs/commands/verify.md).

### Unknown outcome is mandatory

Apple documents that an AX action can time out while the target is performing modal processing; the error does not establish that the action failed. Therefore a timed-out `AXPress` must not automatically become “click did not happen.” [Apple action semantics](https://developer.apple.com/documentation/applicationservices/1462091-axuielementperformaction), [saved SDK excerpt](../../.research/macos-driver-design-2026-09-27/interaction/apple-sdk/AXUIElement.h.excerpts.txt).

The state machine after possible dispatch is:

```text
dispatch_started -> verification
dispatch_started -> timeout/cancellation/transport_loss -> outcome_unknown
outcome_unknown -> fresh_observation -> satisfied | unsatisfied | still_unknown
```

Stopping a client process, cancelling an RPC, or killing a helper does not retract an event already posted or undo an accepted AX request. An idempotency key can deduplicate client retries to the driver; it cannot make arbitrary app UI actions idempotent. Persist a minimal journal before dispatch so a reconnect can ask what is known without replaying.

### Cleanup held input

Every mouse-down/key-down must have an owned release obligation. Maintain a ledger of synthetic held buttons/keys and their original destination. Cancellation before dispatch produces a clean cancellation. Cancellation after any emitted unit records its exact prefix, stops additional work, and executes bounded cleanup for driver-owned held input.

For PID-targeted cleanup, verify the original live process generation; never send release events to a recycled PID. For foreground input, release only synthetic state the driver owns. Do not blindly clear physical modifiers, move the user's cursor back, or refocus an old window after the user has moved on. Cursor/focus restoration should use compare-and-swap style ownership checks and report when newer state was preserved.

If cleanup cannot be confirmed, mark the session `input_state_uncertain`, stop ordinary mutations, and surface the affected input plus recovery information. A transport timeout should leave a supervisor/watchdog capable of cleanup; the input-critical path should not depend on the LLM staying connected.

## 10. Capability negotiation and backend selection

Negotiate per operation and execution host, not simply “Peekaboo installed.” The installed CLI, resident app/helper, permissions, target app, and active session may support different subsets.

A proposed capability entry:

```json
{
  "operation": "activate",
  "backend_id": "peekaboo",
  "support": "unknown",
  "readiness": "unknown",
  "host_policy": "unknown",
  "qualification": "documented_only",
  "model_consumption": ["structured_text"],
  "transport": "local_helper",
  "identity_strength": "exact_window",
  "delivery_modes": ["semantic_background", "foreground"],
  "requires": ["accessibility", "live_gui_session"],
  "qualifiers": ["action_advertised_by_live_element"],
  "foreground_side_effects": "possible",
  "verification": ["ax_predicate", "screenshot"],
  "private_api_dependency": "reported_separately_by_feature",
  "qualification_id": null
}
```

The example expresses schema shape, not measured support on this Mac. Return implementation `support`, current `readiness`, `qualification`, `model_consumption` and target-specific `host_policy` as independent axes from the [shared contract](architecture-and-contract.md). Use associated reasons such as `permission_missing`, `session_unavailable`, `backend_missing`, `target_unsupported`, `policy_denied` or `not_qualified` without collapsing them into one available/unavailable boolean. Read-only discovery should not itself request grants or install software. A policy denial stops the denied action; an alternate adapter is not a way to evade it.

Require the following negotiation checks:

- Client/helper version and protocol compatibility, schema/help fingerprint, and source/release identity.
- Which authenticated process executes capture, AX, events, and diagnostics; its permission state.
- Supported routing identity, snapshot producer/ownership, and whether references survive separate CLI invocations.
- Cancellation behavior, partial-dispatch counters, raw error preservation, and outcome schema.
- Input method semantics, units, supported coordinate spaces, and foreground side effects.
- Public/private API dependencies for the selected feature and the environment used to qualify it.

Resolve a backend before mutation. A refused unsupported operation with proof of zero dispatch can select another authorized route. Any accepted or uncertain prefix requires observation and a new plan. Never issue the same mutation through several backends “until one works.”

## 11. Concrete backend assessment

| Backend | Recommended role | Adapter work still required |
|---|---|---|
| Native Swift AX/CGEvent | Long-term controllable core, typed operations, small dependency surface | Entire identity, synchronization, evidence, geometry, and cleanup contract |
| Peekaboo | First integrated candidate to qualify | Pin client/helper, normalize canonical outcomes, enforce driver policy beyond backend defaults |
| AXorcist | Reusable Swift semantic library | Distinguish library/CLI layers, add process/window receipts and full postcondition verification |
| ax-cli | Focused inspection and diagnostic adapter | Reject first-match ambiguity, map command semantics correctly, add driver-level leases and receipts |
| Hammerspoon | Optional resident host for a user's existing automation environment | Fixed Lua interface, controlled JSON output, lifecycle and host permission/identity handling |
| cliclick | Optional minimal foreground event adapter | No built-in semantic state; facade must supply observations, geometry, focus, cleanup, and verification |

This is a design recommendation, not a benchmark ranking. Do not make all six mandatory dependencies. A first useful implementation can combine one qualified integrated backend with the driver's own contract, then add a native backend as requirements justify it.

The reviewed AXorcist `Element.performAction` delegates to Apple's action API and throws its errors; its attribute setter preserves native errors. These are useful primitives, but they do not independently prove an application postcondition. Preserve those errors rather than flattening them into success/failure strings. [Pinned action wrapper](https://github.com/openclaw/AXorcist/blob/1668298badaee5afafbd71f2d4867b2d2260fc6e/Sources/AXorcist/Core/Element%2BActions.swift), [pinned value wrapper](https://github.com/openclaw/AXorcist/blob/1668298badaee5afafbd71f2d4867b2d2260fc6e/Sources/AXorcist/Core/Element%2BValueSetting.swift).

Hammerspoon exposes AX objects and explicitly advises reading back a value when confirmation matters. Its `hs` CLI executes code inside a running resident app and supports a fail-if-not-running option. For an LLM-facing adapter, expose a fixed request dispatcher rather than arbitrary model-generated Lua as the normal tool contract. [Hammerspoon AX documentation](https://www.hammerspoon.org/docs/hs.axuielement.html), [pinned CLI manual](https://github.com/Hammerspoon/hammerspoon/blob/23e387e2805a9890066366e0ac96c71b27f0cfd5/extensions/ipc/cli/hs.man).

Keep AeroSpace/yabai outside the primary input backend: they are optional window-management adapters. A browser DOM/WebDriver adapter is likewise useful when an existing authorized browser session supports the task, but must preserve the selected tab/session and not pretend a new isolated browser is the user's current tab.

## 12. Verified third-party syntax, separated from proposed syntax

The following are examples documented at the pinned commits. They are not a script executed during this research. Placeholder values must come from real fresh discovery. CLI availability and installed help must be checked before use; `main` documentation can exceed released builds.

```bash
# Peekaboo: observe one exact window and retain its returned snapshot/element IDs.
peekaboo see --window-id "$WINDOW_ID" --json

# Explicit direct replacement; this syntax uses a positional value.
peekaboo set-value "hello" --on "$ELEMENT_ID" --snapshot "$SNAPSHOT_ID"

# Named AX activation; the current action command requires foreground permission
# for an action that may expose foreground UI.
peekaboo action AXPress --on "$ELEMENT_ID" --snapshot "$SNAPSHOT_ID" --foreground

# One selected container; capture fresh state after the scroll.
peekaboo scroll --direction down --amount 1 --on "$ELEMENT_ID" --snapshot "$SNAPSHOT_ID"

# Read-only predicate evaluation.
peekaboo verify --pid "$PID" --on button:Reload --exists --enabled --json
```

Sources: [see](https://github.com/openclaw/Peekaboo/blob/1866bdc30a80363dce534afe1b8e6dc90f442162/docs/commands/see.md), [set-value](https://github.com/openclaw/Peekaboo/blob/1866bdc30a80363dce534afe1b8e6dc90f442162/docs/commands/set-value.md), [action](https://github.com/openclaw/Peekaboo/blob/1866bdc30a80363dce534afe1b8e6dc90f442162/docs/commands/action.md), [scroll](https://github.com/openclaw/Peekaboo/blob/1866bdc30a80363dce534afe1b8e6dc90f442162/docs/commands/scroll.md), [verify](https://github.com/openclaw/Peekaboo/blob/1866bdc30a80363dce534afe1b8e6dc90f442162/docs/commands/verify.md).

This research refresh found real drift from earlier examples: current documentation uses `action` and positional `set-value` input. Do not assume older `perform-action` or `--value` forms remain supported without inspecting the installed version.

Read-only ax-cli inspection examples:

```bash
ax tree --pid "$PID" --json
ax find --app Safari --visible --show-paths --json
ax watch --app Finder --json
```

These help diagnose semantic coverage. A future `macos-driver` adapter must still establish identity and uniqueness before it uses inspection output for mutation. [Pinned ax-cli documentation](https://github.com/watzon/ax-cli/blob/191f7aebdb4f9f4e6da6f299bd6fc30c64de5b23/README.md).

**Proposed facade syntax, not an existing executable:**

```bash
macos-driver request --file /absolute/path/action-request.json
```

An illustrative request fragment:

```json
{
  "schema": "macos.driver.action_request",
  "schema_version": 1,
  "request_id": "request-19",
  "session_id": "session-17",
  "precondition": {"snapshot_id": "snapshot-42", "ref": "e17"},
  "action": {"kind": "ax_action", "name": "AXPress", "ref": "e17"},
  "execution": {
    "allowed_delivery": ["semantic_background"],
    "allow_foreground_side_effects": false,
    "allow_coordinate_fallback": false
  },
  "verification": {
    "predicate": {"kind": "element_exists", "identifier": "document.saved"},
    "stable_samples": 2
  }
}
```

The full request must also carry the established lease, deadline, consequence, explicit activation policy and identity fields from the [shared contract](architecture-and-contract.md). A compact example does not make those optional. `allowed_delivery` and `allow_foreground_side_effects` use that contract's separate route and side-effect constraints. If these cannot be guaranteed, refuse before dispatch and identify the compatible alternative. `activate` in the operation table is the model-facing intent; this example selects its concrete `ax_action` mechanism.

## 13. Action result evidence

Return enough evidence for a text-only model, a vision model, or a different client to assess exactly what is known. A proposed receipt should include:

- `action_id`, session/lease/target identities, original snapshot, producer and backend versions.
- Requested operation, selected mechanism, coordinate transform and resolved point where applicable.
- Foreground/focus before and after, authorized side effects, destination identity rechecks.
- Dispatch status and counts, accepted prefix, native error domain/code, cancellation phase, cleanup state.
- Fresh snapshot and artifact references, UTC/monotonic observation times, predicate results and evidence strength.
- `postcondition_status`, `retry_safe`, `requires_fresh_observation`, and a reason for uncertainty.

Use explicit unknown values. “Unavailable AX field” is not an empty string. “Screenshot saved” is not “screenshot visually inspected.” A text-only LLM can evaluate semantic predicates but must report that it did not visually inspect pixels. A vision-capable client should receive the actual image/frame through its host's media interface; a filesystem path alone is insufficient for a remote model.

Retain raw adapter output beside normalized evidence. If normalization fails after mutation, return an unknown outcome with the raw artifact, not a pre-dispatch validation failure. Avoid logging secret field contents or full unrelated document text in routine receipts.

## 14. Qualification cases that determine release readiness

Before advertising an operation as supported, exercise it on a source-owned fixture app and selected real apps on each supported macOS/backend combination. The fixture should expose deliberate delayed actions, duplicate labels, modal callbacks, unstable geometry, and inaccessible/custom surfaces.

| Test group | Required proof |
|---|---|
| Identity | PID reuse/relaunch, same-title windows, stale refs, producer restart, wrong helper, wrong GUI session all refuse before mutation |
| Activation | AXPress works on supported controls; unsupported/misleading actions do not trigger unapproved pixel fallback |
| Pointer | Single/double/right/modifier clicks, overlapping windows, menus, attached sheets, moving windows, and physical user interruption |
| Text | Replacement versus append, exact receiver, non-US layouts, Unicode/emoji/RTL, multiline input, IME, secure fields, partial entry |
| Scroll | Nested axes, virtual rows, hidden scrollbars, no-progress edges, app search, partial scrolling, stale refs after reuse |
| Geometry | Retina/non-Retina, display left/above primary, scaled output, crops/shadows, rotated displays, window crossing displays |
| Timing | Delayed AX readback, action timeout that still commits, hung app, long modal run loop, missing notifications |
| Cancellation | Before dispatch, after down, mid-drag, mid-hotkey, client disconnect, helper crash, process exit/PID reuse during cleanup |
| Verification | Dispatch-only result never becomes verified success; preexisting predicate is distinguished from a confirmed new effect |
| Coexistence | Cursor/focus/clipboard restoration preserves newer user state; only one foreground mutation sequence runs at once |

Measure false-success rate, wrong-target refusals, unknown outcomes, completion latency, AX/visual disagreement, and cleanup failures. A low raw click-error rate is insufficient if verification silently produces false positives.

## 15. Research evidence and version boundary

Fresh GitHub reads were saved under [interaction research evidence](../../.research/macos-driver-design-2026-09-27/interaction/). Each repository folder contains a manifest with retrieval time, commit SHA, source paths, and URLs.

| Project | Commit reviewed |
|---|---|
| Peekaboo | `1866bdc30a80363dce534afe1b8e6dc90f442162` |
| AXorcist | `1668298badaee5afafbd71f2d4867b2d2260fc6e` |
| ax-cli | `191f7aebdb4f9f4e6da6f299bd6fc30c64de5b23` |
| Hammerspoon | `23e387e2805a9890066366e0ac96c71b27f0cfd5` |

Apple documentation was checked through official developer pages and installed SDK declarations. Local SDK excerpts record the exact SDK path/version and source-file hashes. These checks establish documented API and selected source behavior; they do not establish end-to-end compatibility, permission readiness, timing, or input success on this laptop. Those require the qualification work above.
