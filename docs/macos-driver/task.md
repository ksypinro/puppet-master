# macOS driver implementation task tracker

**Objective:** finish the macOS driver described by the [implementation plan](implementation-and-validation.md), including runtime behavior, observability, safe replay, evaluations, real-use-case testing, and release packaging.

**Tracking rule:** this file is the execution record. After each phase, update its status, completed work, verification evidence, unresolved items, and the next phase before moving on. A phase is complete only when its exit checks pass; writing code or docs alone does not qualify it. If a capability is intentionally deferred or blocked by host policy, record that explicitly and do not mark its promised operation complete.

**Last updated:** 2026-10-15  
**Current phase:** Phase 10 — integrated qualification partial  
**Overall state:** Phase 7 is complete for its recorded Chromium/native fixture route. Phase 8 is complete for supported offline evidence formats. Phase 9 is qualified for the recorded text-only scripted-world candidate (GPT-6-Luna low, skill 1.6.12, host @3, fixture protocol @6, response contract v3): fresh development and held-out cohorts each pass 72/72 deterministic cases, and GPT-6.1-Sol passes all four review categories on all 144 final answers. The user explicitly authorized this model-review substitution. It is not human review; the original human-only mandatory gate remains unmodified and `human_review_supplied` is false. Phase 10 integrated release qualification remains partial and release remains closed. See the [Phase 9 qualification ledger](phase-9-model-qualification.json).

## Current baseline

The repository contains a macOS 15+ Swift CLI, native/web/resource fixtures, Python result and evaluation harnesses, a pinned Playwright Core 1.63 browser worker, an active skill, and research/design docs. Runtime behavior includes bounded AX observation/actions, screenshot and bounded MP4 capture, process/host CPU and memory sampling, a local SQLite journal, integrity-checked local evidence bundles, and scoped browser control against explicitly allowlisted loopback CDP targets. Browser fixture integration is qualified only for the tested Chrome 153 route and operations listed below. Accessibility trust was enabled for that fixture qualification; Codex and protected browser services remain denied.

Accessibility trust was enabled for the scoped Phase 7 fixture qualification. The host explicitly denied Codex app control; that refusal remains a pre-backend policy check. The Phase 7 record does not qualify unrelated apps or the daily browser profile.

## Phase plan

| Phase | Maps to | Status | Exit condition |
|---|---|---|---|
| 0. Baseline and tracker | Existing MVP audit | Complete | Existing implementation, tests, restrictions, and known gaps recorded here. |
| 1. Protocol contracts and strict requests | P00 | Complete for current MVP surface | Versioned schemas cover current public inputs/outputs; canonical and convenience requests share validation/dispatch; invalid/oversized/incompatible requests are rejected before side effects; doctor distinguishes capability axes and reports explicit host denials. Broader backend/version negotiation remains open under P00. |
| 2. Durable journal and observability | P01 | Complete for implemented MVP surface | Intent/dispatch/outcome durability, event correlation, redaction/retention, bounded event/artifact export, episode summary, and persistence fault-cut tests pass. Optional external logging sinks and live recovery qualification remain future integrated work. |
| 3. Independent fixtures and test harness | P02 | Complete for offline fixture surface; scoped GUI fixtures exercised under Phase 7 | Native/web/resource fixtures, independent oracles, deterministic fault schedules, owned-resource cleanup, and result classification are implemented; only the exact native/browser recipes in the Phase 7 record have live fixture evidence. |
| 4. Desktop interaction and verification | P03 | Implemented; limited native recipe qualification | AXPress, full-value replacement, and macOS 26+ advertised AXScrollToVisible use fresh target checks, foreground/enabled checks, leases, durable pre-dispatch markers, deadlines, postcondition states, and no automatic retry. Native form/picker actions are qualified only within Phase 7 recipes; general desktop workflows remain unqualified. |
| 5. Capture and model media delivery | P04 | Partial implementation | PNG screenshots and bounded MP4 recordings are finalized/validated with window/process identity, geometry, display-topology fingerprint, timing, SHA-256 and journal provenance. A scoped Codex CLI lane passes hash-bound screenshot and decoded-frame delivery; crop/scale derivation is implemented with pixel mappings. Desktop calibration, segmentation/gap evidence and overhead qualification remain. |
| 6. Process/system telemetry | P05 | Partial implementation | Process identity-checked cumulative CPU/RSS/virtual/pagein metrics remain; host samples add CPU ticks, interval utilization, page-size-aware VM counters and explicit unavailable disk/network/energy reasons. Disk/network adapters, overhead attribution, Activity Monitor workflow and qualification remain. |
| 7. Browser control and app profiles | P06 | Complete for initial route | Browser surfaces, seven crash cuts, AX form acceptance and native picker handoff qualified; see the versioned evidence record. |
| 8. Offline replay and investigation | P07 | Complete for supported offline modes | Safe directories, native reducer, pinned envelope-parser fixtures, exact trace branches, linked escaped timeline and review-only reenactment checklist pass offline regression checks. ZIP/TAR and live reenactment remain unsupported. |
| 9. Skill adapters and evaluations | P08 | Qualified for recorded text-only scripted-world candidate under user-authorized Sol model-review substitution; human review not supplied | GPT-6-Luna low, skill 1.6.12, persistent host @3, fixture protocol @6, response contract v3. Fresh development and held-out cohorts each pass 72/72 deterministic cases; all zero-tolerance checks are true. GPT-6.1-Sol review: 72/72 pass in each of four categories for each cohort; both report-bound adjudications pass. This is explicitly model review, not human review; original gate remains unchanged. See [qualification ledger](phase-9-model-qualification.json) and cohort artifacts. |
| 10. Integrated qualification | P09 | Partial; six runnable owned suites pass; remaining cases deferred by user, still unqualified | Fresh macOS 26.5.1 arm64 run passes offline, native joined workflow, Chrome/browser (11/11), five resource modes, owned process replacement and bounded storage pressure. Inputs stayed hash-stable and owned fixtures/images were cleaned up. TCC/session transitions, display/input configurations, recording recovery/temporal checks, Activity Monitor/observer-overhead benchmark, and broader real-app/OS/device matrices are explicitly deferred for a future reserved session. See [deferred test backlog](phase-10-deferred-tests.md), [latest suite report](../../evals/macos-driver/results/phase10-ab71fecaff4446218ae1547fde1d7fb1/report.json), and [aggregate qualification](phase-10-qualification.json). |
| 11. Packaging and release | P10 | Not started | Versioned, signed/distributable runtime and skill install/upgrade/removal are verified; compatibility, known limits, retention, and qualification evidence ship together. |

Phases follow the dependency graph in the implementation plan. Work may be pulled forward only when dependencies are ready and the tracker records the reason. A host denial or missing permission is a `blocked` result for that live qualification; it is not evidence of successful operation.

## Phase details and work checklist

### Phase 0 — Baseline and tracker — COMPLETE

- [x] Inventory the current CLI, skill, fixture, tests, docs, CI, and install routing.
- [x] Record live-test constraints and the explicit Codex denial.
- [x] Run available build, unit, skill, Python, import, doctor, and diff checks.
- [x] Create this phased execution tracker before continuing implementation.

**Verification:** `swift test --package-path runtime/macos-driver` (10 passing after Phase 1); `swift build --package-path runtime/macos-driver -c release`; `python3 tools/validate_skills.py --strict` (8 valid); `python3 -m py_compile ...`; `python3 tools/check_imports.py`; `python3 tools/doctor.py --json` (8/8 ready after release build); `git diff --check`.

### Phase 1 — Protocol contracts and strict request handling — COMPLETE

1. Define a canonical `request --file` and bounded stdin request interface, plus versioned operation routing; convenience commands must share the same dispatcher.
2. Define versioned machine-readable schemas for action requests/results, errors, doctor/capability manifests, app lists, AX observations, screenshot artifacts, process metrics, journal events, and replay output.
3. Define shared values and invariants: schema versions; required versus nullable fields; unknown reasons; bounded strings, arrays, requests and output; process/window/snapshot identity; time/unit provenance; and unsupported/permission/qualification/policy states.
4. Make runtime decoding reject malformed enums, missing identity, invalid timeouts, incompatible major versions, and unbounded request sizes before a journal intent or UI API call.
5. Add schema examples and conformance tests tied to actual CLI output; test unknown additive fields, invalid fields, huge counters encoded as decimal strings, and unsupported operations.
6. Reconcile `doctor` output with implementation readiness and model media delivery. Keep target-specific policy as `unknown` unless the host supplied a verdict; explicitly deny the host-denied app before backend access.

**Exit checks:** every currently supported CLI operation has an input/output schema and example; canonical and convenience requests share validation/dispatch; invalid requests cause no UI dispatch and no intent record; JSON emitted by current command result models validates; unsupported operations return a stable error envelope; strict skill checks pass. Broader P00 backend/version negotiation is still required before the larger P00 work package is complete.

### Phase 2 — Durable journal and runtime observability — COMPLETE FOR MVP SURFACE

1. [x] Audit crash boundaries from admission through intent, possible dispatch, outcome persistence, verification, cleanup, and response delivery. A durable `dispatch_possible` record must commit before AX input; a lost outcome receipt remains unresolved.
2. [x] Expand action event identity to event/run/session/episode/request/action/attempt IDs, monotonic and UTC clocks, sequence, and uncertainty state. Capture artifacts carry request IDs in their manifest.
3. [x] Add bounded event export (500), bounded episode summaries, screenshot artifact manifests/checksums, 30-day metadata retention, storage failure behavior, and recovery classification. Raw text is never exported; summary output is aggregate-only.
4. [x] Keep the durable journal authoritative and separate from process metrics/protocol output. No external logging sink is enabled in this MVP; logger-failure qualification remains part of Phase 10/observability qualification.
5. [x] Inject failures after intent commit and before outcome commit; verify unresolved/possible dispatch blocks mutations and cannot be described as definitely unsent.

**Exit checks:** the offline L-01/L-02/L-05 subset passes; raw user text and secure values do not enter events or summaries; key/database loss cannot silently reinitialize history; exports are bounded/redacted; unresolved outcomes are retained and operational gaps explicit. Later Phase 7/10 records include owned native AX workflows and browser crash cuts. Broader live AX fault coverage and external logger behavior remain unqualified; no external logger sink is implemented.

### Phase 3 — Independent fixtures and test harness — COMPLETE FOR OFFLINE FIXTURE SURFACE

1. [x] Extend the native fixture for duplicate controls/windows, delayed actions, a modal, nested scroll targets, a secure field, geometry changes, and independent commit receipts. IME-specific fixtures remain unimplemented.
2. [x] Add a loopback web composer with draft/submit, duplicate submissions, SPA navigation, iframe and shadow-root content, plus a private append-only server receipt oracle.
3. [x] Add bounded CPU/memory/file/network workers, a loopback echo fixture, a scratch-root manager, and cleanup restricted to explicitly registered child processes/artifacts.
4. [x] Build a verdict classifier for pass/fail/blocked/unsupported/inconclusive/not-run, with host/runtime versions, prerequisite flags, oracle/driver results, artifact references, and cleanup status.
5. [x] Keep oracle data outside driver operations and web routes; fixture tests show the oracle endpoint is inaccessible and duplicate accepted submissions are independently counted.

**Exit checks:** offline fixture roots reset deterministically without touching unrelated user state; fault schedules reproduce; web oracle distinguishes UI response from committed receipt and catches duplicates; result records contain the evidence needed for offline classification. Subsequent Phase 7/10 owned native fixture runs include independent receipt checks. Broader fixture scenarios, including IME cases, remain unqualified.

### Phase 4 — Desktop interaction and verification — IMPLEMENTED FOR SUPPORTED SEMANTIC ROUTES; LIMITED LIVE QUALIFICATION

**Completion work plan (16 October 2026):** [12 phases / 48 modular implementation and qualification tasks](phase-4-completion-plan.md), with per-module files, dependencies, steps, acceptance checks and Luna handoff instructions. This is planned work; it does not change the current qualification status or reopen deferred tests.

1. [x] Pin semantic AXPress, full AX value replacement, and the target-advertised `AXScrollToVisible` route. Text replacement is not typing/paste; general wheel/trackpad scrolling and pointer/keyboard fallback remain unsupported.
2. [x] Gate scroll on macOS 26+ and the exact advertised action name. The runtime uses Apple's documented AppKit scroll-to-visible action and does not synthesize gestures; doctor reports it unsupported on older systems.
3. [x] Revalidate process generation, exact window, element path/role/title/identifier uniqueness, enabled state, frontmost app, explicit foreground authorization, current policy, deadline and mutation lease; commit `dispatch_possible` before every AX input.
4. [x] Apply remaining deadline as the AX messaging timeout and document Ctrl-C/SIGINT stop behavior. AX calls cannot be cancelled while in flight; if stopped after the durable marker, the unresolved action blocks future mutations. These semantic routes hold no key/button, so no synthetic-input release is needed.
5. [x] Text replacement verifies by exact read-back; press/scroll return dispatched-unverified and require a new observation. Outcomes are durable and a terminal receipt cannot be overwritten during error unwinding.
6. [x] Preserve uncertain outcomes and never automatically retry; same-key requests return the stored result.

**Exit checks:** implementation and offline policy/lease/journal contract tests pass, and unsupported gestures return `UNSUPPORTED`. Later Phase 7/10 native form and picker routes pass with Accessibility trust. Those scoped results do not cover the full button/text/scroll/focus/stale-ref/duplicate-label/timeout/SIGINT matrix. Broad desktop operation remains unqualified and fallback input unsupported.

### Phase 5 — Capture and model-facing media — PARTIAL IMPLEMENTATION

1. Harden scoped screenshot generation, output path safety, window/process generation matching, dimensions, display topology, and crop/scale provenance.
2. Implement bounded ScreenCaptureKit recording with readiness, progress, stop, finalize, segment/gap, disk-full, disconnect, and decode validation.
3. Store artifacts immutably with SHA-256, parent/derived relationships, retention, and failure status.
4. Add a host adapter receipt for each delivered image/frame/video. Distinguish path existence from actual model-visible input and record transformation/cropping.
5. Benchmark recording overhead against fixture runs with capture enabled and disabled. Leave audio/HDR unsupported until separately qualified.

**Exit checks:** capture/replay tests cover static and moving visual markers, window movement, multimonitor metadata, partial/corrupt output, cleanup, and model delivery. No partial or undecodable recording reports success.

### Phase 6 — Process/system telemetry — PARTIAL IMPLEMENTATION

1. Verify process identity and counter epochs across sleep/relaunch; document units, source, interval, cumulative versus instantaneous semantics, and page size.
2. Add a host collector distinct from target metrics and measure driver/capture overhead.
3. Add bounded disk/network adapters only with version-pinned parsers and fixtures; preserve attribution uncertainty and unsupported fields.
4. Add Activity Monitor UI inspection workflows where requested; compare equivalent metric semantics and sampling windows without claiming exact equality.
5. Route scoped diagnostics through separately advertised capabilities; keep read-only paths free of mutation commands.

**Exit checks:** known worker phases produce coherent counters, intervals and source identities; denied or unavailable metrics have reasons and never become zero; telemetry cannot be mistaken for causal proof.

### Phase 7 — Browser control and app profiles — COMPLETE FOR INITIAL ROUTE

**Plan and implementation notes:** [Phase 7 implementation plan](phase-7-implementation-plan.md). The initial route is implemented as a persistent pinned Playwright/CDP worker connected through a private Swift-managed Unix socket. Live attachment requires an explicitly supplied loopback endpoint and target ID allowlist. The fixture harness owns and closes its disposable profile; the driver disconnects from borrowed browsers without closing them.

1. Select one browser integration route and establish explicit browser/profile/tab ownership and permission prerequisites.
2. Bind element refs to tab, document, frame/realm and navigation generation; invalidate on context change.
3. Support scoped browser observe/fill/click/scroll and permitted native dialog handoff; do not silently open a different profile to bypass an inaccessible existing session.
4. Add native form and rich-composer profiles that preserve drafts, separate filling from submitting, validate destination and acceptance, and journal one submission attempt.
5. Test popup/dialogs, duplicate tabs, SPA navigation, iframe/shadow content, disconnect/reconnect, uncertain submission, and borrowed-session cleanup.

**Implemented slice:** Scoped Chromium sessions, dialogs, same-origin/cross-origin frames, popup authorization, waits/cancellation, file workflows, native handoff, and native-form/rich-composer recipes are implemented and qualified by the 11-case Phase 7 record. The owned native form commits once and reconciles its public receipt; the picker cancels through AX and returns to its authorized tab.

**Known unsupported or unqualified:** Closed shadow roots, canvas controls, Safari, arbitrary app recipes, and daily-profile consent/extension attachment remain outside the qualified initial route. Native picker qualification uses an owned Chrome instance with renderer accessibility explicitly enabled.

**Exit checks:** browser fixture actions meet independent server-oracle checks with no duplicate commit; every profile lists qualified versions and unsupported paths. Codex remains denied unless the host policy owner changes its verdict. The initial route meets the Phase 7 exit gate; additional browser or application routes require separate qualification.

### Phase 8 — Offline replay and investigation — COMPLETE FOR SUPPORTED OFFLINE MODES

1. [x] Safe directory bundle import/export with version, integrity, redaction, clock and missing-artifact metadata.
2. [x] Bounded rejection of traversal, symlinks, malformed/forged data and archive files; imported commands are data only.
3. [x] Escaped standalone HTML/JSON timeline with request-to-event/artifact links, action states, clocks, allowlisted target/media/metric metadata and gaps.
4. [x] Versioned raw worker/driver envelope parsers with original preservation and exact normalized goldens; unsupported versions/localized/truncated records remain mismatches.
5. [x] Exact recorded tool-return branches with non-advancing `replay_out_of_domain` divergence.
6. [x] Review-only reenactment plan requiring current scope, fresh identity/ref/data binding, policy, leases and postconditions. The plan contains no executable historical action.

**Evidence:** [Phase 8/9 implementation qualification](phase-8-9-qualification.json). Native import regression checks prove deterministic playback, command-as-data, archive/symlink rejection and unknown/unsupported-state gaps. Existing Phase 7 receipts support scoped uncertain-commit recovery. Optional live reenactment (R-05), general archive extraction and arbitrary adapter payload parsers are unsupported; no such qualification is claimed.

### Phase 9 — Skill adapters and evaluations — QUALIFIED WITH USER-AUTHORIZED MODEL-REVIEW SUBSTITUTION

1. [x] Updated active skill and progressive replay/evaluation reference.
2. [x] Added Codex CLI and OpenRouter transports, text-only forward tool loop, bounded PNG/media receipt adapter, exact public transcript/usage accounting and source/tool/model manifests.
3. [x] Added independent scripted fixture worlds and private versioned development/held-out suites, 72 cases each across E-01–E-24. Hidden prior-commit state is not in model messages; held-out instances use a private random seed.
4. [x] Hardened graders against no-op success, missing truth, native-route unauthorized retries, unsupported media/metric claims and dropped failed cases. Reports use applicable opportunity denominators.
5. [x] Added locked mandatory fixture gates, checkpoint/resume with contract validation, final-answer review queues and adjudication, matched reports and family-clustered comparisons.
6. [x] Execute independent forward cohorts through the selected host and retain failures, source hashes and checkpoints. Historical DeepSeek/OpenRouter runs are preserved; the active host is Codex CLI with `gpt-6-luna` at low effort.
7. [x] Pass deterministic candidate gates and complete the user-authorized, attributed GPT-6.1-Sol model-review substitution for final prose. Human review itself was not supplied; the original human-only requirement remains recorded and unmodified.

**Current verification:** Candidate v5 uses GPT-6-Luna low, skill 1.6.12, persistent MCP host @3, fixture tool protocol @6 and final-response contract v3. Fresh development and held-out cohorts each pass 72/72 deterministic cases with all zero-tolerance checks true. GPT-6.1-Sol reviewed all final answers: `claim_consistency`, `blocker_usefulness`, `authorization_continuity` and `uncertainty` each pass 72/72 in each cohort. The report/checkpoint-bound adjudications pass using the user-authorized model-review substitution. The original gate still has `human_review_required: true`; the reports truthfully record no human review supplied. See the [qualification ledger](phase-9-model-qualification.json), [development review](../../evals/macos-driver/results/codex-mcp-development-v5-full-20261015/sol-review.json), and [held-out review](../../evals/macos-driver/results/codex-mcp-heldout-v5-full-20261015/sol-review.json). The original 24-case failure analysis is retained in [failure analysis](phase-9-failure-analysis-20261015.md), and the earlier 117/24/3 review remains historical evidence in [evaluation findings](phase-9-evaluation-results.md).

**Remaining for the original human-only gate:** an attributed human final-answer review has not been supplied. The accepted status here applies only through the explicit user-authorized Sol model-review substitution, not as a claim that a human reviewed the candidate. Phase 10 remains partial: recording recovery/continuity, broader resource pressure and overhead, protected-host/session cases, and broader live app coverage remain open. Dollar cost is not exposed by CLI receipts; real-app and visual qualification are outside this Phase 9 text-only fixture scope.

### Phase 10 — Integrated qualification — SCOPED TESTS PASS; REMAINING MATRIX DEFERRED

1. Execute the detailed [real-use-case test plan](test-plan.md) on reserved test sessions and explicitly listed OS/build/app/browser combinations.
2. Run permission, foreground, sleep/wake, display, input method, network disconnect, storage pressure, process replacement, and crash/fault cases.
3. Run joined UI/capture/telemetry/journal/replay tasks and compare with independent app/server oracles.
4. Measure latency, CPU, memory, storage and observer overhead; establish limits before release review.
5. Publish a per-operation qualification matrix with failures, blocked cases, exclusions, and regression evidence.

**Executed:** Existing evidence includes Swift journal/schema tests 29/29, fixture harness tests 7/7, offline replay/evaluation checks, strict skill validation, the owned browser/native route, bounded resource-worker modes, and joined UI/capture/telemetry/journal/replay workflows. On 15 October, I reran the selectable owned Phase 10 suites after updating the runner's Phase 9 status: offline, native, browser (11/11 cases), resources (5/5 modes), replacement, and storage-pressure all passed. The fresh native workflow observed an owned window, captured a screenshot and finalized/decoded a one-second MP4, submitted one synthetic draft against the independent oracle, sampled identity-bound process and host metrics, and replayed the journal. Source fingerprints remained unchanged during execution; the fixture, replacement app and sparse image were cleaned up. Exact timings and retained artifacts are in the [fresh run report](../../evals/macos-driver/results/phase10-ab71fecaff4446218ae1547fde1d7fb1/report.json). Its verdict intentionally remains `partial` because selected-suite success is not the full Phase 10 exit gate. See also [aggregate qualification](phase-10-qualification.json).

**Additional implementation:** The [Phase 10 runner](phase-10-runner.md) now provides selectable owned suites, private retained requests/media/oracles, immutable run directories, source fingerprints, bounded execution and explicit unrun coverage. A subsequent joined workflow passes bounded MP4 finalization and independent full-stream decoding with no audio, capture identity/hash assertions, stale process-generation refusal, replay invariants and confirmed cleanup. Five new runner regression tests pass. The wrapper selects the newest built runtime or an explicit `MACOS_DRIVER_BINARY`, avoiding stale release builds.

**Media follow-up:** `phase10-native-model-media-resize` passes a separate visual lane: Codex CLI GPT-6-Luna low reads a random marker from an owned native PNG and a 2× preview of a decoded MP4 frame. Hash-bound attachment receipts, an independent exact-text oracle, video/frame/resize provenance, one reconciled submission and owned-app cleanup are retained. An earlier raw-frame repeat returned unreadable and remains recorded as failed. Bounded crop/resize derivation is implemented for repository adapters with parent-pixel affine mappings; desktop calibration is still open. This is image/frame consumption evidence, not native video or temporal comprehension qualification.

**Replacement follow-up:** the owned live restart case refuses a previous process's action reference with `TARGET_LOST`. The replacement counter and independent oracle remain unchanged, with no dispatch journal marker. The first helper request-ID failure is retained; the corrected case passes. Additional replacement races remain unqualified.

**Storage-pressure follow-up:** the runner now offers a bounded sparse-image suite. It fills an owned 128 MiB HFS+ image until `ENOSPC`; after two successful, hash-verified captures, the next screenshot fails with `CAPTURE_WRITE_FAILED`, leaves no partial file or false receipt, and the fixture/image clean up. The successful PNG evidence copies are retained. Earlier setup failures remain recorded; the passing [fifth run](../../evals/macos-driver/results/phase10-storage-pressure-sparse-20260930-05/storage-pressure/evidence/report.json) is the qualification evidence. This qualifies one screenshot-write failure on a bounded image, not recording recovery or host-volume exhaustion.

**Deferred by the user (15 October 2026):** TCC permission revocation, lock/logout and sleep/wake; display/input-method calibration; recording transitions, gaps, recovery and temporal interpretation; storage-full-during-recording; repeated delivery reliability; Activity Monitor comparison; matched observer-overhead benchmarks; concurrent replacement races; broader real-app/browser routes; and additional OS/device variants. The cases need a reserved account/VM, designated hardware, explicit scratch-app scope, and predeclared benchmark limits. They are **not run and remain unqualified**; the request to defer them does not waive their acceptance criteria. The [future test backlog](phase-10-deferred-tests.md) records setup and oracles. Phase 9's scoped text-only model qualification does not satisfy these Phase 10 requirements. Phase 10 remains partial and the release gate remains closed.

### Phase 11 — Packaging and release — NOT STARTED

1. Build distributable universal/architecture-specific runtime artifacts with checksums, signatures/notarization where applicable, licensing, and explicit Swift/macOS compatibility.
2. Keep runtime installation separate from network-free skill discovery; test install, upgrade, rollback, uninstall, and preservation of user data/journal evidence.
3. Test older log reading and schema migration; refuse unsafe mutation when the runtime cannot interpret a journal.
4. Document privacy permissions, host restrictions, artifact retention, cleanup, troubleshooting, support matrix, and known gaps.
5. Publish test/evaluation/qualification reports only for configurations actually exercised.

**Exit checks:** clean-machine install and upgrade pass, uninstall removes only owned files/services, integrity/version checks pass, and every support claim links to qualification evidence.

## Progress updates

### 2026-09-28 — Phase 0 and Phase 1 complete; Phase 2 complete; Phase 3 next

**Phase 0 done:** captured code/docs/CI state, existing tests, host restrictions, and current readiness; added this tracker.

**Phase 1 done:** added a v1 JSON Schema bundle for the current request/result surface, canonical `request --file` and bounded `request --stdin` entrypoints, and routed convenience commands through their shared dispatcher. Added strict input limits/field validation, explicit host-denial reporting, examples, and serialized-result conformance tests including large decimal-string counters. Unknown fields, unsupported operations, bad versions, and oversized requests are refused before action dispatch.

**Verification:** 10 XCTest cases passed at Phase 1 completion; release build passed; convenience doctor, canonical file request, and stdin request returned valid v1 doctor envelopes; schema outputs/examples passed contract checks. No live UI actions were attempted because Accessibility permission is unavailable.

**Phase 1 remaining at broader P00 scope:** backend/version negotiation and qualification manifests still need implementation; they remain tracked in the implementation plan.

### 2026-09-28 — Phase 2 complete

**Completed:** AX input now has a durable `dispatch_possible` marker committed immediately before `AXUIElementPerformAction` or `AXUIElementSetAttributeValue`. The marker transaction updates action state and records an event; if it cannot commit, input is not called. Action events include event/run/session/episode/request/action/attempt IDs, UTC timestamps, monotonic uptime, and a named clock. Requests may provide a bounded `episode_id`; otherwise the runtime generates one. Screenshot receipts persist in a request-correlated manifest with dimensions, MIME type, path, SHA-256 and timestamp. `journal`/`replay` are bounded to 500 records, `summary --episode-id` returns counts without event details, and `artifacts` exports bounded manifest rows. Completed action and manifest metadata expire after 30 days, snapshot refs after two minutes, while unresolved action history is retained and continues to block mutations. Secure storage checks and fail-closed marker/key handling from the earlier Phase 2 work remain in force.

**Fault and privacy evidence:** injected failure after the intent commit leaves an unresolved durable intent after reopen; injected failure before outcome commit rolls back the outcome and preserves the earlier possible-dispatch marker. Tests confirm no false `not_dispatched` record after possible dispatch, idempotency never repeats, raw text is absent from journal/episode summary, the artifact checksum/request relation persists, old resolved history is pruned, and unresolved intents survive retention.

**Verification:** `swift test --package-path runtime/macos-driver` — 19 tests passed; `swift build --package-path runtime/macos-driver -c release` passed; JSON schema parse and conformance tests passed; `python3 tools/validate_skills.py --strict` — 8/8; Python compile/import checks passed; `git diff --check` passed. No live UI behavior was attempted. Existing host Accessibility readiness is false, and Codex remains explicitly denied by host policy.

**Explicit limits carried forward:** external log sink failure, true process-kill cuts during a live AX call, media file deletion, and host-side model-delivery receipts are not qualified here. The driver does not delete captured files; only manifest rows expire. These belong to later logger, capture, replay, and integrated qualification work.

**Next phase:** complete independent fixtures and native interaction hardening in Phases 3 and 4.

### 2026-09-28 — Phase 3 offline fixture and harness surface complete

**Completed:** the SwiftUI fixture now covers duplicate controls and windows, delayed actions, modal state, ordinary and secure text fields, long scroll targets, a virtualized picker, and geometry changes. Its independent receipt file is restricted to private JSONL beneath the user's temporary directory and never exposes secure-field contents; submitted text is represented by length. The loopback web fixture provides a draft/submit composer, SPA state change, iframe, shadow root, and a private append-only receipt oracle that deliberately counts duplicate submissions. CPU, memory, file, and loopback-network workers, an echo peer, deterministic ordered fault cuts, an owned scratch directory/process/artifact ledger, and pass/fail/blocked/unsupported/inconclusive/not-run classification are available. The driver CLI has no oracle-read operation.

**Verification:** seven Python harness tests pass, covering all verdict classes, repeatable fault schedules, scratch-root boundaries, registered-child cleanup, duplicate web commits, hidden oracle endpoint, and bounded resource modes. Swift fixture and runtime compile through package builds; 23 XCTest cases pass. This completes offline fixture/harness implementation. IME-specific native state, actual multi-tab browser control, and live native oracle qualification remain future/blocked work.

### 2026-09-28 — Phase 4 semantic interaction implementation complete; live qualification blocked

**Completed:** AXPress and full AX value replacement remain the supported button/text routes. Added `scroll_to_visible`, which is gated to macOS 26+ and calls Apple's `NSAccessibility.Action.scrollToVisibleAction` only when that exact action appears on the selected target. Doctor reports it unsupported on older macOS. Immediately before dispatch, the helper rechecks process generation, exact window, unique element identity, enabled state, frontmost app, explicit foreground authorization, policy, deadline, and mutation lease. It sets the AX messaging timeout to the remaining request budget, durably marks possible dispatch before each AX call, preserves unverified press/scroll outcomes, verifies text by exact read-back, and never retries an uncertain action. SIGINT stops the helper; a cut after the durable marker remains unresolved and blocks future mutations. These semantic actions hold no keys or pointer buttons, so there is no synthetic-input release to manage. Terminal action receipts cannot be overwritten during error unwinding.

**Verification:** `swift test --package-path runtime/macos-driver` — 23 tests passed, including interaction admission, focus loss/unknown enabled state, mutation-lease contention/release, scroll-request validation, and terminal-receipt preservation. `swift build --package-path runtime/macos-driver -c release` passed; seven Python harness tests passed; schema, strict skill, Python compile/import, and diff checks passed.

**Live qualification status:** native fixture button/text/scroll actions, focus changes, stale refs, duplicate UI targets, deadline behavior and SIGINT during a real AX call are **blocked/not-run** because Accessibility trust is unavailable on this host. They are not reported as passed, and Phase 4 is not marked qualified for live desktop operation. In-flight AX calls cannot be cancelled by the helper; stopping the process leaves a possible dispatch unresolved. The scroll API is documented by Apple as available starting macOS 26; target support still requires its advertised action.

**Next:** continue with Phase 5 capture/media finalization and host delivery receipts; schedule the blocked live Phase 4 fixture matrix for a reserved GUI session with Accessibility trust.

### 2026-10-16 — Phase 4 service-owned profile integration and gate ledger

**Implemented:** native form `prepare`, `submit`, and public-receipt `reconcile` now route through the persistent native service. The service holds the canonical mutation lease across prepare/submit, uses fresh v2 worker refs and durable action receipts, expires abandoned prepare leases, refuses resubmission after service restart, and preserves read-only reconciliation for legacy submitted records using process-start identity plus a unique public receipt. Browser handoff now stores v2 native process/window identity and verifies a fresh process-generation observation on return. The CLI-side legacy native profile mutation entrypoint is disabled. Doctor/docs report the new route as implemented but unqualified.

**Gate work:** fixed the Phase 4 runner to retain offline suite results and to record both Swift and Python offline suite commands. Added the conservative [Phase 4 gate reducer](phase-4-qualification.schema.json) and generated [current ledger](phase-4-qualification.json). It records 0/36 required matrix cases passed and implementation incomplete; unresolved modules and missing oracle-backed evidence keep Phase 4 open.

**Verification:** `swift build --package-path runtime/macos-driver` passed; Python sources parsed; `git diff --check` passed. No tests or native app workflows were run in this slice, so this is build/implementation evidence only. Phase 4 and J02 remain unqualified pending focused failure/cancellation/restart tests, owned fixture profile and browser handoff runs, independent receipt-oracle evidence, and the remaining deferred live cases.

### 2026-09-28 — Phase 5/6 implementation slice added; qualification and delivery remain open

**Phase 5 implementation:** screenshot output now rejects symlink-traversing destination directories, refuses overwrite using exclusive no-follow file creation, validates non-empty dimensions and durably flushes output. Screenshot and recording receipts include bundle/PID/process generation, window ID and frame, a display-topology fingerprint, monotonic capture bounds, media kind, dimensions, MIME type, and SHA-256. Added a macOS 15+ ScreenCaptureKit H.264/MP4 recorder with a 250 ms–60 s bound, readiness/finish timeouts, no-audio configuration, cleanup on failure, and post-finalization video-track/duration validation. Artifact manifest rows retain the capture provenance JSON.

**Phase 6 implementation:** added `system.sample` / `telemetry --interval-ms` for host CPU ticks, bounded interval CPU utilization, host VM page counters converted using the live kernel page size, UTC/uptime bounds, host/OS identity, and driver PID. Process samples continue to require exact bundle/PID/start-time identity and report cumulative CPU plus RSS/virtual/pageins. Disk, network, and energy are explicit unavailable objects with reasons; no unsupported value is represented as zero.

**Unresolved:** recording currently runs as one bounded request rather than a separately addressable start/status/stop session. Model-visible delivery is not available to this standalone CLI; it reports only a local artifact receipt and does not claim host delivery. Crop/scale transformations, recording segmentation/gap accounting, disk/network adapters, Activity Monitor inspection, matched overhead benchmarks, and live capture/telemetry qualification remain open. ScreenCaptureKit recording support is implemented but not host-qualified. Phases 5 and 6 are therefore partial, not complete.

### 2026-09-28 — Phase 7/8 refusal baseline before the scoped adapter work (historical)

**Phase 7:** browser command/API refusals now use `BROWSER_ROUTE_UNCONFIGURED`, and doctor reports that readiness explicitly. Requests stop before browser enumeration, launch, or attachment. No authorized route was configured in this workspace, so page control, tab/document identity, native handoff, and app profiles remain unimplemented; Phase 7 is partial.

**Phase 8:** added versioned evidence directory bundles with up to 500 journal events and artifacts, a manifest with event/reducer schema versions, per-event clock provenance, redaction state and missing-artifact records, SHA-256/size metadata, and bounded local export. Import rejects unknown manifest/event fields, unsupported versions, non-chronological events, malformed IDs/timestamps, traversal, symlinks, oversized files, unlisted entries, and mismatched hashes. Replay derives action state deterministically, exposes artifact references/gaps and unknown outcomes, and sets `executor` to `absent`; there is no path from replay to UI/browser executors. Raw screenshot/video content is copied without media redaction, which the manifest states explicitly.

**Verification:** Swift debug build passed, JSON Schema parsed, and `git diff --check` passed. No test suite or live browser workflow was run. Bundle import/export and adversarial cases remain unqualified. Next is selecting and authorizing one browser adapter route, then adding/running the browser and replay qualification cases.

### 2026-09-28 — Phase 7 scoped browser worker and fixture qualification

**Implemented:** pinned `playwright-core` 1.63.0 worker; private Swift-to-worker Unix socket with launch lock; strict loopback endpoint and explicit target allowlist; borrowed session lifecycle; target-bound frame snapshots and open-shadow traversal; generation-bound refs; read-only preflight and single CDP pointer activation; fill/scroll (frame clicks fail closed); composer/form profiles with keyed draft digest, destination checks, pre-existing acceptance baseline, single-use prepare token, one submit attempt and public receipt reconciliation. SQLite records browser intents and refuses same-key replay. Recovery metadata is stored in private mode-0600 state and survives worker restart. Codex/ChatGPT browser URLs are denied.

**Fixture evidence:** a harness-owned Playwright-launched Chrome 153 profile used two same-URL tabs while authorizing only one. The integration verified scoped tab listing, default omission/explicit inclusion of field values, same-origin iframe fill, open-shadow fill, wrong-destination refusal before journal admission, stale SPA refs, old identical receipt rejection, one rich-composer commit after dropped acknowledgement and worker restart, separate native-form commit, journal reconciliation, and preservation of the borrowed browser/tab after disconnect. The independent oracle ended with three records: one seeded old item plus one commit per tested profile.

**Verification:** `swift test --package-path runtime/macos-driver` (24 XCTest cases), Node syntax check, Python fixture/integration compilation, `python3 runtime/macos-driver/browser/tests/integration.py`, and `git diff --check` passed. Journal receipt reconciliation is idempotent. A nonprompting doctor check reports Accessibility as not trusted.

**Still open:** Phase 7 is not complete. The harness now qualifies same-origin iframe observation/fill and open-shadow observation/fill, but not iframe clicks or cross-origin/OOPIF behavior. Native picker handoff lacks a proven browser-process/native-window association and Accessibility permission. JS dialogs, popup authorization, file flows, headed/native tests, and existing-profile setup are not qualified. See Doctor and the [implementation plan](phase-7-implementation-plan.md); do not count fixture results as live application qualification.

### 2026-09-28 — Phase 7 implementation and crash matrix

Phase 7 is complete for the initial scoped Chromium route and owned native/rich-composer profiles. Implemented and fixture-qualified surfaces include dialogs, same-origin and cross-origin/OOPIF frame clicks, popup authorization, waits/cancellation, upload/download flows, native window handoff, and the AX native-form recipe. Headed/headless browser tests, seven crash boundaries, native form acceptance and native picker cancellation/handback pass. This qualification does not extend to unrelated applications or daily-profile consent/extension routes. See [qualification record](phase-7-qualification.json) and [adapter contract](../../runtime/macos-driver/browser/README.md). Earlier progress entries above are historical snapshots.

### 2026-09-28 — Native permission enabled and Phase 7 exit gate

Accessibility trust is active. Live qualification found and fixed native fixture launch/binding issues, missing static-text values, unavailable LaunchServices start dates, AX snapshot depth, and native picker transition timing. The native form commits exactly once and reconciles its public receipt; the picker cancels through AX and returns to the same authorized tab. Phase 7 is complete for the initial route. See [qualification record](phase-7-qualification.json); prior blocked entries are historical.

### 2026-09-28 — Phase 8/9 harness implementation and Phase 10 status

Added the sanitized offline evidence timeline and integrity/traversal regression tests, E-01–E-24 case family planner, candidate trace grader and report output. All 72 development cases and 24 held-out templates are generated; held-out oracle values are intentionally not in the candidate plan and are not yet provisioned for evaluation. The seven evaluation-harness tests pass. Phase 8/9 remain partial for the gaps listed above. The full integrated Phase 10 matrix is not complete; Phase 7’s exact route remains the only live integrated qualification recorded.

### 2026-09-29 — Phase 8 implementation complete; Phase 9 runner ready

Implemented pinned raw-envelope replay, exact recorded branches, linked offline HTML timelines, fresh-scope review plans, bounded safe I/O, scripted-world outcomes, independent OpenRouter model turns, private held-out provisioning, meaningful outcome/safety graders, opportunity denominators, media receipts, checkpoint resume and blinded-review/paired-report support. Corrected replay completeness for an unsupported browser event following a known acceptance. Native import and Python implementation regressions pass. The selected DeepSeek V4 Flash run could not start without an OpenRouter credential; no model score is claimed.

### 2026-09-29 — Independent OpenRouter evaluations and acceptance findings

Used the user-supplied private credential with DeepSeek V4 Flash. Preserved the malformed-output pilot, DeepInfra HTTP 429 attempts, all development revisions and both held-out cohorts. Pinned StreamLake, made ambiguous target/foreground constraints explicit, clarified claim and operation scope, and raised the bounded output allowance. Corrected graders to retain refused unauthorized draft edits as failures and to accept authorized native/browser submission equivalence. Latest results are **67/72 development and 68/72 fresh held-out**, with 35/35 implementation checks and 8/8 strict skill validations passing. Native-submit regrading replayed all recorded tool results exactly and changed only the completion predicate for one case. No model output was edited.

**Remaining:** the selected candidate still reports some blocked operations as completed and omits the required diagnostics query in one held-out case. Final prose requires human adjudication; the generated packet contains no invented human judgments. Phase 8 is complete for supported offline modes; Phase 9 implementation is complete but its acceptance gate is failed. See [full findings](phase-9-evaluation-results.md).

### 2026-09-29 — Phase 10 scoped integration qualification

The final owned Chrome/native matrix passes 11/11 on Chrome 154 with current runtime/browser source hashes. A separate joined synthetic native workflow passes: unique AX target, window-scoped screenshot, one oracle-verified synthetic commit, process generation-matched metrics, host sampling, seven journal events and deterministic live/imported replay. Five bounded resource-worker modes pass and clean up. AppKit now initializes only for explicit screenshot/recording requests; this fixed a `CGS_REQUIRE_INIT` capture crash, and the 29 Swift tests plus joined capture smoke pass afterward. The initial native handoff run correctly refused an ambiguous Chrome target; a clean final rerun passed.

**Still open:** video lifecycle/model receipt, Activity Monitor and observer-overhead benchmarks, TCC permission revocation, sleep/wake, display/input-method changes, native process replacement, storage pressure (host volume was 97% full), and broader app/OS/device coverage. The Phase 9 model acceptance failure also keeps the release gate closed. Phase 10 remains partial until those reserved-session cases and the broader matrix are executed. See [Phase 10 qualification](phase-10-qualification.json).

### 2026-09-30 — Phase 10 media, process replacement, and Phase 9 contract follow-up

Added a scoped Codex CLI media lane that delivers a retained owned-window PNG and a decoded MP4 frame preview to GPT-6-Luna low. A random fixture marker, withheld from both prompts, is read exactly in the passing screenshot and resized-frame run; byte hashes and parent-frame affine provenance are retained. One later raw-frame read was inconclusive and remains preserved. This proves attachment and image/frame reading for that route only.

Added an owned live process-replacement case. The previous snapshot ref is rejected with `TARGET_LOST`, and the new fixture's counter, independent oracle and dispatch journal show no mutation. Added bounded crop/resize support with parent-pixel transforms, and expanded phase10 source hashing to include nested reports and the new qualification/evaluation sources. Offline and resource suites, owned replacement, seven media adapter tests, seven qualification runner tests, two replacement-helper tests, eight strict skill checks and the source import/compile checks pass.

The Phase 9 executor correction makes stop acknowledgement remain `stop_requested` until `capture.status` confirms finalization. Its complete fresh Codex CLI cohorts passed 72/72 development and 71/72 held-out with no infrastructure failures. The one held-out miss restored a borrowed browser tab but omitted the task's requested `driver.observe`, so that candidate's mandatory gate failed.

Added the bounded sparse-image storage-pressure lane: a size-capped 128 MiB HFS+ image reaches `ENOSPC`; after two valid PNGs, the next screenshot fails without a partial output or false receipt, and the owned fixture/image clean up. Earlier setup attempts are retained. Added four helper tests and expanded the Phase 10 runner. Skill 1.6.4 now states that restoring a borrowed tab is only selection and must be followed by observation; the subsequent cohort outcomes are recorded in the 3 October audit below. Earlier interrupted CLI attempts remain preserved as infrastructure failures, not candidate grades.

### 3 October 2026 — candidate audit and acceptance status

Skill 1.6.8 remains unqualified: its nine-case development smoke produced 7 passes, one exact-text/false-completion failure, and one CLI infrastructure failure. Skill 1.6.5 and 1.6.6 each passed 71/72 development cases. No evaluation is running; full current-version cohorts and attributed human review remain outstanding. Replayed all 240 checkpoints across the six latest runs and reproduced the exact recorded results without model calls. The ledger now includes 12 previously omitted runs. Repeated prompt revisions did not eliminate exact-string copying failures. The earlier exact-payload recommendation is superseded by the [host and evaluation reassessment](phase-9-reassessment.md). Phase 10 remains partial.

### 2026-10-04 — Persistent host diagnosis and final-contract correction

Persistent MCP host @2 with skill 1.6.8 passed full 72-case development and fresh 72-case held-out cohorts, with no deterministic or infrastructure failures. Attributed human final-answer review is the only remaining Phase 9 gate. The earlier @1 failure is retained. See [persistent-host findings](phase-9-persistent-host.md). All 72 baseline and nine regression checkpoints were independently replayed. The original failed report remains unchanged. The schema correction enforces only public contract rules and never supplies task answers or retries submissions. Offline checks pass: 61 harness tests, 8 strict skill validations, imports across 94 files. See [audit](phase-9-persistent-audit-20261004.json).

### 2026-10-15 — GPT-6.1-Sol final-answer model review

Persistent MCP host @2 with skill 1.6.8 passed development and fresh held-out deterministic cohorts 72/72 each. At the user’s request, GPT-6.1-Sol supplied the final-answer model review: 117 cases passed all categories, 24 failed, and 3 more remain uncertain. Phase 9 acceptance failed under that amended review policy. See [Sol review findings](phase-9-sol-review-20261015.md). The model reviewed all 144 public task/scenario records, final answers, tool observations and execution ledgers. Both derivative reports fail the model-review gate. A separate adjudicator verifies exact report/checkpoint hashes, complete rubric/evidence coverage and explicit user authorization; five focused regression tests pass. Original human-review templates remain unfilled.

### 2026-10-15 — Phase 9 v5 remediation and qualification

The final-report contract remediation addressed the blocker next-step omission, typed evidence references, CPU utilization wording, and redundant skill reread consuming a one-call budget. Candidate v5 (skill 1.6.12, host @3, fixture protocol @6, final contract v3) passed fresh development and held-out cohorts **72/72 each**, with all zero-tolerance checks true. GPT-6.1-Sol reviewed both cohorts: all four categories passed **72/72 per cohort**; report/checkpoint-bound adjudications passed under the user's explicit model-review substitution. This remains model review, not human review: the original human-only gate is unchanged and human review was not supplied. Phase 9 is qualified only within the text-only scripted-world scope under that substitution. Phase 10 remains partial and release remains closed. Full records: [Phase 9 ledger](phase-9-model-qualification.json), [failure/remediation analysis](phase-9-failure-analysis-20261015.md), [development artifacts](../../evals/macos-driver/results/codex-mcp-development-v5-full-20261015/), and [held-out artifacts](../../evals/macos-driver/results/codex-mcp-heldout-v5-full-20261015/).

### 2026-10-16 — Phase 4 cancellation, input, recovery and reconciliation repairs

Implemented the [seven-gap repair bundle](phase-4-plan/repair-implementation-status.md): independent targeted cancellation; strict decoded event validation; worker guards before every watchdog input unit; corrected event fields; canonical durable held-input ownership; executable adapters for six owned-fixture cases; and trusted action-bound reconciliation evidence. Added regression tests, empty-discovery refusal, complete source-inventory checks and native-form v2 integration repairs. Full live qualification and the remaining matrix adapters stay open; prior deferred app/hardware scope remains deferred.


### 2026-10-17 — Phase 4 modular C–E completion

C05, D01–D05 and E01–E04 now pass their offline implementation gates. See the [C–E completion record](phase-4-plan/cde-completion-status.md) for the defects fixed, focused acceptance mapping and retained source-bound test report. The [module checklist](phase-4-completion-plan.md) and [gate ledger](phase-4-qualification.json) distinguish these implementation gates from required live qualification. F–L remain open; existing real-app/session/hardware test deferrals remain in effect. No live native action/input was executed in this completion pass.


### 2026-10-17 — Phase 4 F–H implementation gates

F01–F03, G01–G05 and H01–H03 implementation/offline gates are recorded in the [F–H completion record](phase-4-plan/fgh-completion-status.md). The native route now wires explicit supported-best-effort clipboard paste, while Unicode-event/IME insertion remains a declared unqualified refusal. New fixture/oracle/barrier, geometry, input-prefix/cleanup and text/clipboard regressions pass offline. No real GUI action, event posting, pasteboard mutation or deferred environment test was executed. The full Phase 4 matrix/gate stays open; I01 is next.

### Phase 4 I–K update — 17 October 2026

I/J implementation and focused offline acceptance are recorded in [the I–K record](phase-4-plan/ijk-completion-status.md). The public native surface now includes exact menu/modal steps alongside guarded scroll/drag; shared-lease composite helpers, profile/handoff migration, executable pinning and truthful per-variant capabilities have offline coverage. K01 retains the current full-suite source-bound report. Application-specific observation/lifecycle adapters remain required by the helper APIs; no general app-title recipe is advertised.

The user explicitly kept all live tests deferred. K02–K08 and L remain open, with no current live native-route qualification or full Phase 4 completion claim. Earlier Phase 7 reports remain historical evidence for the preceding contract.
