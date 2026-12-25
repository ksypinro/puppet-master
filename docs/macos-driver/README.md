# Building a model-independent macOS driver skill

Research and design, 27 September 2026; implementation, logging, replay and test plans updated 29 September 2026. **Status: partial implementation and qualification.** The runtime provides bounded Accessibility observation/actions, screenshots and bounded MP4 capture, a durable local journal, safe evidence bundles, process/host CPU and memory sampling, and scoped Chromium control. Phase 7 is fixture-qualified only for the versions and cases in [its qualification record](phase-7-qualification.json). Phase 8 includes safe offline reduction, pinned raw-envelope parsers, exact trace branches, linked escaped timelines and review-only fresh-scope plans. Phase 9's v5 GPT-6-Luna low candidate (skill 1.6.12, persistent fixture host @3) passed fresh 72/72 development and held-out deterministic cohorts and user-authorized GPT-6.1-Sol model review; this substitution is explicitly not human review, and the original human-only gate remains unsupplied. See [Phase 9 evaluation findings](phase-9-evaluation-results.md) and [qualification ledger](phase-9-model-qualification.json). Broad telemetry, live integrated qualification and release packaging remain open.

The recommended product is a portable skill backed by a small local runtime: **Accessibility for semantic UI control, ScreenCaptureKit for screenshots/video, CoreGraphics for explicit input fallback, qualified browser adapters for page content, and separate process/system collectors for Activity Monitor-style evidence.** An LLM calls a stable JSON interface, receives fresh observations, chooses one action and verifies its result. It does not need to know which Apple framework or third-party command performed the operation.

A Markdown skill alone cannot maintain a recording, keep an AX observer alive, arbitrate two agents moving the mouse, or deliver video to a model. The runtime and host adapter supply those capabilities. “Any LLM” means any model connected to an executor implementing the contract; visual understanding additionally requires image or video input, or explicitly limited text/OCR evidence.

**Version numbers:** the published skill uses the repository-wide version. "Skill 1.6.12" in the Phase 9 records is the development number of the evaluated candidate, not a release.

## Read the design

| Document | What it answers |
|---|---|
| [Architecture and contract](architecture-and-contract.md) | Process topology, capability negotiation, identity, requests/results, uncertainty, leases and artifacts |
| [Capture and observation](capture-and-observation.md) | Screenshots, live frames, recording lifecycle, timestamps, coordinate transforms and model delivery |
| [Interaction and backends](interaction-and-backends.md) | Buttons, text, scrolling, focus, background routing, cancellation and current third-party syntax |
| [App coverage](app-coverage.md) | Native, Electron, webview, Qt, Java, canvas and remote-viewer surfaces; operation-level qualification |
| [Browser control](browser-control.md) | Existing signed-in tabs, Chrome/Edge/Safari/Firefox routes, DOM versus browser UI and document identity |
| [Codex composer case study](codex-composer-case-study.md) | Discover the editor, preserve/enter a draft, press Send once and verify acceptance; current host restriction |
| [System observability](system-observability.md) | Activity Monitor UI, CPU/memory/disk/network semantics, source choices and diagnostic tiers |
| [Permissions and deployment](permissions-and-deployment.md) | TCC, signing, GUI sessions, local IPC, setup and platform boundaries |
| [Skill blueprint](skill-blueprint.md) | iOS-driver adaptation, proposed package structure, draft `SKILL.md`, host/model integration |
| [Implementation and validation](implementation-and-validation.md) | P00–P10 work packages, dependencies, repository changes, first executable slice and release gates |
| [Observability, logging and replay](observability-logging-and-replay.md) | Runtime health, durable action/event history, privacy, recovery, evidence playback and reenactment boundaries |
| [Detailed test plan](test-plan.md) | 42 feature scenarios, real-app workflows, independent oracles, fault injection, cleanup and qualification matrix |
| [Skill evaluations](evaluations.md) | 24 behavioral families, provider-neutral harness, datasets, graders, metrics and model comparisons |

Read this overview first, then the contract and implementation plan. Load subsystem references only when implementing or using that capability. The eventual production skill should be much shorter than this research package.

The implementation package distinguishes driver correctness from model decision quality. Durable intent precedes ordinary mutation; logs retain uncertain outcomes; offline replay never opens a live control channel. Test and evaluation reports must expose blocked, untested and inconclusive configurations alongside passed cases. The new plans specify how to establish those properties; they do not report completed tests.

For the specific goal of operating apps “like a user,” start with [app coverage](app-coverage.md) and the [Codex example](codex-composer-case-study.md). The reusable pattern is `discover target → observe → prepare input → verify draft → resolve submission → submit once → verify acceptance`. App profiles add knowledge about editor behavior and success conditions; they never replace fresh observation with hardcoded coordinates.

Broad app coverage is practical, but “every app, every operation, in every host” is not an established capability. Support depends on the app surface/version, OS/backend, permissions/session, model evidence delivery and host policy. The read-only Codex app-selection attempt was policy-denied before returning AX or pixels, so this research does not claim a live successful Codex send. Browser coverage likewise distinguishes an existing user tab from a fresh automation session; their accounts, drafts and permissions may differ.

## 1. What the combined system should do

| User request | Evidence and execution path | Important limit |
|---|---|---|
| “Tell me what is on my laptop” | Selected desktop/window screenshot plus bounded AX snapshot | Capture scope, permission and actual model image delivery must be known |
| “Press that button” | Resolve a unique control; use an advertised AX action; verify application state | Button role/label alone does not guarantee a supported action |
| “Scroll until the setting appears” | Target the correct container; bounded scroll/re-observe loop | Virtualized rows may not exist in the current tree |
| “Enter text and submit” | Verify receiver; choose replacement/insertion/keystroke semantics; verify entry and submission separately | A successful text write does not establish submission |
| “Record what happens while you do it” | Start a bounded recording, wait for readiness, mark actions, finalize and validate video | A file path is not proof of a playable recording or model video inspection |
| “Why is this app slow?” | Correlate UI timeline with target CPU, memory and I/O; scoped diagnostics when needed | Correlation alone does not establish a code-level cause |
| “Show me Activity Monitor” | Operate and capture Activity Monitor itself, including selected view/filter | Structured replacement metrics are not the requested UI |
| “Inspect the app's internal variable” | A separately supported debugger/diagnostic path | AX is not arbitrary process memory or the full native view hierarchy |

This mapping separates pixels, exposed controls, resource accounting and in-process state. Those layers reinforce one another, but none substitutes for every other layer. Apple separately documents [Accessibility](https://developer.apple.com/documentation/applicationservices/axuielement), [screen capture](https://developer.apple.com/documentation/screencapturekit), and [Activity Monitor's views](https://support.apple.com/guide/activity-monitor/welcome/mac).

## 2. Recommended architecture

```mermaid
flowchart TD
    U[User task and established scope] --> L[LLM plus portable skill]
    L --> H[Host tool and media adapter]
    H --> C[Typed CLI or optional MCP facade]
    C --> R[Authenticated GUI-session runtime]
    R --> Q[Target resolver and input scheduler]
    Q --> A[AX and qualified app operations]
    Q --> G[Explicit CoreGraphics input]
    R --> S[ScreenCaptureKit capture]
    R --> T[System and process collectors]
    R --> B[Qualified browser page adapter]
    A --> E[Evidence and postcondition verifier]
    G --> E
    S --> E
    T --> E
    B --> E
    E --> F[Snapshots, recordings and episode timeline]
    F --> H
```

The resident runtime owns asynchronous work. The CLI is a thin client; a model tool call can finish while a bounded recording continues under an explicit handle. The artifact manager retains raw evidence and clearly identified derivatives. The verifier reports whether the requested result is satisfied, unsatisfied or unknown.

Use one mutation lane for shared pointer/keyboard/clipboard state. Independent capture and bounded telemetry can continue while that lane executes. Background semantic operations are separately qualified because even an AX action can expose a menu or bring UI forward. A driver lease coordinates cooperating agents; it cannot prevent physical user input or another application's focus changes.

Proposed API baseline: macOS 15+ on Apple silicon, to be qualified first on the observed macOS 26.5.1 machine. This is a target for development, not an already tested support range. macOS 15 permits the proposed direct recording-output path; selected screenshot APIs work on earlier versions. Individual APIs must retain their own version gates. The installed beta SDK contains macOS 27 symbols, which are not a valid baseline for this host. [SCRecordingOutput](https://developer.apple.com/documentation/screencapturekit/screcordingoutput), [SCScreenshotManager](https://developer.apple.com/documentation/screencapturekit/scscreenshotmanager).

## 3. Reuse existing projects selectively

The first implementation should own the contract, verification and artifact handling while integrating **one qualified desktop backend**. Peekaboo is the strongest integrated candidate from this source review; that is an engineering selection for evaluation, not a measured reliability ranking. Its inspected command set joins observation, semantic actions, text, scrolling and verification. A native Swift backend can gradually replace adapter operations while preserving the public contract. [Pinned Peekaboo source](https://github.com/openclaw/Peekaboo/tree/1866bdc30a80363dce534afe1b8e6dc90f442162).

| Candidate | Reuse decision |
|---|---|
| Peekaboo | Evaluate first for integrated observation/action workflows; pin both CLI and execution helper |
| AXorcist | Evaluate as a native semantic library; add driver identity, lifecycle and postcondition guarantees |
| ax-cli | Useful focused AX inspection and actions; normalize actual semantics rather than command names |
| Hammerspoon | Optional adapter when a user already uses its resident host; fixed dispatcher instead of arbitrary generated Lua |
| cliclick | Minimal event fallback requiring separate observation and verification |
| Nonstrict ScreenCaptureKit example | Learn stream/AVAssetWriter timing and finalization; qualify before production reuse |
| spectacle | Evaluate an existing capture CLI if the initial backend lacks the needed recording surface |
| Stats, osquery, Glances, psutil | Learn or optionally adapt selected telemetry sources; preserve their platform-specific semantics |

Exact source revisions, limitations and citations appear in the subsystem documents. Do not install every candidate, combine incompatible element handles, or copy a source algorithm without checking its license. “Works with SIP enabled” does not establish public-API-only operation. Some projects use private window or process interfaces; feature-level disclosure and fallback behavior are necessary.

App-specific Apple events or prepared Shortcuts can be better than GUI input for an operation the app explicitly exposes. They remain optional typed adapters with the same evidence/timeout discipline. XCTest is valuable for app regression tests; Safari WebDriver has a distinct automation-session lifecycle and does not automatically attach to an existing user tab. Neither should silently replace the user's selected desktop/session. [Apple UI scripting](https://developer.apple.com/library/archive/documentation/LanguagesUtilities/Conceptual/MacAutomationScriptingGuide/AutomatetheUserInterface.html), [Shortcuts CLI](https://support.apple.com/guide/shortcuts-mac/run-shortcuts-from-the-command-line-apd455c82f02/mac), [Safari WebDriver](https://developer.apple.com/documentation/safari-developer-tools/webdriver).

## 4. One complete workflow

Consider: “Record exporting this document, press Export, and show whether the app is using CPU while I wait.” The following is a proposed orchestration sequence, not commands executed here.

1. Resolve the connected host, GUI session, app process generation and document window. Check AX, capture, input and telemetry readiness independently. Establish that the host can deliver images/video or selected frames to the model.
2. Observe a scoped screenshot and AX snapshot. Identify the Export control and a completion condition belonging to this operation, such as an expected export result. Avoid accepting a success label left over from an earlier export.
3. Start a bounded window/app recording with audio off. Wait for actual recording readiness and a usable frame. Broaden scope deliberately if a separate export dialog must be included.
4. Take a telemetry baseline for the target process and record the interval. CPU counters require a baseline; the first sample is not a valid zero-percent result.
5. Acquire the mutation lease and durably record the action intent. Recheck the deadline, cancellation, lease, current policy and target immediately before dispatching once; persist its receipt and timing. Continue scoped screenshots/AX reads and telemetry while recording.
6. If the action times out, observe the app before retrying. It may already have opened the export dialog or completed the export. `outcome_unknown` preserves this possibility.
7. Verify the operation-specific result, collect a final checkpoint, stop the recording, wait for finalization and decode-check the artifact. End bounded collectors and release the lease.
8. Deliver the video or timestamped frames that the model can actually consume. Report the achieved UI result, inspected media coverage, resource measurements and remaining uncertainty with linked artifacts.

This episode produces an auditable chain: target → precondition → dispatch → observed change → verified result. Video explains transitions; semantic state supports selection and verification; metrics explain observed resource behavior. None independently proves that an export is correct. Apple explicitly documents that an AX action may initiate modal processing despite a timeout, which is why reconciliation is essential. [AX action semantics](https://developer.apple.com/documentation/applicationservices/1462091-axuielementperformaction).

## 5. Border cases that shape the design

| Border case | Required behavior |
|---|---|
| A button press times out after committing | Preserve possible dispatch; re-observe; no blind non-idempotent replay |
| App relaunches and PID/window IDs are reused | Bind process generation and session; invalidate old handles |
| Window moves between differently scaled displays | Invalidate old geometry and map exact model-image pixels to current desktop points |
| AX exposes nothing but pixels show controls | Report semantic coverage limits; use qualified visual input with fresh evidence |
| Recording is active but frames are blank/suspended | Preserve stream state and gaps; do not infer that the app is blank or finished |
| Model cannot accept video | Extract timestamped frames; report sampled coverage rather than claiming full-video review |
| CPU appears above 100% | Preserve the one-logical-CPU convention; do not clamp valid multithreaded use |
| Footprint is unavailable but RSS exists | Return distinct fields; do not silently substitute |
| A user types or changes focus mid-action | Revalidate/yield; preserve newer user state during cleanup |
| Driver reconnects after a crash | Reconcile journal and recordings; invalidate process-local references |
| Capture grant exists but AX trust is absent | Report separate capability readiness; no assumption of universal control |
| Protected authentication or debugger target | Use an explicitly supported route or explain the missing capability |

## 6. What was researched and what remains unproven

The first research pass established the Apple interface map, administrative/remote boundaries, permission model and third-party survey. This design pass adds refreshed pinned interaction sources, deeper capture/recording lifecycle analysis, telemetry semantics, a portable skill draft and release criteria.

Local research bundles are available in this checkout:

- [Original CLI control research](../../.research/macos-cli-control-2026-09-27/README.md), including Apple interfaces, administration, third-party review and privacy boundaries.
- [Design evidence directory](../../.research/macos-driver-design-2026-09-27/), containing fetched documents, SDK/manual excerpts and source manifests.
- [App/browser expansion evidence](../../.research/macos-driver-app-coverage-2026-09-27/), containing toolkit/browser source pins, official Codex references and the policy-denied app-selection record.
- [Implementation-plan source evidence](../../.research/macos-driver-implementation-plan-2026-09-27/observability/sources.json), covering Apple logging, durable SQLite storage and optional OpenTelemetry export.

These `.research/` bundles are local, gitignored evidence caches and may be absent from a published checkout. The tracked documents include direct official/pinned source links for the major findings. Installed-manual findings must be rechecked on each supported OS build; a web source or beta SDK declaration alone cannot qualify runtime behavior.

No driver runtime, active skill, permission onboarding, desktop recording or live acceptance suite was created/run in this documentation pass. Source review establishes a defensible design and identifies concrete pitfalls; it does not establish end-to-end reliability. The [implementation plan](implementation-and-validation.md) defines the work and measurable evidence needed before shipping the proposed skill.
