# Browser control: existing tabs, automation sessions and native UI

Research/design date: 2026-09-27; implementation status updated 2026-09-28. This document remains design guidance. A pinned Playwright Core 1.63/CDP route is now implemented for explicit loopback endpoints and allowlisted tab IDs; it does not attach to an unconfigured profile. See [Phase 7 implementation plan](phase-7-implementation-plan.md) for tested limits and remaining work. The original research did not inspect or configure a daily browser profile.

**A browser needs two coordinated control paths:** a page-aware adapter for web content and the macOS adapter for browser chrome and native dialogs. Existing authenticated tabs, newly launched automation browsers, and isolated test contexts are different targets. Selecting one must never silently substitute for another.

## 1. Choose the target and the permitted route

Record whether the task concerns an existing tab, a new ordinary tab, or a new isolated test. Preserve the browser, profile, session, tab and current document. Matching a URL alone is insufficient: two tabs may have the same URL but different drafts, accounts, navigation histories or modal state.

| Intended target | Candidate route | Boundary |
|---|---|---|
| Existing Chrome/Edge tab with a permitted host browser connection | Reuse that connection | Preserve its approved tab scope and host rules |
| Existing Chrome 144+ session, after explicit setup | Chrome DevTools MCP consent-based connection | Browser permission flow; potentially broad profile/window access |
| Existing Chrome/Edge/Chromium tab, after extension setup | Official Playwright extension | Selected profile and client-owned tab group |
| Existing Chromium browser already exposing an authorized CDP endpoint | CDP or Playwright `connectOverCDP` | Lower-fidelity attachment; endpoint/target version qualification |
| New reproducible cross-browser test | Playwright-owned browser or WebDriver | Does not inherit the user's current tab/session |
| Safari ordinary tab | Existing permitted host route or macOS AX/visual interaction | Safari WebDriver does not attach to ordinary tabs |
| Firefox configured for automation | WebDriver BiDi/geckodriver or qualified existing host route | Not Chromium CDP; remote-agent startup is separate setup |
| Omnibox, toolbar, menu, OS file sheet | Native macOS AX and explicit pointer/keyboard route | Page DOM is not the native browser interface |

Negotiate five independent axes: implementation `support`, current `readiness`, `qualification`, `model_consumption`, and `host_policy` (`permitted`, `denied`, or `unknown`). A reachable debugging endpoint does not imply that this host permits using it. A host policy denial is a stop for that target/action, not a reason to reach the same surface through CDP, shell, another browser or screen scraping. Missing technical capability can justify another *permitted* route; policy denial cannot.

## 2. Chrome: distinguish the two remote-debugging mechanisms

Chrome 136 changed the traditional `--remote-debugging-port` and `--remote-debugging-pipe` switches: they are not honored against the default Chrome data directory; the documented developer path uses a separate `--user-data-dir`. Chrome for Testing is the recommended automation distribution for that scenario. This restriction does not mean all existing-profile connection mechanisms are unavailable. [Chrome 136 changes](https://developer.chrome.com/blog/remote-debugging-port).

Chrome 144 introduced a separate consent-based connection flow used by Chrome DevTools MCP. After remote debugging is enabled through `chrome://inspect/#remote-debugging`, `--autoConnect` can request access to an already running session. Chrome presents a permission dialog for the connection and displays a control banner. The user must start Chrome; this is not an automatic profile-copy or relaunch workflow. [Google's existing-session announcement](https://developer.chrome.com/blog/chrome-devtools-mcp-debug-your-browser-session).

The inspected server documentation says automatic connection selects the default active profile as determined by Chrome and can reach all open windows for that profile. The driver must narrow that access to the authorized target and report the connected profile; an existing authenticated session is valuable precisely because it contains real user state. Do not infer narrow authority from a broad protocol connection. [Pinned connection documentation](https://github.com/ChromeDevTools/chrome-devtools-mcp/blob/ae0aaef884c41445d83f86f099ef211f4584b791/docs/advanced-usage.md).

For a known existing endpoint, `--browser-url`/`--ws-endpoint` represent manual attachment alternatives. These are not interchangeable proofs of readiness with the browser-mediated auto-connect flow. Inspect the selected transport's handshake rather than assuming an HTTP port response establishes the same session. Exact flags, browser version and tool categories remain versioned capabilities. [Pinned configuration](https://github.com/ChromeDevTools/chrome-devtools-mcp/blob/ae0aaef884c41445d83f86f099ef211f4584b791/docs/configuration.md).

Do not automatically close/relaunch the daily browser, remove profile locks, clone profile directories/cookies, enable debugging, change enterprise policy or install an extension to make attachment work. Complete a reviewable setup plan when those changes are needed; ordinary use of an already permitted connection should continue without redundant setup prompts.

## 3. Playwright: four modes with different ownership

These are separate capabilities:

- `connect()` attaches to a browser exposed by a Playwright server, with compatible Playwright versions.
- `connectOverCDP()` attaches to Chromium through CDP; Playwright explicitly calls this lower fidelity than its native protocol.
- `launchPersistentContext()` launches a browser using a chosen persistent directory; it does not attach to a running browser. The directory cannot be shared by concurrent browser instances, and automating Chrome's default user profile this way is unsupported.
- A newly created isolated browser context provides its own session state; it is not the user's open logged-in tab.

Current documentation also introduces `connectOverCDP({noDefaults:true})` in v1.60 to avoid selected default-context overrides such as focus/media/download behavior. Version-gate this option; do not assume it exists in installed builds or makes attachment side-effect-free. [Pinned BrowserType API](https://github.com/microsoft/playwright/blob/b9a34ac7783a1b6c2e1dfff0c08ac744c048fa59/docs/src/api/class-browsertype.md).

The official Playwright extension supplies an existing-browser route for Chrome, Edge and Chromium. The user selects the tab connection; current documentation assigns each client its own tab group, with a tab belonging to one client at a time. Profile selection can be explicit instead of using the last-used profile. Connection approval and a profile-specific authentication token are documented alternatives; tokens belong in the host credential mechanism, never artifacts or model-visible logs. [Pinned extension documentation](https://github.com/microsoft/playwright/blob/b9a34ac7783a1b6c2e1dfff0c08ac744c048fa59/packages/extension/README.md).

A browser adapter must state whether it *owns* the process/context or merely *borrows* it. Closing an owned test browser and disconnecting from an existing user browser are different cleanup operations. Reconnection must rediscover the approved tab and invalidate old refs without navigating/reloading just to repair a stale automation handle; a draft can be lost by such a “repair.” Current Playwright MCP documentation distinguishes attached sessions from launched browsers in its idle/disconnect behavior. [Pinned MCP lifecycle](https://github.com/microsoft/playwright/blob/b9a34ac7783a1b6c2e1dfff0c08ac744c048fa59/docs/src/getting-started-mcp.md).

## 4. Edge, Safari and Firefox

### Edge

Microsoft documents DevTools Protocol compatibility with Chromium and page discovery through protocol endpoints. Its older examples use Windows executable syntax; do not paste `msedge.exe` instructions into a macOS driver. [Edge protocol documentation](https://learn.microsoft.com/en-us/microsoft-edge/devtools/protocol/).

Current Microsoft documentation also describes Chrome DevTools MCP with Edge, including macOS configurations and an existing-instance remote-debugging flow through `edge://inspect`. Qualify the actual Edge build and policy; do not automatically transfer every Chrome version rule to Edge. The official Playwright extension is another existing-tab candidate. [Edge agent integration](https://learn.microsoft.com/en-us/microsoft-edge/web-platform/devtools-mcp-server), [Edge remote-debugging policy](https://learn.microsoft.com/en-us/deployedge/microsoft-edge-policies/remotedebuggingallowed).

### Safari

Apple's Safari WebDriver confines tests to isolated automation windows and their session data. It uses an interaction-blocking glass pane, and interruption severs the test connection. It is suitable for website tests, not an implicit route into the user's already-open authenticated Safari tab. [Apple WebDriver documentation](https://developer.apple.com/documentation/safari-developer-tools/webdriver).

Safari 27+ adds an Apple MCP server via `safaridriver --mcp`, after enabling the documented external-agent/automation setting. The article describes opening an agent-controlled window and tools for page content, screenshots, interactions, dialogs and network/console inspection. It does not establish unrestricted attachment to arbitrary preexisting ordinary tabs; treat that as unproven. The earlier local research observed Safari/safaridriver 26.5 on this macOS 26.5.1 host, so the 27+ route is not a present host capability. Check the browser binary separately from OS/SDK versions. [Apple Safari MCP documentation](https://developer.apple.com/documentation/safari-developer-tools/connecting-an-ai-agent-to-safari).

Playwright's WebKit build should likewise be described as its tested WebKit automation environment, not “controlling installed Safari.” [Playwright browser support](https://playwright.dev/docs/browsers).

### Firefox

Firefox's current remote protocols are Marionette and WebDriver BiDi. Mozilla documents the end of CDP support and removal of the old protocol-selection preference in Firefox 141. A Chromium-only `connectOverCDP` adapter must not advertise Firefox support. [Firefox protocols](https://firefox-source-docs.mozilla.org/remote/), [Firefox preferences](https://firefox-source-docs.mozilla.org/remote/Prefs.html).

Mozilla's Remote Agent is started through a command-line flag, binds locally, and exposes powerful session capabilities. Its default page scope differs from explicit system-access mode, which can reach browser-internal Gecko facilities. Ordinary page automation must not automatically enable that broader mode. An unconfigured daily Firefox instance is not attachable merely because the process exists; preserve native AX/visual fallback only where permitted. [Mozilla Remote Agent security model](https://firefox-source-docs.mozilla.org/remote/Security.html).

WebDriver BiDi defines browser contexts, scripts/realms, navigation, input and event streams, but a standards entry does not prove every browser/version implements a command. Probe and qualify the actual endpoint. [Pinned BiDi specification](https://github.com/w3c/webdriver-bidi/blob/318aec70256ca812c1db801665a2b8291691bf31/index.bs).

## 5. Page content is only one layer of a browser

Use DOM/role/label locators for page controls when a permitted page adapter exists. Use macOS AX for browser toolbar/search/tab-strip controls, menus and native sheets. Combine them through an explicit handoff recording the browser process, native window, tab and current page; never translate a DOM ref into a native AX ref by label alone.

Page screenshots typically describe web content. Desktop/window capture describes what the user actually sees, including browser chrome, native overlays and other windows. Full-page screenshots can include content outside the live viewport. Browser protocol mouse coordinates usually concern a page viewport in CSS pixels; macOS pointer coordinates use the driver's `desktop_points_top_left` convention. Device-pixel ratio alone cannot account for toolbar offsets, zoom, crops or window movement. Reuse the [capture transform contract](capture-and-observation.md).

A custom extension is another possible adapter, but its permissions and limitations must be explicit. Chrome's debugger API exposes a restricted set of CDP domains and targets; script injection has its own extension permission/host-access rules. These are not blanket authority over every browser surface. Prefer maintained existing adapters over constructing a privileged all-tabs extension without a measured requirement. [Chrome debugger API](https://developer.chrome.com/docs/extensions/reference/api/debugger), [Chrome scripting API](https://developer.chrome.com/docs/extensions/reference/api/scripting).

## 6. Robust DOM actions

| Surface/problem | Driver behavior |
|---|---|
| Repeated “Send” buttons | Scope to the selected conversation/composer; require exactly one enabled match |
| Detached/reactive component | Re-resolve a scoped locator against the current document; never reuse a stale node blindly |
| Iframe | Bind frame identity/origin and use the frame adapter; do not assume top-level selectors cross frames |
| Shadow DOM | Use supported locators for open roots; report closed-root limitations; do not claim XPath pierces roots |
| Canvas/WebGL/PDF/plugin surface | Use available semantics, otherwise a qualified fresh visual route with explicit limits |
| Custom editor | Discover textbox/contenteditable role and input behavior; verify rendered draft and app state |
| Overlay/animation | Wait for meaningful actionability and hitability; do not routinely use force-click |
| Virtualized list | Scroll the identified container and rediscover nodes, with bounded progress checks |

Playwright locators re-resolve before actions, apply strictness to single-element operations, and support open shadow roots with documented exceptions. Its actionability checks cover properties such as visibility, stability, event reception and enablement; a completed click still does not prove business success. [Pinned locators](https://github.com/microsoft/playwright/blob/b9a34ac7783a1b6c2e1dfff0c08ac744c048fa59/docs/src/locators.md), [actionability](https://github.com/microsoft/playwright/blob/b9a34ac7783a1b6c2e1dfff0c08ac744c048fa59/docs/src/actionability.md), [frames](https://github.com/microsoft/playwright/blob/b9a34ac7783a1b6c2e1dfff0c08ac744c048fa59/docs/src/frames.md).

For text, distinguish replacement, insertion and keystrokes. Playwright `fill` focuses and emits an input event for input/textarea/contenteditable targets; sequential key entry serves different behaviors. Setting `innerHTML`, a DOM property or AXValue is not an equivalent shortcut for a rich editor's application model. Direct protocol text insertion also differs from physical key events. Verify the actual draft before considering submission. [Pinned input methods](https://github.com/microsoft/playwright/blob/b9a34ac7783a1b6c2e1dfff0c08ac744c048fa59/docs/src/input.md), [pinned CDP Input domain](https://github.com/ChromeDevTools/devtools-protocol/blob/dc2ddf3690352462cfd4fb408e6452e2f968ec49/json/browser_protocol.json).

JavaScript dialogs, browser permission prompts and native file sheets require distinct handling. Register a JS dialog handler before the triggering action and record accept/dismiss explicitly; Playwright's default dismissal can otherwise change the workflow. Use supported file-input/filechooser APIs for authorized uploads, checking which host owns the path. A native dialog handoff is needed when the workflow specifically requires the OS picker or the page adapter lacks support. Uploading a file is a separate consequential step from discovering its path. [Playwright dialogs](https://playwright.dev/docs/dialogs), [file input support](https://github.com/microsoft/playwright/blob/b9a34ac7783a1b6c2e1dfff0c08ac744c048fa59/docs/src/input.md).

Authentication, CAPTCHA, anti-automation controls and physical-presence prompts are readiness boundaries, not reasons to spoof browser identity or bypass a site's challenge. Preserve the current page, report the concrete intervention required, and resume from fresh evidence when resolved. Do not export cookies or replay hidden service requests simply to imitate a successful UI action.

## 7. Browser identity extension to the shared contract

The following **proposed**, illustrative fragment extends the [shared contract](architecture-and-contract.md). IDs are synthetic and minted/validated by an adapter; raw remote-debugging endpoints and credentials stay outside model-visible receipts.

```json
{
  "schema": "macos.driver.browser_target",
  "schema_version": 1,
  "session_id": "session-17",
  "browser": {
    "connection_id": "browser-connection-3",
    "connection_generation": 4,
    "profile_id": "profile-opaque",
    "ownership": "borrowed",
    "transport": "extension",
    "host_policy": "permitted"
  },
  "target": {
    "tab_id": "tab-8",
    "page_target_id": "page-target-14",
    "frame_id": "frame-1",
    "document_generation": 12,
    "realm_id": "realm-6",
    "expected_origin": "https://example.test",
    "application_context_id": "conversation-opaque"
  },
  "snapshot_id": "browser-snapshot-42",
  "ref": "element-9"
}
```

Tab identity, renderer/page target, frame, document and JavaScript realm have different lifetimes. CDP explicitly invalidates DOM node IDs on `documentUpdated`; a navigation associates a frame with a new loader. Same-document navigation is separately reported. Keep these native events and map them to driver generations instead of treating a stable tab or URL as a stable DOM. Chrome extensions additionally expose a document identity distinct from frame identity. [Pinned CDP lifecycle events](https://github.com/ChromeDevTools/devtools-protocol/blob/dc2ddf3690352462cfd4fb408e6452e2f968ec49/json/browser_protocol.json), [Chrome navigation identity](https://developer.chrome.com/docs/extensions/reference/api/webNavigation).

Before mutation, validate the connection/session, approved tab scope, document generation, frame/origin and relevant application context. On popup, renderer crash, reload, cross-origin navigation, BFCache restoration or reconnect, invalidate affected refs and inspect again. An SPA may switch conversations without replacing the document; preserve its application-context predicate as an additional guard. A tab index is presentation order, not an enduring identity.

Expose bounded DOM/AX snapshots, page screenshots, selected console/network evidence and native-window references with their actual timestamps. Network bodies, cookies and full DOM exports are not necessary for every task. Capability existence does not authorize indiscriminate collection.

## 8. A composer and Send: one submission attempt with evidence

This is a generic chat/composer workflow for a permitted browser target. It does not assert that any particular installed application's controls were inspected or that the current host permits controlling them.

1. **Observe:** establish the exact tab, account/conversation context, document/frame, editable composer, current draft, send control and generation state.
2. **Prepare:** enter the user-authorized text through the editor's supported method. Preserve a preexisting draft unless replacement is part of the request. Do not attach files or change recipient/context implicitly.
3. **Verify draft:** check the rendered/editor value, intended attachments and enabled Send state. Treat Enter/newline settings as discovered behavior, not a universal shortcut.
4. **Submit once:** journal the request and baseline message state; revalidate context; choose either the Send action or the documented keyboard submission. Never send both as fallback.
5. **Reconcile:** observe a new operation-specific message/receipt and its pending/accepted/failed status. A cleared composer or disabled button alone is insufficient to establish server acceptance.

If click/type returns after a timeout, the page may already have sent the request. Do not repeat submission through native input, another backend, reload, or a second tab. Inspect the conversation and available application receipt first. If there is no unambiguous confirmation, report `outcome_unknown` and the last evidence.

The driver can deduplicate its own request IDs and aim for at-most-one submission dispatch per request. It cannot guarantee exactly-once message delivery across arbitrary web applications, network retries and server behavior without an application-supported idempotency/receipt contract. Distinguish `dispatch`, `observed_effect`, and `application_acceptance`; do not invent an internal API to obtain stronger guarantees.

## 9. Practical integration and release gates

The first browser integration should reuse one already permitted host connection or one explicitly configured adapter. Offer page discovery, scoped observation, fill/press/click/scroll, dialog handling, bounded waits and artifact delivery behind the same owned JSON interface as native control. Keep evaluation/debugging/network mutation optional; ordinary UI control should not require arbitrary generated JavaScript.

Upstream configuration examples use `@latest`; distribution should pin a tested package/version and runtime. Read actual tool schemas after connection. For example, the inspected Chrome DevTools MCP tool reference requires an explicit `pageId` on its click/fill operations; older snippets relying on an implicit selected page are unsafe to assume. [Pinned tool reference](https://github.com/ChromeDevTools/chrome-devtools-mcp/blob/ae0aaef884c41445d83f86f099ef211f4584b791/docs/tool-reference.md).

Qualification must cover duplicate-URL tabs, multiple profiles, wrong-tab refusals, document/renderer replacement, iframe origins, open/closed shadow roots, contenteditable/IME, upload/dialogs, native chrome handoff, background tabs, consent revocation, policy denial, and uncertain submission without replay. Test browser attachment's overhead and behavioral changes separately from action latency. The current Chrome DevTools MCP troubleshooting guide documents a version-sensitive risk of loading frozen/unloaded tabs on older versions; attachment itself belongs in qualification. [Pinned troubleshooting](https://github.com/ChromeDevTools/chrome-devtools-mcp/blob/ae0aaef884c41445d83f86f099ef211f4584b791/docs/troubleshooting.md).

Use a source-owned web fixture with an independent server receipt for submissions. Inject disconnects after server commit but before client acknowledgment; verify that the controller reconciles instead of clicking again. Run the same workflow through text-only and image-capable model hosts. Browser DOM inspection does not establish pixel inspection; page screenshots do not establish that browser chrome/native dialogs were captured.

## 10. Evidence and limits

Source snapshots, retrieval timestamps, byte counts and SHA-256 hashes for official pages are saved in [browser research evidence](../../.research/macos-driver-app-coverage-2026-09-27/browser/). Repository manifests distinguish successful reads from missing paths. These local research caches may be absent from published checkouts; the direct pinned links above remain the source references.

| Repository | Inspected revision |
|---|---|
| `microsoft/playwright` | `b9a34ac7783a1b6c2e1dfff0c08ac744c048fa59` |
| `microsoft/playwright-mcp` | `e87bb897e15a6f2af402afb0f10b45eced9e1f9b` |
| `ChromeDevTools/chrome-devtools-mcp` | `ae0aaef884c41445d83f86f099ef211f4584b791` |
| `ChromeDevTools/devtools-protocol` | `dc2ddf3690352462cfd4fb408e6452e2f968ec49` |
| `w3c/webdriver-bidi` | `318aec70256ca812c1db801665a2b8291691bf31` |

Source HEAD, a published package, an installed browser and a connected helper may differ. This review establishes documented routes and implementation constraints, not live support for every browser/app or permission to control a target denied by the host.
