# App coverage: how broadly can a macOS driver operate?

Research date: 27 September 2026. This document extends the [driver architecture](architecture-and-contract.md) with an application qualification model. It is a **design and source review**, not evidence that the proposed driver controls all installed applications. No application was operated, no text was entered or submitted, and no permission was changed for this chapter.

## 1. Broad coverage is achievable; universal control is not a defensible promise

A macOS driver can expose a common interface across many applications because pixels, desktop input and Accessibility are shared system facilities. That makes an app-independent skill practical. It does not make every control discoverable, every value writable, every background action reliable, or every protected surface available.

The correct unit of support is **an operation on a particular application surface, version, state and execution route**. For example, an app might allow reading its sidebar and pressing a toolbar button through AX, require focused keyboard input for its rich editor, expose a canvas only as pixels, and refuse automation of an authentication step. Calling the whole app “supported” loses those distinctions.

Apple's client API lets a driver enumerate an element's available actions and explicitly reports unsupported or incomplete implementation cases. Build on that evidence rather than treating a button-shaped region, an app's toolkit, or its successful launch as proof of control. [Apple action discovery](https://developer.apple.com/documentation/applicationservices/1462053-axuielementcopyactionnames).

An LLM also needs a connected local executor that implements these operations. A text-only model can reason about AX/OCR/telemetry results; it does not directly inspect a screenshot. Image and video input require appropriate model and tool-host support. The [capture contract](capture-and-observation.md) defines truthful media delivery and coordinate provenance.

## 2. Five independent capability axes

Report these separately for each operation:

| Axis | What the driver establishes | Example failure |
|---|---|---|
| Implementation support | The OS/API and installed adapter implement the operation and required routing; retain each sub-reason | API newer than the OS, or adapter lacks exact-window routing |
| Permission/session readiness | The executor has the necessary privacy grants and a usable target session | AX permission absent, target window closed, session unavailable |
| Qualification evidence | The specific app/version/state/route has been tested with retained evidence | Framework supports AX, but this app's editor has never passed a live test |
| Model/host media support | The client can deliver evidence in a form the model can consume | Clip exists locally but the host cannot attach video |
| `host_policy` | The active execution environment permits this target and operation | Host explicitly denies interaction with the application |

Use `host_policy: permitted | denied | unknown`, with scope and provenance. A permission grant from macOS does not override a tool-host restriction. A host-policy denial is not a reason to route the same denied action through another CLI, a script, an alternate browser path or a different helper. Return the restriction and stop that action. A policy-permitted route still needs the other axes to pass.

Availability is not authorization. A user requesting an app workflow may authorize ordinary navigation and drafting within that task; deciding to send a message, execute a terminal command, purchase, publish or delete still depends on the actual task scope. A profile should describe those boundaries without inserting unnecessary approval steps into actions already authorized.

## 3. Application-family coverage matrix

This table describes **candidate routes and expected qualification work**, not a measured ranking or a claim about every app in a family. The [interaction chapter](interaction-and-backends.md) defines shared routing and evidence requirements; the [browser chapter](browser-control.md) covers session attachment. The [Codex composer case study](codex-composer-case-study.md) applies the model to preparing a prompt and pressing Send.

| Surface family | First routes to investigate | Typical gaps to qualify | Practical support statement |
|---|---|---|---|
| Standard AppKit UI | Native AX roles, actions, attributes; app scripting where supplied | Custom views, transient sheets, hidden or disabled controls | Strong API foundation; inspect the actual element |
| SwiftUI UI | AX hierarchy and semantic actions | Combined/ignored children, synthesized elements, dynamic identity | The AX tree is the intended semantic presentation, not the SwiftUI source tree |
| Electron/Chromium desktop UI | Native AX; framework accessibility readiness; qualified keyboard/pointer input | Tree activation, web editor semantics, renderer changes, virtualized lists | Framework support makes a route plausible; it does not qualify the app |
| Embedded WKWebView or hybrid UI | Native app shell AX plus exposed web content | Separate native/web focus, web content filtering, custom editor behavior | A web view is not automatically an externally attachable browser session |
| Qt Widgets / Qt Quick | Cocoa AX bridge; supported Qt accessibility interfaces and QML actions | Custom items without metadata, role/action mismatches | Standard and custom controls can expose semantics; actual implementation decides coverage |
| Java Swing | macOS accessibility bridge to Java Accessible objects | Bundled JVM differences, custom controls, complex tables/trees | Qualify runtime and component together |
| Browser chrome and web pages | Desktop AX for browser UI; authorized DOM/browser adapter for page content | Different tab/session authority, frames, contenteditable and canvas | Browser shell and page automation are separate capabilities |
| Graphics, CAD, games and other custom canvases | App APIs/commands when exposed; otherwise fresh pixels plus bounded input | Sparse AX, relative input, drag modes, zoom, latency, continuous motion | A visual workflow may work without semantic access; no universal interaction guarantee |
| Remote desktop / VM viewer | Viewer controls locally; authorized remote driver or framebuffer input remotely | Two coordinate systems, network lag, captured shortcuts, separate host identity | Controlling the viewer does not expose the remote OS's AX tree or telemetry |
| Secure or protected controls | Only mechanisms explicitly supported for that target | Unreadable values, authentication requirements, policy restrictions | Report unavailable or human-required behavior; do not claim a bypass |

The source basis for the family distinctions follows. UI rendering technology is useful diagnostic context; it must not become an app allowlist or an excuse to skip observation.

## 4. What toolkit documentation and implementations establish

### AppKit and SwiftUI

Apple documents built-in accessibility for standard AppKit controls. Custom elements need suitable accessibility information and actions; even drawing that is not represented by an `NSView` can be exposed using accessibility elements. Therefore “custom drawn” is a reason to inspect coverage, not an automatic conclusion that AX is impossible. [AppKit accessibility](https://developer.apple.com/documentation/appkit/accessibility-for-appkit), [custom controls](https://developer.apple.com/documentation/appkit/custom-controls).

SwiftUI allows child accessibility elements to be combined into a parent. A driver may therefore see one coherent semantic element where a screenshot contains several visual components. Do not require a one-to-one correspondence among SwiftUI views, AX nodes and visible rectangles. [SwiftUI child combination](https://developer.apple.com/documentation/swiftui/accessibilitychildbehavior/combine).

### Electron and Chromium

Electron documents automatic accessibility activation in the presence of assistive technology, an app-side API to expose Chromium's tree, and a macOS `AXManualAccessibility` attribute for third-party assistive tools. Its application API also warns that tree rendering can affect performance. This is framework documentation, not an Apple-defined attribute that every application supports. [Electron accessibility guide](https://www.electronjs.org/docs/latest/tutorial/accessibility), [Electron app API](https://www.electronjs.org/docs/latest/api/app#appsetaccessibilitysupportenabledenabled-macos-windows).

The inspected Electron source explicitly advertises and handles `AXManualAccessibility`; it also handles an enhanced-UI attribute. A future adapter should use only a separately identified, qualified framework route when needed, verify its result, and respect host policy. Do not set undocumented attributes indiscriminately across apps or interpret a sparse initial tree as final proof of no controls. [Pinned Electron implementation](https://github.com/electron/electron/blob/d1e8dad9110845a2b62fc672ecd84a8b0d54e994/shell/browser/mac/electron_application.mm).

### WebKit and embedded web content

The inspected WebKit macOS wrapper exposes actions based on its backing accessibility object. It dispatches press work asynchronously and maps value writes into that object's setters. Thus a bridge call and a completed application operation are distinct events. Native AX can reach web semantics, but it does not thereby grant DOM execution or an authenticated browser automation endpoint. [Pinned WebKit wrapper](https://github.com/WebKit/WebKit/blob/73aa6c89e2cb77c46184a81aec944e4ab99d114d/Source/WebCore/accessibility/mac/WebAccessibilityObjectWrapperMac.mm).

### Qt

Qt documents its platform accessibility integration, ready-made controls and metadata for custom components. Qt Quick's `Accessible` properties and action handlers let developers expose names, roles and interactions. The driver must inspect those exported results rather than infer actionable children from a painted item. [Qt accessibility](https://doc.qt.io/qt-6/accessible.html), [Qt Quick accessibility](https://doc.qt.io/qt-6/accessible-qtquick.html).

The inspected Cocoa bridge conditions `AXValue` writability on the available text/value interfaces and component state. It translates supported Qt actions into native accessibility actions. This is concrete evidence that attributes and actions depend on the component, not simply the process being a Qt app. [Pinned Qt bridge](https://github.com/qt/qtbase/blob/580c68c21e0c2cfa4af642abf6f6fc749baaf87b/src/plugins/platforms/cocoa/qcocoaaccessibilityelement.mm).

### Java Swing

Java's `Accessible` interface supplies an accessible context. Oracle's Swing tutorial explains that standard components generally implement accessibility, while a custom direct `JComponent` subclass requires explicit support; the tutorial is older conceptual guidance, not a certification of a current bundled JVM. [Java 26 interface](https://docs.oracle.com/en/java/javase/26/docs/api/java.desktop/javax/accessibility/Accessible.html), [Swing guidance](https://docs.oracle.com/javase/tutorial/uiswing/misc/access.html).

Current inspected OpenJDK macOS source connects native accessibility actions to Java accessible actions and filters action selectors according to what an element supplies. Record the app's actual Java distribution/version where discoverable. Do not substitute Windows Java Access Bridge instructions for a macOS implementation. [Pinned OpenJDK bridge](https://github.com/openjdk/jdk/blob/1587398892ce98284c9c994b14696a96cd43e1ed/src/java.desktop/macosx/native/libawt_lwawt/awt/a11y/CommonComponentAccessibility.m).

### Games, canvases and remote desktops

Pointer semantics can change by mode. SDL, for example, documents relative mouse mode, which hides/constrains the cursor and reports relative motion. A generic absolute click routine does not establish that a game camera or captured-pointer canvas will behave as intended. Treat relative motion, sustained input and drag gestures as separately qualified operations. [SDL relative mouse mode](https://wiki.libsdl.org/SDL3/SDL_SetWindowRelativeMouseMode).

RFB/VNC communicates framebuffer updates and keyboard/pointer input. It does not itself provide the remote app's AX hierarchy or process counters. A remote helper, if separately authorized and connected, can provide those with a different `host_id`. Otherwise the driver must reason from the viewer's pixels and transport limitations. [RFC 6143](https://www.rfc-editor.org/rfc/rfc6143).

## 5. Runtime discovery and minimum capability sets

A reusable workflow should discover the app in this order:

1. Resolve the authorized host and GUI session; query host policy before inspecting a restricted target.
2. Resolve bundle identity, process generation and candidate windows. Preserve ambiguity; app-name matching alone is insufficient.
3. Establish the requested surface: document, composer, dialog, browser tab, native panel or remote viewport.
4. Read a bounded AX subtree and, where permitted and useful, a recent screenshot. Record missing/truncated evidence.
5. Discover the target's role, label/identifier, supported actions, enabled state, value/selection access and geometry. Separately establish focus and pointer hittability when the route needs them.
6. Select a route that satisfies the operation's minimum capabilities and foreground constraints.
7. Perform the authorized action, then verify the relevant result. Save a qualification record only for what was demonstrated.

A process being alive is not application readiness. A window being visible is not editor readiness. A readable value is not a writable value. A DOM locator is not authority to operate another tab. A successful event dispatch is not a completed workflow.

| Desired operation | Minimum evidence/capabilities |
|---|---|
| Read a status label | Authorized target plus supported value/text read, or delivered image/OCR evidence with limitations |
| Press a button semantically | Unique current element, enabled state, advertised action and observable postcondition |
| Replace ordinary field text | Unique editable element, qualified write route, target identity and readback |
| Insert at current selection | Editor focus plus known caret/selection or explicit replacement semantics; qualified text-input route |
| Scroll a list | Correct scroll container or confirmed pointer/focus route; content movement and end detection |
| Use a canvas control | Fresh image and pixel-to-point mapping, known input mode, foreground/hittability where required, visual postcondition |
| Observe CPU/memory | Process identity and permitted telemetry collector; UI control permission is not required merely by analogy |
| Submit/send/execute | Verified prepared state, task authorization for the consequence, supported submit route and outcome verification |

This prevents a large fallback ladder from becoming uncontrolled trial-and-error. If no route meets the minimum set, return the missing capability. Technical unsupported behavior can justify a qualified fallback within scope; a host-policy denial cannot.

## 6. Text entry requires an editor-specific contract

The API should keep `set_value`, `replace_selection`, `insert_text`, `paste`, `key_press` and `submit` distinct. A command named “type” does not tell a caller which of those it implements. The [interaction chapter](interaction-and-backends.md) defines their different effects.

| Editor/control type | Route to qualify first | Required checks |
|---|---|---|
| Native single-line field | Settable AX value or normal focused text input | Exact readback; formatter/validation behavior; no accidental Return |
| Native multi-line document | App document API where suitable, otherwise qualified selection/insertion | Existing content preservation, caret/selection, paragraph behavior |
| HTML input/textarea | Authorized browser locator fill, or exposed native editor route | Correct page/frame, editable/enabled state, application update |
| Contenteditable/rich composer | Editor-aware browser operation when authorized, or focused native input | Structured editor state, multiline behavior, attachments/mentions and submit state |
| Code editor or terminal surface | Editor-specific route or focused input with explicitly chosen key semantics | Auto-pairs/indentation, selection, shell execution boundary |
| Secure text field | Supported permitted input route without expecting readable secret text | Correct target and non-sensitive result evidence; never claim full value readback |

Playwright's locator `fill` supports inputs, textareas and contenteditable elements, performs actionability checks, focuses the target and triggers input behavior. Its fine-grained keyboard operation is a different route. This demonstrates why an authorized DOM adapter can offer useful semantics; it does not mean arbitrary HTML can be changed safely with `innerHTML`. [Playwright locator documentation](https://playwright.dev/docs/api/class-locator#locator-fill).

For controlled editors, framework state matters as well as visible text. React documents that controlled input values are governed by state and that the change handler must update it. Consequently, a driver must qualify whether its chosen route updates the actual application model, not just a displayed string. This is an engineering inference from controlled-input behavior, not a claim that all AX writes fail in React. [React input documentation](https://react.dev/reference/react-dom/components/input).

Use the following composer procedure for any app, including a chat application, without assuming its renderer:

1. Identify the intended window and editor from fresh evidence, including placeholder/label/context where supplied.
2. Read the existing draft or report that it is unreadable. Do not overwrite unrelated content just to test typing.
3. Establish whether the task requests replacement, insertion or an additional message. Choose the route accordingly.
4. Enter the requested content through a qualified route. Do not append Return as an implicit convenience.
5. Verify text, relevant editor state and target identity again. Include images when semantic evidence is incomplete.
6. Treat Send/Submit/Run as a separate consequence. When authorized, discover its actual action or shortcut and verify the resulting state.

Enter might submit, insert a newline, accept a suggestion or complete IME composition. Clipboard paste can carry formatting or trigger editor transformations. Text becoming visible is not proof it was submitted; a cleared editor alone is not definitive delivery evidence. Profile these behaviors instead of hardcoding them across chat apps.

## 7. App profiles: reusable knowledge without brittle coordinates

An app profile should capture versioned discoveries and recipes while preserving runtime validation. It should contain:

- application identity and qualified versions/builds, backend/OS versions and route;
- named surfaces and semantic selector strategies, with localization handling;
- required capabilities and allowed delivery modes;
- readiness predicates, target-uniqueness constraints and observed editor behavior;
- postconditions, timeout/unknown-outcome handling and task consequence categories;
- qualification artifacts, date and known gaps.

Avoid permanent screen coordinates, array indexes into a changing AX tree, unverified button labels, or a single “supports automation” boolean. Store IDs only with their actual scope and lifetime. Re-discover after app updates, process replacement, navigation or changes relevant to the target.

Illustrative proposed profile fragment; it is synthetic and does not qualify a real app:

```json
{
  "schema": "macos.driver.app_profile",
  "schema_version": 1,
  "profile_id": "example-composer",
  "application": {"bundle_id": "com.example.DriverFixture"},
  "qualification": {
    "status": "unqualified",
    "app_versions": [],
    "evidence_artifact_ids": []
  },
  "surfaces": {
    "composer": {
      "required_capabilities": ["observe.ax", "interaction.keyboard"],
      "selector_strategy": "discover_unique_editor_within_resolved_window",
      "text_semantics": "insert_at_verified_selection",
      "submit_is_separate": true,
      "host_policy_required": "permitted"
    }
  }
}
```

Three useful initial recipes are: an ordinary native form (AX read/write/press), a rich composer (editor focus, draft preservation, input and separate submission), and a custom canvas (fresh image, explicit transform, bounded input and visual verification). Each uses the same observation/action/result contract; the profile supplies the surface-specific knowledge.

## 8. Internals and qualification boundaries

An app profile may map its UI process to helper/renderer processes for telemetry, but a bundle name does not prove ownership of every process. Use discovered identities and state attribution uncertainty. Reading CPU, memory, I/O or a sampled stack does not reveal arbitrary application objects, private document models or source-level view trees. These are distinct diagnostic capabilities, described in [system observability](system-observability.md).

Qualify individual operations using a controlled app or authorized real workflow: discover, read, focus, enter a draft, preserve selection, press, scroll, handle a dialog and verify outcomes. Include localization, a changed window size, renderer restart, virtualized content, keyboard layout/IME, stale references and an explicit policy denial. Capture both successful and unsupported results. A safe fixture test cannot certify every real app, but it can verify that the driver handles uncertainty correctly.

This chapter's primary-source evidence is preserved under [app coverage research](../../.research/macos-driver-app-coverage-2026-09-27/apps/). `sources.json` records documentation retrievals including unsuccessful URL attempts; `github-manifest.json` pins Electron, Qt, OpenJDK and WebKit source. Those revisions are upstream source observations, not evidence that installed apps contain those exact versions. No live operation qualification is claimed here.
