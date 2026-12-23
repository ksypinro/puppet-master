# Phase 7 implementation plan

Date: 2026-09-28. Scope: Phase 7 in `task.md`, corresponding to P06 in `implementation-and-validation.md`.

## Status and decision

Phase 7 is complete for the initial scoped Chromium route and owned native/rich-composer profiles. Implemented and fixture-qualified surfaces include dialogs, same-origin and cross-origin/OOPIF frame clicks, popup authorization, waits/cancellation, upload/download flows, native window handoff, and the AX native-form recipe. Headed/headless browser tests, seven crash boundaries, native form acceptance and native picker cancellation/handback pass. This qualification does not extend to unrelated applications or daily-profile consent/extension routes.

An unconfigured live browser blocks attachment and live qualification. It does **not** block implementing the adapter, fixtures, or recovery machinery. The earlier “adapter blocked on route selection” description was too broad.

Implement one initial route: a pinned Node/TypeScript worker using `playwright-core`, with narrow CDP access for Chromium identity and controlled submission. Keep Swift authoritative for policy, action admission, the SQLite journal, and mutation scheduling. Keep the Python wrapper dependency-free.

The first supported connection mode is `borrowed_cdp`: attach to an explicitly configured loopback endpoint, then select an explicitly authorized tab. No port scanning, URL-only selection, default first-tab selection, or automatic profile replacement. The fixture harness launches its own disposable browser; the driver attaches through this same route and borrows that browser. This exercises the production connection path without touching a daily profile.

Existing daily-profile access through Chrome's consent flow or the Playwright extension is a separate route requiring its own adapter and qualification. Do not silently substitute either route when CDP fails.

## Evidence and constraints

Initial planning inspection (historical, before implementation) found Chrome 153.0.8010.54, Safari 26.5, Node 25.9.0, and npm 11.12.1 on macOS 26.5.1. There is no browser worker directory or browser package dependency in this runtime. The usual Playwright browser cache is absent. These facts establish available development components, not permission to attach or a qualified combination. Browser profiles, debugging endpoints, and consent readiness were not inspected.

Relevant implementation constraints:

- The CLI currently runs one process per command. Browser sessions need a persistent owner to retain handles, generations, popup events, and pending dialogs.
- `Journal.begin` accepts a native `ActionRequest`. Generalize admission without bypassing the existing durable intent/dispatch/outcome protocol.
- Current run/session identifiers are process-local. Browser connection identity must survive successive CLI commands and change on reconnect/restart.
- `MutationLease` is process-held. Native actions acquire it themselves; a browser handoff must not hold it while recursively invoking the native action path.
- The web fixture has a textarea and a private submission ledger, but no real rich editor or stable public acceptance receipt. Expand the fixture before claiming composer qualification.
- Native AX/window identity and capture already have limitations. Do not assume a CDP browser-window ID is a macOS CGWindowID.
- Host policy explicitly denies Codex. Fixture success cannot change that verdict or qualify real Codex interaction.

## Blockers and workarounds

| Issue | Consequence | Implementation approach / workaround |
| --- | --- | --- |
| No authorized browser endpoint configured | Cannot attach to the user's existing session today | Build against a harness-owned scratch profile, attached through `borrowed_cdp`. Existing-session qualification remains pending until explicitly configured. |
| Chrome 136+ rejects remote-debugging flags for its default data directory | Adding flags to daily Chrome is not a valid setup strategy | Use a separate harness data directory, preferably Chrome for Testing. For the existing profile, evaluate Chrome's consent route or the official Playwright extension as a distinct adapter. [Chrome restriction](https://developer.chrome.com/blog/remote-debugging-port) |
| CDP attachment has lower fidelity than Playwright's native connection | Some features may not behave as expected | Run the feasibility gate below, pin exact versions, expose unsupported operations. Use `noDefaults` where supported to reduce attached-context changes; it is not a guarantee of zero side effects. [BrowserType](https://playwright.dev/docs/api/class-browsertype) |
| A CDP connection can expose more than the authorized tab | A wrapper's scope is not transport-level isolation | Enforce target allowlists before reading page content or acting. If host policy requires tab-only transport visibility, use an approved extension route instead of claiming CDP provides it. |
| High-level pointer operations can retry internally | One API call is insufficient evidence of one submission attempt | Audit the pinned implementation and instrument dispatch. For commit controls, use a dedicated, bounded single-activation path; never retry after dispatch becomes possible. [Playwright pointer implementation](https://raw.githubusercontent.com/microsoft/playwright/main/packages/playwright-core/src/server/dom.ts) |
| There is no atomic transaction spanning SQLite and a website | A crash can leave acceptance unknown | Durably mark dispatch possible before input; reconcile by observation after reconnect. Preserve unknown outcomes and block duplicate submission, including attempts with a new request key for the same pending operation. |
| Accessibility/native capture readiness may be unavailable | Native picker and cross-backend qualification can be blocked | Continue DOM and protocol work independently. Run a fresh nonprompting readiness check before a designated headed test session; report blocked native cases, not passed. |
| Safari 26.5 is installed | It is not a substitute for the selected Chromium route | Keep Safari unsupported in this milestone. One qualified browser route satisfies the adapter deliverable; additional products require separate qualification. |
| Codex is host-denied | Real Codex actions remain prohibited | Exercise profiles against owned fixtures and separately test denial. No technical workaround to the policy verdict. |

Chrome's documented existing-session consent flow is available from Chrome 144, so the installed version clears that threshold; consent itself is unverified. Chrome DevTools MCP `--autoConnect` and Playwright MCP's extension route are alternatives, not assumptions that a Playwright-compatible endpoint exists. Pin either package if adopted. Sources: [Chrome consent](https://developer.chrome.com/blog/chrome-devtools-mcp-debug-your-browser-session), [MCP connection modes](https://github.com/ChromeDevTools/chrome-devtools-mcp/blob/main/docs/advanced-usage.md), [Playwright extension](https://github.com/microsoft/playwright/blob/main/packages/extension/README.md).

## Architecture and contracts

### Persistent ownership

Each Swift CLI process validates policy and journals the operation, then sends a bounded request over a private per-user Unix-domain socket to a persistent Node worker. The state directory is mode 0700, the socket is mode 0600, and a filesystem lock serializes worker startup. The Node worker owns its browser session registry and action queue. It never owns a borrowed browser process or its original tabs. The socket's private directory and file mode constrain access to the current user; the Swift client additionally validates the socket peer UID.

`doctor` remains nonprompting: inspect binaries, configured routes, and capability state without launching a browser or attaching. Explicit `browser.session.open` starts the broker/worker and connects. Worker death or reconnection creates a new connection generation and invalidates all previous refs. Recover unresolved journal records conservatively before allowing new mutations.

Keep cancellation and dialog decisions on a control lane that remains usable while an action is waiting. Serialize conflicting mutations; read-only operations must not accidentally activate a tab, scroll, or dismiss a dialog.

### Typed operations

Add strict schemas for:

- `browser.session.open/status/close`: connection, authorization scope, ownership, version evidence; close means disconnect for borrowed sessions.
- `browser.tabs.list/select`: scoped metadata and explicit selection. Never inspect unrelated page contents to find a likely target.
- `browser.observe`, `browser.action`, `browser.wait`: bounded read, fill, click, scroll, and explicit predicates.
- `browser.dialog.list/handle`: identity-bound alert/confirm/prompt decisions.
- `browser.handoff.prepare/complete`: browser-to-native transition and revalidation.
- `profile.inspect/prepare/submit/reconcile`: profile-specific preconditions and submission state.

Do not expose arbitrary evaluation, shell commands, cookies, or unrestricted fetch as public operations. Internal instrumentation stays bounded by the adapter contract. Return stable errors for unconfigured route, denied scope, ambiguous target, stale ref, unsupported surface, dialog pending, disconnect, unknown outcome, and unavailable acceptance evidence.

### Identity and stale references

Bind every reference to session ID, connection generation, browser instance, ownership, selected target/tab ID, frame ID, document epoch, execution realm, and snapshot generation. Record profile identity with its evidence strength; a browser context ID is not proof of an on-disk profile name. Record native PID/start identity when available.

Use CDP navigation and execution-context events plus profile-specific context checks. Invalidate on reload, document/frame replacement, renderer failure, realm destruction, reconnect, and meaningful same-document navigation. A conversation/account switch can happen without a URL change, so destination identity must also be checked immediately before actions. Treat BFCache restoration and iframe replacement explicitly.

Observation must compare generations before and after gathering data. A selector that matches again in a new document does not revive an old ref. Record frame provenance and handle cross-origin frames individually. Support open shadow roots where qualified; closed roots and canvas-only controls return a reasoned unsupported result. Sources: [CDP Page](https://chromedevtools.github.io/devtools-protocol/tot/Page/), [CDP Runtime](https://chromedevtools.github.io/devtools-protocol/tot/Runtime/), [Playwright locators](https://playwright.dev/docs/locators).

### Action admission and dispatch

1. Validate authorization, host policy, scope, request fingerprint, and unresolved actions.
2. Prepare the target using read-only checks; bind the exact document, node, destination, and draft revision.
3. Create the journal intent and commit `dispatch_possible` before any potentially mutating preparation, including focus or scrolling.
4. Issue a one-use execution permit bound to broker epoch, action ID, and attempt ID.
5. Revalidate identity in the worker and execute the permitted action.
6. Gather operation-specific evidence and commit an immutable outcome.

The permit cannot be reissued after a worker crash. Transport timeout or process loss after step 3 is unknown unless reliable evidence proves otherwise. Do not reinterpret a missing acknowledgement as permission to retry.

For submission, establish actionability before a controlled single pointer activation. A narrow CDP implementation may send one down/up sequence to freshly checked geometry with a bound target and hit test. Release any pressed input during bounded cleanup without sending another activation. Residual DOM races remain possible; the fixture oracle must detect wrong-target actions. An untrusted DOM `click()` is a different method and must not become a silent fallback. Ordinary actionability does not establish business acceptance. [Actionability](https://playwright.dev/docs/actionability)

Refactor `Journal.begin` around a backend-neutral admission record while retaining a compatibility path for native actions. Preserve request-key HMAC behavior, durable ordering, unresolved-action blocking, and redaction. Version browser events for export/replay; an older reducer must explicitly identify unsupported browser events rather than infer success.

### Dialogs and native handoff

Install dialog listeners before actions, retain a pending-dialog registry, and expose explicit decisions. Playwright otherwise automatically dismisses dialogs; merely installing a listener without handling it can stall actions. Use bounded waiting and a separate decision lane. Timeout must not implicitly accept or dismiss a user dialog. [Dialog behavior](https://playwright.dev/docs/dialogs)

Popups are discovered as new targets, not automatically authorized. Record opener relationships and require scope continuity before observing or operating them. Preserve borrowed popups during cleanup unless their closure is explicitly authorized.

For native pickers, create a handoff record with browser/tab/action identity, then release the browser lease before entering the existing native scheduler. Resolve the native application/window afresh; ambiguous association blocks handoff. Return through fresh browser observation. Do not claim an atomic browser/native action. Qualify file upload/download separately with authorized paths, artifact hashes, and ownership. Browser APIs that bypass the picker are separate methods, not evidence that native handoff works.

## Application profiles

Implement two versioned profiles initially:

| Profile | Required behavior |
| --- | --- |
| `native-form@1` | Fresh AX refs, explicit target window, supported semantic field replacement, draft-conflict detection, separate prepare/submit, observable acceptance. |
| `rich-composer@1` | Real editor-state validation; account/conversation/destination binding; draft preservation; explicit send mode; one selected enabled submit control; receipt-based acceptance and observation-only reconciliation. |

Default to preserving an existing draft. Replacing it requires explicit scope in the request; detect revisions changed since inspection. Do not silently switch from editor replacement to keyboard typing, clipboard paste, or Return. Each method needs its own qualification.

`prepare` produces a short-lived token binding a keyed draft digest, revision, destination, mode, target generations, and profile version. Avoid logging raw draft text or unsalted hashes of short secrets. `submit` recomputes preconditions immediately before dispatch. A changed destination, changed draft, disabled send control, or ongoing generation invalidates preparation.

Acceptance requires a new receipt/item ID tied to the intended destination and operation. An empty editor, completed click, identical old message, or spinner is insufficient. Separate accepted from response generation completed. On uncertain submission, `reconcile` observes public evidence; it never repeats the send. If evidence remains insufficient, preserve unknown and require resolution before another equivalent submit.

The private fixture oracle is available only to the evaluator. The adapter must use public UI evidence. Do not add server deduplication that would hide duplicate driver dispatches.

## Ordered implementation work

Each step should be reviewable independently. Expand fixtures early so safety properties can be checked while the adapter is built.

| Step | Concrete changes | Gate before proceeding |
| --- | --- | --- |
| 7A — Route feasibility | Add `runtime/macos-driver/browser/` package and lockfile; select an exact supported Node/package/browser combination. Build a small disposable-profile probe for CDP identity, dialogs, dispatch instrumentation, and disconnect. Use `noDefaults` only with a supporting pinned version (introduced in Playwright 1.60). | Original tabs/browser survive disconnect; target/realm events are adequate; commit path can enforce one activation. If not, revise the adapter before releasing mutations. |
| 7B — Fixtures and contracts | Expand `Fixtures/WebFixture/server.py`; add rich editor, stable public receipts, destination switches, faults, and second-origin fixture. Add typed browser/profile request and event schemas in `Models.swift`; define native-form acceptance in DriverFixture. | Fixture ledger records every commit independently; public evidence can distinguish new acceptance from old content; schemas reject unsupported fields and methods. |
| 7C — Broker and journal | Add broker/session/worker-transport modules, internal broker entry point, socket lifecycle and cleanup. Refactor `Journal.swift` admission, migrate schema, preserve native callers. Extend `RuntimeSupport.swift` scheduling as needed. | Multiple CLI requests share one session; worker restart invalidates refs; permit replay is refused; crashes leave conservative outcomes. |
| 7D — Observation and identity | Add adapter target/frame/realm registry, bounded DOM observations, scoped waits, ref invalidation, and scoped tab selection. | Duplicate URL tabs, SPA switches, reloads, OOPIF/frame replacement, and reconnect never retarget an old ref. |
| 7E — Actions and dialogs | Implement supported fill/click/scroll routes, one-use execution permits, single-activation submit primitive, pending dialogs, popup authorization, and cancellation. | Dispatch counts are independently observable; blocked dialog can be controlled without deadlock; no force-click or hidden fallback. |
| 7F — Profiles and recovery | Add native-form and rich-composer validators, prepare tokens, destination/draft checks, acceptance parsing, reconcile, and duplicate-operation suppression. | Lost acknowledgement after commit results in one commit and observation-only recovery; a fresh request key cannot bypass a pending equivalent submission. |
| 7G — Native and file handoff | Wire browser handoff into existing native observation/actions with separate lease ownership. Add authorized upload/download evidence and borrowed-resource cleanup. | No nested lease deadlock, ambiguous native targeting, unapproved file access, or closure of borrowed resources. |
| 7H — Qualification and reporting | Extend `tools/macos_driver_harness.py`, runtime tests, browser tests, capability doctor output, replay handling, CLI help and Python forwarding as needed. Publish operation/version matrix and update trackers. | Execute the exit matrix below. Keep unexecuted or unavailable cases visible and Phase 7 partial until required gates pass. |

Suggested new modules include `BrowserBroker.swift`, `BrowserModels.swift`, `BrowserWorker.swift`, and `AppProfiles.swift`; worker modules should separate protocol, session identity, observation, dispatch, and profiles. Exact names can follow existing conventions. Avoid a broad rewrite of native accessibility or the Python interface.

## Validation and completion criteria

Use the existing result taxonomy: pass, fail, blocked, unsupported, inconclusive, and not_run. Preserve complete denominators and report the route and exact versions with every result.

1. **Protocol/unit checks:** schema bounds, scope enforcement, identity reducers, stale refs, request fingerprints, permit consumption, journal migrations, pending-action admission, redaction, broker authentication, and worker cancellation.
2. **Same-route browser integration:** harness starts a disposable Chromium profile on a dynamically assigned loopback debugging port. Driver attaches as a borrower. Assert tab/profile preservation and all T27–T30 invariants using independent server records.
3. **Adversarial targeting:** duplicate URL tabs, account/conversation switches without navigation, reloads, iframe replacement, cross-origin frames, open/closed shadow roots, detached nodes, overlays, virtual scrolling, popups, and old identical accepted messages.
4. **Crash cuts:** stop broker/worker before intent, after intent, after dispatch marker, during input, after server commit, and before outcome persistence. Disconnect/reconnect at each relevant cut. Assert no wrong destination, repeated commit, or false verified result.
5. **Dialog/file cases:** JS alert/confirm/prompt and native picker handoff; upload/download hash/path checks; explicit denied paths; original tabs survive session close. Run headed/native cases in a designated test session with fresh permission checks (T31).
6. **Profiles:** preserve pre-existing and concurrently edited drafts; prepare does not submit; changed destination/mode invalidates token; lost response reconciles from fresh receipt; unknown remains unknown when public evidence is absent.
7. **Policy/capability reporting:** denied Codex case stays denied (T38), unsupported surfaces stay unsupported, unavailable screenshot delivery remains unavailable. A local screenshot file is not proof the host/model received it.
8. **Qualification record:** list exact macOS, browser, Node, Playwright, adapter and profile versions; supported operations and text-entry methods; ownership mode; constraints and live cases not run. Additional browser products require separate T37 qualification.

Phase 7 can be marked complete only when one route and both required profiles are implemented, the required browser and native handoff cases pass, uncertain-send recovery is demonstrated without duplicate commit, and borrowed cleanup is proven. A fixture-qualified scratch-profile route does not qualify access to a user's existing default profile or an unrelated production application. It is acceptable to explicitly leave extra browsers, closed shadow interaction, and optional typing methods unsupported.

## Implementation evidence and remaining work

Phase 7 is complete for the initial scoped Chromium route and owned native/rich-composer profiles. Implemented and fixture-qualified surfaces include dialogs, same-origin and cross-origin/OOPIF frame clicks, popup authorization, waits/cancellation, upload/download flows, native window handoff, and the AX native-form recipe. Headed/headless browser tests, seven crash boundaries, native form acceptance and native picker cancellation/handback pass. This qualification does not extend to unrelated applications or daily-profile consent/extension routes.

The implementation is documented in [the adapter contract](../../runtime/macos-driver/browser/README.md). The [machine-readable qualification record](phase-7-qualification.json) records case verdicts, source hashes, browser session versions, Node, Playwright and host versions. Swift tests cover 26 cases including strict new request decoding, native profile persistence/admission and idempotent recovery.

The browser matrix covers duplicate tabs, node replacement, frame reload, overlays, both frame origins, open shadow fill, four dialog cases including a confirmation within a submission, draft preservation, destination changes, cancellation, popup authorization, file hashes, lost acknowledgement, worker restart and borrowed cleanup. The independent server oracle records every submission without deduplication. All seven fault cuts are opt-in; pre-input cuts produce zero new commits and post-input cuts reconcile one commit without replay.

Native handoff binds CDP browser PID and bounds to a unique focused AX window and retains process start identity. Native profile preparation and submission reuse the native input scheduler without nested lease acquisition. Both now pass in an Accessibility-enabled session. Native form acceptance matches one independent oracle commit; the native picker opens, cancels through a fresh AX target, and hands back to the same focused browser tab. Native snapshots include static-text values only when requested and remain bounded to 1,500 nodes/depth 24. Process generation uses kernel start time because LaunchServices may omit launch dates for harness-launched browsers. Extra browsers, daily-profile consent/extension routes, closed shadow interaction, and keystroke/clipboard entry remain outside the qualified initial route.
