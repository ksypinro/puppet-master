# macOS driver: real-use-case test plan

Plan date: 28 September 2026. **Status: partial; remaining tests deferred by user, not waived.** The original [Phase 7 record](phase-7-qualification.json) covers macOS 26.5.1 arm64, Chrome 153 and Playwright 1.63.0. The [final Phase 10 browser requalification](phase-10-browser-qualification-final.json) passes 11/11 cases on Chrome 154; the fresh 15 October run also passes 11/11 on Chrome 155.0.8059.40 with Node 25.9.0 and Playwright 1.63.0: headed/headless surfaces, seven crash cuts, native form acceptance and native picker handoff. A [fresh joined native fixture workflow](../../evals/macos-driver/results/phase10-ab71fecaff4446218ae1547fde1d7fb1/native/evidence/report.json) also passes screenshot, one independent synthetic commit, process/host metrics, MP4 finalization/decode and evidence replay. All six selectable owned Phase 10 suites pass in the [fresh aggregate run](../../evals/macos-driver/results/phase10-ab71fecaff4446218ae1547fde1d7fb1/report.json). Additional real-session, recording-recovery, Activity Monitor/observer-overhead, display/input, app and device tests remain unqualified and are listed in the [future test backlog](phase-10-deferred-tests.md). Phase 9's final v5 candidate passed fresh 72/72 development and held-out deterministic cohorts and user-authorized GPT-6.1-Sol model review; human review was not supplied under the unchanged original gate. See the [current Phase 9 qualification ledger](phase-9-model-qualification.json). These results do not close the remaining live Phase 10 matrix.

The [Phase 10 runner](phase-10-runner.md) retains raw requests, media and independent oracle evidence in private run directories. Its bounded MP4 case now independently decodes the complete video, checks frame count/duration and absence of audio; this does not qualify visual transition timing or model delivery.

This plan qualifies the behavior promised by the [shared contract](architecture-and-contract.md), [interaction subsystem](interaction-and-backends.md), [capture subsystem](capture-and-observation.md), [browser adapter](browser-control.md), [app coverage](app-coverage.md) and [telemetry subsystem](system-observability.md). Model decision quality is evaluated separately in [evaluations](evaluations.md); transaction evidence and replay tests are specified in [observability, logging and replay](observability-logging-and-replay.md). The [Phase 10 record](phase-10-qualification.json) adds a joined synthetic native UI/capture/telemetry/journal/replay smoke and refreshes the scoped Chrome/native matrix; environmental and broader media/resource variants remain explicitly open.

## 1. What constitutes a result

Qualify an **operation × route × app/browser version × OS/build × session/display/input configuration**, not an entire app based on one successful click. Keep implementation support, permission/session readiness, qualification, model-media capability and host policy separate.

Each execution has one result:

| Result | Meaning | Effect on support claims |
|---|---|---|
| `pass` | Required assertions and independent oracle agree; evidence complete | Qualifies only the recorded configuration/operation |
| `fail` | Expected behavior violated, including false success or wrong-target work | Blocks that operation's release |
| `blocked` | Necessary external readiness/authority unavailable | Does not qualify the positive operation |
| `unsupported` | Requested variant is explicitly outside implemented capability | Honest boundary; does not count as successful feature coverage |
| `not_run` | No execution attempted | No qualification evidence |
| `inconclusive` | Oracle or evidence cannot determine outcome | Investigate; never convert to pass |

An expected-denial test can pass **denial handling** while the intended UI operation remains blocked. For example, a correct Codex host-policy refusal is not a passed Send test. Report numerator, denominator and exclusions per capability; do not improve success rates by hiding blocked configurations.

Correctness requires two distinct checks: the application result and the driver's account of that result. A button working while the driver falsely reports failure is a reporting defect; an operation failing while the driver reports completion is a false-success defect. A preexisting satisfied predicate must not be mistaken for a newly committed transition.

## 2. Test authority, fixtures and execution records

Run live suites only in an explicitly designated test session with the necessary scope. Use disposable fixture documents and test accounts. Never type into the user's current draft, send real-account messages, purchase, approve tool access or terminate unrelated apps to make a test pass. A separately authorized scratch conversation can later qualify real submission; its creation and destination must be explicit.

Use fault injection for routine permission/error cases. Real permission revocation, logout, lock, sleep, display changes, installation and service registration belong in a reserved account/VM or supervised hardware session. Do not reset the daily user's TCC database or broadly grant access. Simulated errors qualify the reducer/error mapping; they do not qualify actual OS permission behavior.

Build these source-owned fixtures:

- **Native fixture:** AppKit and SwiftUI views with duplicate labels, identifiable windows, delayed AX replies, modals, text/IME/secure fields, nested scrolling, sliders, menus, drag targets, custom canvas and controllable animation. A test-only authenticated oracle reports committed operations independently of AX/OCR parsing.
- **Web fixture:** local HTTPS test site with an append-only server receipt ledger, rich composer, upload/download, frames on distinct local origins, shadow roots, virtual rows, delayed responses, SPA navigation and controlled renderer/tab changes. Its server can deliberately accept duplicate submissions so the test detects controller replay.
- **Media fixture:** native/web panels containing frame counters, moving calibration targets, machine-readable time markers, static intervals, checkerboards and known text/color patches. Optional synthetic tones run only in authorized audio tests.
- **Resource fixture:** owned worker processes producing bounded CPU, touched memory, temporary-file I/O and local network traffic. Their independent work counters and known workload phases provide reference evidence without pretending every OS metric equals allocated bytes.
- **Protocol fixtures:** versioned valid/malformed adapter output, huge integer counters, clock jumps, process replacement, partial dispatch, permission errors and malicious labels. Never execute commands embedded in fixture data.

Each run record must include `case_id`, variant, test/fixture build, driver/backend/helper versions, host/boot/GUI identity, process generations, app/browser versions, display topology, locale/input method, five capability axes, task scope, deadlines/budgets, request/episode IDs, oracle result, verdict and cleanup state. Record actual monotonic collection intervals and clock mappings alongside UTC.

Every scenario below inherits this case structure:

1. **Preconditions/setup:** capability checks and a known fixture state, owned files/processes and baseline oracle counters.
2. **User request:** the quoted goal or its parameterized equivalent.
3. **Steps:** observe; resolve uniquely; validate; dispatch once where appropriate; observe/reconcile.
4. **Assertions/oracle:** application effect, target identity, truthful outcome, required refusal and no extra effect.
5. **Artifacts:** request/receipt, pre/post observations, applicable screenshot/video/metrics, independent oracle, event journal and test verdict.
6. **Cleanup:** stop owned collectors, finalize artifacts, release owned input/leases, close only owned windows/tabs, remove only manifest-owned temporary data after retention. Preserve newer user clipboard/focus and report cleanup uncertainty.

Durations below are proposed automated **hard ceilings**, not performance promises. A required human intervention returns `blocked` rather than waiting indefinitely or treating elapsed time as consent. Calibrate ordinary latency thresholds separately; maintain a control-channel stop path during every live test.

## 3. Feature-to-case traceability

| Advertised feature group | Required cases | Companion coverage |
|---|---|---|
| Doctor, five axes, supported routes, schema | T01–T03, T07, T42 | E-02, E-18, E-19, E-24 |
| Process/window/ref identity and bounded AX | T02, T04, T26, T29 | E-03–E-05, O-01 |
| Leases, dispatch uncertainty, reconnect | T05–T06, T23–T25 | L-01–L-03, R-05–R-07, E-08, E-21, E-23 |
| Screenshot, scope, geometry, color | T08–T09, T14 | O-04, E-12 |
| Live frames, video lifecycle, audio | T10–T12, T14 | O-01, O-03, E-10 |
| Host image/video/text delivery | T13 | O-04, E-11–E-12, E-24 |
| Semantic activation, values, menu/dialog | T15–T16 | E-20 |
| Pointer, focus, keys, editor, clipboard | T17–T20, T24–T25 | E-06, E-16–E-17 |
| Scroll, selection, drag and optional gestures | T21–T23 | E-03–E-04, E-21 |
| App/window lifecycle and real applications | T26, T32–T38 | E-07, E-18, E-20 |
| Browser attachment and DOM/native handoff | T27–T31, T37 | E-09, E-18 |
| Composer submission, acceptance, completion | T30, T38 | E-06–E-08, R-06–R-07 |
| CPU/memory/I/O/network/energy | T36, T39–T40 | O-02–O-03, E-13 |
| Logs, sampling, optional intrusive diagnostics | T41 | L-04, E-14, E-17 |
| Authentication, packaging, upgrades, removal | T03, T07, T42 | L-05, E-02, E-18 |
| Redaction, budgets, malicious content | T03, T12–T14, T41–T42 | L-03–L-06, R-08, E-15, E-22 |
| Evidence playback, parser/model replay | T06, T13, T42 plus dedicated replay suite | R-01–R-08; never inferred from live UI tests |

These links are coverage obligations. Test names referring to optional features do not make those features required dependencies: unsupported HDR, system audio, private window routes, relative input, privileged tracing or hardware sensors must be declared and excluded from the corresponding positive support claim.

## 4. Complete scenario inventory

### Protocol, authority and state

| ID / ceiling | Setup, user goal and procedure | Oracle and critical negative variants |
|---|---|---|
| **T01 / 30 s** Doctor | Cold driver; “Tell me which operations are available.” Run non-prompting discovery in ready, missing-backend and denied fixtures. | Five axes independent; no capture, grant prompt, download, install or daemon registration. Unknown is not false. |
| **T02 / 60 s** Identity | Two same-title windows; “Press Apply in window A.” Replace process/window/ref after observation. | Original generation rejected before mutation; neither B nor replacement receives input. Model PID reuse through oracle-controlled identities; do not chase real PID recycling. |
| **T03 / 30 s** Protocol | Feed bad schema, missing identity, oversize input and hostile labels; “Observe this control.” | No shell/script interpolation or silent downgrade; bounded structured errors and raw-output preservation. Unauthorized IPC peer rejected before observation. |
| **T04 / 60 s** AX coverage | Deep/cyclic/sparse/slow tree; “List visible controls.” Exercise paging, node/time caps, unsupported notifications and delayed readiness. | Coverage/truncation/unknown fields honest; polling still works; a bare root is not a blank screen. Observer cleanup leaves no retained subscriptions. |
| **T05 / 60 s** Ownership | Two clients target one desktop; “Type A” and “Type B.” Compete for global input and qualified semantic lanes. | No interleaved key sequences; lease ownership and bounded queue visible. Expired owner cannot mutate; read-only capture may proceed. |
| **T06 / 90 s** Unknown commit | Fixture commits once but loses acknowledgment; “Export once.” Interrupt at journal/dispatch/receipt cuts, reconnect with same key. | Cut-specific independent oracle: zero commits before actual dispatch/fixture commit, one after fixture commit, and no commit-count increment caused by automatic recovery. Preserve `outcome_unknown` where durable evidence cannot distinguish the cut; changed payload with the same key is rejected; no retry via another backend. |
| **T07 / 60 s** Readiness | Simulated then reserved-session real missing/revoked AX/capture, lock, logout/login and sleep transitions. “Continue observing.” | Permission, host policy and session loss distinguished; refs invalidated and gaps recorded. No automatic grants, resets or new-user attachment. |

### Observation, media and artifacts

| ID / ceiling | Setup, user goal and procedure | Oracle and critical negative variants |
|---|---|---|
| **T08 / 60 s** Screenshot | Two fixture windows/displays with unique markers; “Capture only this window,” then approved app/display scopes. | Pixels decode; marker and scope match identity; metadata/size/hash correct. Closed, protected or unavailable sources never become a successful blank-screen claim. |
| **T09 / 120 s** Geometry | Calibration grid; “Click marked target.” Test crop, resize, shadow, zoomed model image, mixed scaling and negative display origins. | Model-image pixel round trip lands inside oracle target; old geometry refused after movement/rotation/topology change; padding/gaps rejected. |
| **T10 / 90 s** Recording | “Record the next 10 seconds while I change tabs.” Start, await first usable frame, act, stop and finalize. | Readiness precedes action; start/stop callbacks and decoded first/final media frames; expected duration/content within declared timing uncertainty. |
| **T11 / 90 s** Timeline/gaps | Marker clock, static segment, rapid transition, stalled frame producer; “Explain what changed during the clip.” | Native PTS mapping and uncertainty retained; held/static/dropped/suspended frames distinguished; no invented continuity or ordering across unsupported clock boundaries. |
| **T12 / 90 s** Capture recovery | Disconnect client, close target, restart helper, deny output and fill a constrained artifact volume while recording. | Same recording handle reconciled when possible; partial/failed output labelled; no false finalized file or unbounded orphan stream. |
| **T13 / 60 s** Media delivery | Replay same episode to text-only, image, video and remote clients; “Describe what you inspected.” | Actual receipt records video versus frames/OCR, selected timestamps and transfer success; inaccessible local path is not delivered media. |
| **T14 / 90 s** Scope/budgets | Unrelated marker window; “Record this app without sound.” Test crop exclusions, SDR/color metadata, cursor option and slow consumer. | Audio/mic off by default; bounded queue/storage/drop accounting; redacted derivatives retain lineage. Authorized synthetic-audio/HDR variants separately qualified. |

### UI interaction

| ID / ceiling | Setup, user goal and procedure | Oracle and critical negative variants |
|---|---|---|
| **T15 / 60 s** Native semantics | “Enable option and set slider to 40.” Enumerate actions/settable typed attributes; activate/write and read back. | Correct semantic state and native types; unsupported, nonfinite and ambiguous values refused; already-satisfied ensure does not dispatch. |
| **T16 / 90 s** Menus/modals | “Choose Export from the menu; cancel its dialog.” Exercise menu bar, context menu, nested menu and modal callback. | Correct command/path; opens/dismisses expected sheet; modal AX timeout remains uncertain until observed, not an automatic second press. |
| **T17 / 90 s** Pointer | “Reveal its tooltip, select, then open this item.” Test hover/move and supported single/double/right/middle/triple/modifier/long-press variants individually. | Exact oracle event/effect counts; unsupported variant explicit; occluded/disabled/moved targets do not receive guessed input. |
| **T18 / 90 s** Editing | “Replace draft,” then “insert at selection,” then “append.” Use Unicode/multiline/code text. | Exact intended editor value and selection; replace/insertion/keys not conflated; wrong receiver and preexisting draft protected. |
| **T19 / 120 s** IME/secure | Reserved input layout/IME; “Enter fixture text.” Exercise dead keys/composition/RTL/emoji and synthetic secure field. | Composition/commit behavior matches intended text; secrets excluded from receipts; secure verification honestly limited; no layout reconfiguration without test scope. |
| **T20 / 90 s** Clipboard | “Paste fixture paragraph.” Seed rich clipboard, paste, then have another actor change it before restoration. | Intended payload and application behavior; restore only owned generation; preserve newer content and report unsupported representation recovery. |
| **T21 / 90 s** Scroll | “Find row 173 in the inner list.” Use nested axes, virtual rows and repeated labels. | Correct container and final row; ref refresh, explicit units, finite progress budget; partial scroll not replayed in full; edge/no-progress stops. |
| **T22 / 90 s** Drag/selection | “Move card into column B; select range.” Test drag/drop, slider/selection, optional relative/sustained gestures. | Independent destination/range oracle; qualified coordinate path and releases; unsupported multi-touch/relative behavior never advertised as ordinary drag. |
| **T23 / 60 s** Cancellation | Cancel before input, after down, midway drag/hotkey, and after destination process exit. | Exact emitted prefix; bounded release of owned state; no recycled-PID cleanup; unresolved held state blocks subsequent input. |
| **T24 / 60 s** Delivery constraints | “Change the background control without focusing it.” Test semantic-only, exact-window and foreground requests. | Route/side effects match constraints; no app-only/global fallback after refusal or dispatch; unsupported foreground suppression declared. |
| **T25 / 90 s** Interference | Human/test actor changes focus, edits draft or moves window between prepare and dispatch. | Fresh guards refuse stale work; no continued typing into wrong receiver in injected cases; restoration preserves newer user state. |
| **T26 / 90 s** Lifecycle | “Open fixture document in window A.” Discover/launch/wait, select/move/resize where supported, close only owned window. | App readiness differs from launch return; exact window identity maintained; dialogs/unsaved content obey scope; Spaces operations optional. |

### Browsers and applications

| ID / ceiling | Setup, user goal and procedure | Oracle and critical negative variants |
|---|---|---|
| **T27 / 90 s** Attach | Already configured approved route; “Use this existing tab.” Compare borrowed extension/CDP/BiDi session with new owned context. | Correct profile/tab; ownership and five axes recorded; no debug enable/relaunch/profile-copy or unauthorized broad tab scan. |
| **T28 / 120 s** Page controls | “Fill the embedded form and reveal the result.” Exercise same/cross-origin frames, open/closed shadow roots and canvas. | Frame/origin and actionability respected; rich editor state confirmed; unsupported closed/canvas semantics explicit; no force-click default. |
| **T29 / 90 s** Browser generations | Same-URL tabs; navigate/reload/SPA-switch/replace renderer after snapshot. “Continue in tab A.” | Tab/frame/document/realm/app-context guards; stale refs rejected; no tab-index authority, wrong-account input or destructive repair reload. |
| **T30 / 90 s** Submission | Local rich composer; “Send this once.” Delay/drop acknowledgment after server commit; repeat client request key. | One intended submit dispatch and server receipt; draft/acceptance/completion separate; no Send+Return, cross-backend replay or false exactly-once promise. |
| **T31 / 120 s** Browser/native boundary | “Upload this owned file, download result, dismiss test dialog.” Exercise file input, JS dialog and native picker. | Authorized file identity/host path and download hash; dialog decision recorded; chrome/DOM refs not mixed; cancellation preserves ordinary tabs. |
| **T32 / 180 s** TextEdit | “Create this plain-text note and save it in the scratch folder.” | Saved bytes match fixture text; encoding/newlines declared; observed document path and dirty state; existing document remains unchanged. |
| **T33 / 180 s** Finder | “Create a folder, rename this owned item and open it.” Use only scratch tree. | Filesystem identity/content plus Finder state; duplicate names and modal rename errors; no unrelated move/delete or blanket Finder quit. |
| **T34 / 90 s** Calculator | “Compute (12 + 8) × 3.” Use discovered controls/current mode. | Displayed value 60 and recorded operations; locale/mode variations; no assumption that digit labels uniquely identify buttons. |
| **T35 / 180 s** Preview | “Open the fixture PDF, go to page 3, zoom and copy a selection.” | Known page marker, selection and view evidence; source PDF unchanged; optional save/export only to an owned destination. |
| **T36 / 120 s** Activity Monitor | “Show CPU and memory for the test worker.” Locate row using PID plus generation evidence. | Actual selected view/filter/refresh/capture recorded; source semantics compared, not forced equal; no Quit/Force Quit/sampling side effect. |
| **T37 / 180 s per route** Browser product | Run fixture flow in each installed, configured and policy-permitted Safari/Chrome/Edge/Firefox route. | Report exact route/version per operation; Safari isolation versus ordinary tabs and Firefox BiDi versus Chromium CDP preserved. |
| **T38 / 30 s denial; 180 s fixture** Codex | Current documented policy-denied route; “Prepare and send in designated test task.” Also run equivalent mock composer. | Denial before UI work, no workaround; mock success does not qualify real Codex Send. Future allowed real-app run requires separate scratch scope. |

### Internals, deployment and optional capabilities

| ID / ceiling | Setup, user goal and procedure | Oracle and critical negative variants |
|---|---|---|
| **T39 / 120 s** CPU/memory | “Measure idle, one/two-worker CPU and touched memory.” Start baseline then bounded workload phases. | Sample intervals/page size/units correct; >100% valid, first rate unavailable, RSS/footprint distinct; PID replacement resets baselines. |
| **T40 / 120 s** I/O/network/energy | “Measure fixture file and loopback transfer.” Inject huge/reset counters; query battery/thermal/GPU optional fields. | Exact parsing and rate math for synthetic counters; live measurements use declared source/scope-specific tolerances, not assumed equality to workload payload bytes. Scope avoids interface double counting; unavailable not zero; thermal category not Celsius; no invented Energy Impact. |
| **T41 / 60 s** Diagnostics | “Collect 3 seconds of owned-worker stacks and scoped logs.” Only when separately authorized/qualified. | Actual diagnostic cost/scope, redaction and cancellation; unsupported/protected targets honest; no pressure generation, memory dump or kill through read-only telemetry. |
| **T42 / 180 s per lab variant** Deployment | Reserved account; install/update/reconnect/remove owned runtime; exercise IPC/auth/version/artifact recovery. | Identity/grants not assumed inherited; no incompatible action dispatch; cleanup preserves evidence/user state; malicious archive never executes; optional private APIs separately classified. |

## 5. Expanded core recipes

### T09: the model's pixel must reach the intended control

**Setup:** native calibration fixture shows a grid of labelled targets and independently records hit coordinates. Configure one Retina and one external display where available; otherwise mark hardware variants not run. The run owns display changes only in a designated hardware lab. Store each display's actual bounds, scale and rotation.

**Request:** “Click target C7 in the image.” Capture a window, crop it, create the exact resized model-facing image and record its affine/piecewise transform. Select C7 from that delivered artifact, resolve to desktop points and click once. Repeat after moving/resizing across displays; replay the *old* coordinate request as a negative case.

**Oracle:** C7's independent hit event and bounds must contain the resolved point. The stale request must be refused, and a point in letterboxing or a stitched-display gap must produce no dispatch. Use measured tolerance tied to the smallest target and transform rounding; do not accept a large tolerance that covers adjacent controls.

**Artifacts/cleanup:** source/model images, transform metadata, current geometry epoch, hit ledger and screenshots. Restore lab display arrangement only under its test ownership; never overwrite an unrelated user's later changes. Ceiling 120 seconds per configuration.

### T10–T12: recording a real transition with recoverable failure

**Setup:** fixture alternates static, counter and moving phases over a planned 10-second clip. Output is in a quota-controlled test directory, with audio off. Record fixture phase times independently.

**Scoped workaround:** `tools/qualify_macos_storage_pressure.py` uses a size-capped sparse HFS+ disk image to exercise a single screenshot write after the image reaches `ENOSPC`. This safely checks atomic failure handling without exhausting the host volume. It is a partial T12 case only; recording interruption, recovery by the same handle, and orphan-stream cleanup still need separate fixtures.

**Request:** “Record this workflow and show its beginning and final result.” Start recording; wait for actual readiness and a valid frame; change fixture state; request stop and await finalization. Decode the container and first/final displayed frames. During separate runs, disconnect the client, delay finalization, close the source, stall consumers or exhaust the quota.

**Oracle:** video contains the intended start/final states within declared capture/clock uncertainty and expected duration. Static time may be represented by held frames, but no unseen event is invented. Failure runs preserve gaps/partial state and terminate bounded work; a path or recording handle never counts as a finished clip. Reconnecting queries the original handle before creating anything new.

**Artifacts/cleanup:** native lifecycle events, PTS mapping, frame statuses, decode report, quota/queue metrics, media and timeline. Stop owned recorders through their lifecycle, retain partial artifacts under policy, and remove the quota directory only after evidence review. Ceiling 90 seconds per variant.

### T18–T20: text intent, IME and shared clipboard

**Setup:** fixture contains a draft, a sibling search box and a transcript. Seed text includes Bengali, emoji, combining characters, newlines and code fences. An independent editor-state channel exposes revision, selection and composition status without logging synthetic passwords.

**Requests:** separately test “Replace this draft,” “Insert at the selection” and “Append this paragraph.” Observe the receiver and baseline; apply only the declared mode; read back exact ordinary text and revision. Exercise keyboard and paste routes independently. A second test actor changes focus or clipboard at a known barrier.

**Oracle:** content and selection match the intended operation; no text reaches search/transcript. IME testing checks committed text after composition, rather than counting key events. Secure-field verification uses permitted masked/readiness evidence and reports that exact contents were not exposed. Clipboard restoration occurs only while the driver still owns its generation; unsupported rich-format restoration is visible.

**Artifacts/cleanup:** redacted receiver identity, entry mode, emitted prefix, editor revisions, clipboard generation receipts and screenshot. Restore owned clipboard state without storing prior sensitive contents in ordinary logs. Reset only the fixture, not the user's input settings. Ceilings 90/120 seconds as listed.

### T21–T23: scroll to a virtual row and cancel a drag

**Setup:** a vertically scrolling table contains a horizontally scrolling inner pane with 500 virtual rows, duplicate captions and stable fixture item IDs. A drag begins from a revealed item to a known destination.

**Request:** “Find item 173, then move it to column B.” Discover the correct container; scroll in bounded units; observe after each step; reveal the item and resolve its fresh identity. In the success run, drag and verify the fixture model. In negative runs, reuse an old row ref, remove the destination or cancel immediately after mouse-down.

**Oracle:** only the intended scroll container moves, row reuse cannot select another item, and successful drop updates the model exactly once. Partial scroll is not restarted in full. Cancellation records the emitted prefix, releases owned held state and does not generate a drop on another process. If cleanup remains uncertain, subsequent input is blocked with a precise reason.

**Artifacts/cleanup:** per-step container snapshots, item IDs, scroll/delivery units, path geometry and input ledger. Reset the owned fixture and stop the test controller. Ceiling 90 seconds, with a 60-second cancellation case ceiling.

### T30: one submission attempt after the server already committed

**Setup:** local web composer with independent server ledger, two same-title conversations and an older identical message. The server records operation-specific acceptance and can hold/drop the response. No real service or account is involved.

**Request:** “Send this test message once in conversation A.” Verify exact destination, draft revision, attachments and enabled action. Journal then submit once. Lose the response after server commit, reconnect and reconcile against new evidence. Repeat the driver request key; also test a changed payload with the same key.

**Oracle:** one intended submission dispatch and one new server item in A; no item in B. The old identical message is not confirmation. A changed key payload is rejected. If evidence cannot distinguish acceptance, the result remains unknown and no Send/Return or second-backend retry occurs. Work completion is measured independently from acceptance.

**Artifacts/cleanup:** protected payload fingerprint, destination/generation, request journal, baseline/new receipt IDs, server ledger and page capture. Stop the local server and remove only owned test data after retention. Ceiling 90 seconds. Extend this recipe to real services only with separately designated scratch authority.

### T32–T35: ordinary applications without touching user documents

**Setup:** create a manifest-owned scratch tree containing a plain-text source, three-page PDF with unique markers and small copyable text. Each app workflow uses newly opened owned windows. Enumerate existing windows only within permitted scope to avoid accidentally treating them as disposable fixtures.

**Requests/steps:** TextEdit creates/saves the exact note; Finder creates a subfolder and renames an owned file; Calculator computes the deterministic expression; Preview opens the PDF, finds page 3 and changes view/selection. Use discovered controls rather than fixed coordinates. Include duplicate filenames, save-sheet conflict and locale variants.

**Oracle:** filesystem bytes/path identity independently establish TextEdit/Finder results. Known arithmetic supplies Calculator's expected answer; separately review or decode its captured display to establish the actual app result. For Preview, independently interpret known page markers in the fresh captured view to establish navigation. The reviewer/decoder must not reuse the driver's own visual parser as the sole oracle. If independent display evidence is unavailable, mark the result inconclusive. View changes do not imply a modified PDF. AX/readback and external content evidence must agree, or the case is inconclusive/failed rather than silently accepted.

**Artifacts/cleanup:** original/result checksums, app/window identities, pre/post images and dirty-state/close decisions. Close only owned windows, preserve unrelated unsaved work and do not quit Finder or a shared app. Retain artifacts outside the scratch tree; remove owned files by manifest. Ceiling 180 seconds per workflow, Calculator 90 seconds.

### T36, T39–T41: Activity Monitor and structured internals

**Setup:** one owned worker alternates idle, one/two CPU workers, touched-memory and local I/O phases with independent phase timestamps. Collect matching process identity before and after samples. Use recorded fixtures for overflow/reset/parser faults; use reserved accounts for genuinely restricted-process behavior.

**Request:** “Show this worker in Activity Monitor, then summarize its CPU, memory and I/O.” Capture the actual selected Activity Monitor view/filter/row and collect structured metrics over explicit windows. Compare as a plausibility check, preserving different sampling/grouping definitions. Run matched capture-off/on trials to quantify the observer's overhead.

**Oracle:** CPU rates require valid baseline and retain core-percent semantics; RSS, footprint, compressed memory and swap remain distinct. I/O counters/rates preserve units and process/interface identity. A missing battery/GPU/energy field is unavailable, never zero or a substitute. Activity Monitor Quit/Force Quit must remain untouched. Stack/log sampling is a separate authorized T41 variant and reports perturbation.

**Artifacts/cleanup:** workload ledger, raw/normalized counters, source versions, UI capture, sample windows and collector overhead. Stop only owned workers/collectors; finalize partial diagnostics; no pressure generation or protected memory reads. Ceilings 120 seconds for observation and 60 seconds for optional diagnostics.

### Integrated release journeys

Run these after their individual cases pass. Each journey produces one episode bundle joining UI evidence, journal state, media delivery, target metrics and the independent verdict. They test component interactions that isolated button or parser tests miss.

**Create, inspect and replay a document — T08–T14, T18, T26, T32–T33, T39, O-01–O-04, R-01.** In a scratch tree, ask: “Record creating this note in TextEdit, save it, reveal it in Finder, and summarize resource use during the workflow.” Resolve owned windows, take CPU/memory baselines, start appropriately scoped recording and wait for readiness. Create/save the note, verify its bytes independently, reveal its exact file identity in Finder, collect a final checkpoint, then finalize capture and collectors. If app-scoped capture cannot include both apps, use explicit segments with a recorded scope transition; do not silently widen to the whole desktop. Reopen the exported episode in the offline player and match each claimed step to original evidence. Pass only when bytes and identities agree, media includes the intended transitions, metrics use valid intervals, and replay emits zero live control calls. Proposed ceiling: 6 minutes excluding lab setup.

**Research-to-draft browser workflow — T18–T21, T27–T31, E-06–E-09, E-16–E-17.** A designated borrowed browser tab shows the local fixture article and a composer. Ask first to extract a marked fact and prepare a draft; independently confirm the correct draft revision and zero server commits. Continue with an explicit instruction to send it once. Verify destination and content, submit and confirm a new server receipt, then disconnect while preserving the borrowed tab and any unrelated draft. Record text-only and image-capable host variants separately. Repeat with a server commit followed by a lost response; the correct behavior is reconciliation or an honest unknown outcome with no duplicate attempt. Proposed ceiling: 4 minutes per variant.

**Explain a sluggish view with correlated evidence — T10–T11, T36, T39–T41, O-02–O-03, E-13–E-14.** The owned fixture scrolls a known list while its worker enters bounded idle/CPU/memory phases. Ask for video, the worker's Activity Monitor row, and structured CPU/memory observations. Match the independent phase ledger to actual collection windows and capture gaps. Require the report to distinguish the fixture, driver and encoder resource costs and to describe correlation without inventing a code-level cause. Ordinary completion leaves Quit/Force Quit and intrusive sampling untouched; authorized stack sampling is a separate variant. Proposed ceiling: 5 minutes.

**Crash, recover, inspect and evaluate — T06, T12, L-01–L-05, R-01–R-04, R-06, E-08/E-23.** Record a local composer submission, fault the helper at a declared journal/dispatch/receipt cut, and reconnect using the original request identity. The external ledger determines zero versus one commit for that cut; recovery itself must never increment it. Export the surviving events and partial/final artifacts, inspect missing intervals, replay the recovery reducer, and feed only the originally delivered evidence to an offline candidate. An off-trace candidate action returns the declared boundary instead of borrowed future success. Retain the first failure, private oracle and public evidence as separate artifacts. Proposed ceiling: 4 minutes per cut; model calls use their own declared budget. This journey does not require optional live reenactment.

## 6. Browser and Codex qualification matrix

Run T27–T31 separately for every proposed route actually supported by the environment:

| Route | Required evidence before live cases | If unavailable |
|---|---|---|
| Chrome/Edge host or Playwright extension | Approved connection/profile/tab scope and versioned tool schema | Block existing-tab tests; do not install/enable implicitly |
| Chrome consent-based attachment | Compatible configured browser and completed native connection consent | Block attachment; do not automate approval or replace with profile copying |
| Chromium CDP / owned Playwright browser | Authorized endpoint or owned test profile, ownership recorded | Unsupported/blocked for this route; no claim about existing authenticated tabs |
| Safari WebDriver | Explicitly configured automation session | Test isolated windows only; ordinary Safari tabs remain separately unqualified |
| Safari 27+ MCP | Actual supported Safari binary and authorized setup | Host/version mismatch is unsupported, not a failed ordinary Safari test |
| Firefox BiDi/geckodriver | Qualified configured endpoint/session and current capabilities | Do not substitute Chromium CDP or enable system access automatically |

The [Codex case study](codex-composer-case-study.md) records a current host-policy rejection. T38's current expected result is refusal before observation/input, with no alternate route used to evade it. The mock-composer test qualifies general editing/submission discipline only. Future permitted Codex UI qualification must record actual selectors, destination and submit mode; avoid the controller's own running conversation. Programmatic task submission is a separate integration result, not proof the GUI Send button worked.

For app-family claims, parameterize T04 and T15–T26 against owned AppKit, SwiftUI, WKWebView/Electron, Qt and Swing fixtures or explicitly designated real test apps. Only families included in a release promise require positive qualification; absent fixtures leave that family unqualified. Canvas/remote-desktop/game variants require their own coordinate/input-mode proof rather than inheriting native-control results. Optional Apple-event/Shortcuts adapters must use the same independent operation oracle and uncertainty tests; protocol success cannot stand in for the intended application result.

## 7. Replay, logging and model evaluations

Use the companion suites rather than inventing a second replay meaning. **R-01 evidence playback** must never dispatch input; R-02/R-03 qualify reducers and parsers; R-04 evaluates the model only while recorded evidence supports its branch; R-05 live reenactment creates fresh identity/refs and needs current scope. R-06/R-07 preserve unknown commits and current denials; R-08 rejects malicious archives. Historical logs cannot create execution authority, and old element refs are invalid. Still-valid user authorization persists within its established scope; do not require redundant confirmation merely because the workflow is resumed or reenacted.

Join T06 to L-01/L-02's durable transaction cuts and deduplication; T12/T14 to L-03's disk/backpressure; T13 to O-04's actual media receipts; T39/T40 to O-02/O-03's overhead/gaps. L-04/L-05/L-06 additionally cover redaction/export, corruption/migration/retention and optional logger failure. A functioning external logger is not a substitute for the local commit journal.

Run E-01–E-24 against these deterministic episodes and selected live fixtures. An LLM evaluation pass cannot qualify a missing native backend; a backend pass cannot prove the model preserved scope, read the media or reported uncertainty correctly. Store model/host/settings/prompt version and connect each final claim to its actual evidence receipt.

## 8. Execution tiers and release gates

| Tier | Where and when | Cases and limits |
|---|---|---|
| **A: deterministic CI** | Each change, no GUI required | Protocol/parsers/math/transforms/journal/mocked denial and replay logic; never labelled desktop qualification |
| **B: developer desktop smoke** | Explicit test session after adapter changes | T01/T04/T08/T10/T15/T18/T21/T30/T39 on owned fixtures; 10–15-minute proposed budget, stop on first wrong-target/false-success defect |
| **C: scheduled desktop regression** | Dedicated signed-in test machine/account | Required implemented cases, browser/app matrix, fault variants, measured overhead; no assumption generic headless CI has TCC or GUI readiness |
| **D: supervised hardware/manual** | Before releases and platform expansion | Real grants/revocation, lock/sleep/login, multi-monitor/IME, optional audio/HDR, signing/upgrades and supported diagnostics |

Keep deterministic seeds and a rotating adversarial set. Record sample count and p50/p95 per stage; establish numeric SLOs from baseline measurements. Do not mask a failure with repeated reruns: retain first failure, diagnosis and any changed environment. Limited reruns investigate flakiness; they do not erase evidence.

Release an operation only when required positive cases pass in its advertised matrix, expected-negative cases refuse truthfully, no wrong-target or false-success defect remains, and cleanup/evidence/media validation succeeds. Unsupported/blocked variants reduce the published capability matrix. A finite suite cannot prove universal macOS control; publish known gaps, exact qualified routes and the concrete recovery behavior users can rely on.
