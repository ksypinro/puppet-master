# Chromium adapter

Install with `npm ci --prefix runtime/macos-driver/browser`; build the Swift package before use. Node owns a persistent Playwright Core 1.63.0 connection; Swift validates requests, owns the mutation lease, journals intent/dispatch/outcome and verifies the Unix socket peer UID. All requests use the strict public schema at `../Schemas/macos-driver.schema.json`.

## Connection and ownership

`browser.session.open` requires `endpoint` (explicit loopback HTTP or WebSocket URL) and `target_ids` (explicit CDP page IDs). Select one with `browser.tabs.select`. Selection does not activate it. `browser.tabs.activate` requires `allow_foreground: true` and an `idempotency_key`. Attaching never discovers endpoints, picks a first tab or targets by URL alone. Close disconnects; it does not close borrowed pages or browsers. `browser.launch` instead starts a Chrome that the driver owns; there every tab joins the session, downloads are captured, and close ends the browser. One session is open at a time. Daily-profile consent/extension access and Safari are separate, unsupported routes.

## Operations

| Family | Public operations and constraints |
| --- | --- |
| Core browsing | `browser.launch`, `browser.sites.allow`, `browser.snapshot`, `browser.text`, `browser.screenshot`, `browser.navigate`, `browser.tabs.create/close`, `browser.pointer`, `browser.keys`, `browser.fill`. See [core browsing](../../../skills/macos-driver/references/core-browsing.md) for use and the section below for design. |
| Observation | `browser.tabs.list/select`, `browser.frames.list`, `browser.observe`; optional explicit `frame_id`, opt-in values; password values always suppressed. |
| DOM action | `browser.action`: `fill`, `click`, `scroll`, `select`; fresh ref, explicit idempotency key, bounded preflight. Pointer clicks hit-test the node and every ancestor frame. Transformed/covered ancestors fail closed. |
| Wait | `browser.wait`: ref, `visible`/`enabled`/`value_equals`, timeout ≤5000ms. `browser.cancel` cancels only the named read-only wait. |
| Dialog | `browser.dialog.list/handle`; pending alert/confirm/prompt, explicit accept/dismiss, optional prompt text. An unresolved submit permits only its own dialog decision. |
| Popup | `browser.popups.list/authorize`; child metadata first, explicit opener/target authorization before inspection. |
| Upload | `browser.files.upload`: file-input ref, private `source_root`, absolute `path`, expected `sha256`, idempotency key. No symlinks; regular file ≤10MiB. |
| Download | `browser.downloads.list/save`; completed scoped download, private destination root and exclusive output path. Receipt includes hash, size, origin target/session and ownership; Swift adds it to the artifact manifest. |
| Handoff | `browser.handoff.prepare` with browser bundle ID; returns token and fresh AX observation after matching CDP PID, native process generation, focused window and unique geometry. Use ordinary native actions under their own lease. Complete revalidates identity and invalidates browser refs; cancel releases the handoff. |

Download capture must be explicitly enabled at session open with `download_dir`, `download_scope: "default_context"`, and `prior_download_behavior: "default"`. The directory must be private and contain no symlink components. This authorizes a default-browser-context download setting change; the adapter restores default behavior on normal close. A crash can leave that browser setting active until the session is reopened and closed. Only downloads mapped to authorized page frames are exposed. Do not enable this in a context whose prior behavior is unknown or shared downloads are outside task scope.

Refs expire after 120 seconds and bind the exact DOM node, session, document generation, target and frame. Node replacement, reconnect, navigation and frame replacement invalidate them. Coverage reports canvas and closed shadow roots as unsupported. `browser.action` fill uses value replacement; `browser.keys` sends real key events. Clipboard entry is refused. `browser.action` still refuses Send, Submit and Post on a page with a destination contract (`profile.submit` is the safer route there); elsewhere it follows the approval rules below. No page-authored script is executed as an instruction.

## Core browsing design

- `core.mjs` holds the operations, `consent.mjs` the approval rules, `sites.mjs` the site list and proxy, `chrome.mjs` the launch.
- **Refs** (`e12`, or `f1e2` in a frame) come from Playwright's AI snapshot and are separate from `browser.observe` refs. They hold until the element or document is replaced, then give `STALE_REF`. The `aria-ref` lookup is not a documented Playwright API at 1.63.0, so recheck it when changing that version.
- **Approval:** the prepare step returns a `confirmation` with a message and an id derived from it. Swift shows the alert, prepares again, requires the same id, and only then sends the execute step. The public schema has no approval field. `MACOS_DRIVER_BROWSER_CONSENT=deny` refuses without an alert, for unattended runs; no value approves. The desktop lease is held while the alert is open, so no other driver process can press its buttons.
- **Failures:** a core step is journaled before it runs as `dispatched_not_verified`, and its result is added afterwards. A page that does not load, a lost reply or a crash therefore never blocks later work; the error tells the assistant to look before trying again, and the same `idempotency_key` is refused. `browser.action` and the profiles keep their stricter recovery.
- **Screenshots** are private files under `browser-images` in the state directory; the newest 50 are kept. Profiles are under `browser-profiles`, and captured downloads under `browser-downloads`.
- **Limits:** a program running as the same user can reach the worker socket or Chrome's debugging port, so these rules guide an assistant that uses the driver; they do not contain one that has an unrestricted shell.

## Profiles and recovery

`profile.prepare/submit/reconcile` supports owned web fixture `rich-composer@1` and the historical HTML `native-form@1` marker. The latter name describes the HTML form and does not establish macOS AX qualification.

The distinct `profile.native.prepare/submit/reconcile` API implements the AX `native-form@1` recipe against the owned DriverFixture. Prepare requires bundle/PID/window, destination, text, explicit foreground permission and idempotency key. Submit requires the preparation token, foreground permission and key. Reconcile reads public receipt identity without input. The owned AX fixture passes live qualification with Accessibility enabled; other native forms require their own recipe qualification.

Preparation preserves an existing draft unless replacement is explicitly authorized. Tokens bind keyed draft digest, destination, profile, mode, process/document identity and public acceptance baseline. Submit admits one attempt; new keys cannot bypass unresolved equivalent submissions. Reconcile requires a new matching receipt; empty drafts and old identical receipts are insufficient. Unknown outcomes stay unknown and block later mutations. Raw drafts are absent from durable profile state and journal metadata; public observation values and downloaded artifacts may contain user content.

## Qualification

Run from repository root:

```sh
swift test --package-path runtime/macos-driver
node --test runtime/macos-driver/browser/tests/core.test.mjs   # MACOS_DRIVER_HEADED=1 shows the window
python3 runtime/macos-driver/browser/tests/mcp_integration.py
python3 tools/macos_driver_harness.py browser-qualify --require-native
```

The runner owns disposable Chrome profiles and independent oracle files, exercises headed/headless surfaces and seven opt-in crash cuts, and writes `docs/macos-driver/phase-7-qualification.json` including source hashes and case verdicts. `--require-native` exits 2 if a required native gate is blocked/not run; failures exit 1. Native picker handoff passes in a designated Accessibility-enabled session and is separately reported. Fixture results do not qualify unrelated apps or a daily profile.

The fixture launcher retains dialogs for the borrowed connection: a second Playwright owner without a dialog listener auto-dismisses them. Production attachment cannot guarantee control if another automation client dismisses dialogs. Fault injection (`MACOS_DRIVER_BROWSER_FAULT`) is exclusively opt-in and fires once per private state directory; never enable it in normal operation.

The native picker fixture starts its owned Chrome with `--force-renderer-accessibility` to expose page controls in the native AX tree, as described by [Chromium’s accessibility testing documentation](https://www.chromium.org/developers/accessibility/testing/automated-testing/ax-inspect/). The driver does not silently enable renderer accessibility in borrowed browsers. Native handoff requires an accessible unique window; a missing page control remains unavailable. Process generation uses the kernel process start time, including for browsers without a LaunchServices launch date.
