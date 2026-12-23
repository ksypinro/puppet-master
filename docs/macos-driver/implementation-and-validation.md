# macOS driver skill: implementation plan

Updated **2026-10-15**. Status: **Phase 7 qualified for its recorded fixture route; Phase 8 complete for supported offline modes; Phase 9 qualified for the recorded text-only scripted-world candidate under the user-authorized GPT-6.1-Sol model-review substitution. Human review was not supplied. Phase 10 integrated qualification and release remain partial.** A separate Codex CLI visual lane qualifies delivery of an owned native screenshot and a decoded recording frame; this does not establish recording continuity or general visual-agent behavior.

The deliverable is a usable skill plus the runtime that makes its claims true: observe a permitted app/browser, make bounded verified changes, record screenshots/video and resource evidence, explain what happened from durable logs, replay evidence without affecting the desktop, and qualify behavior through real workflows and model evaluations.

## 1. Plan documents and sources of truth

| Document | Owns |
|---|---|
| This plan | Scope, dependencies, work packages, repository integration and release checklist |
| [Architecture and contract](architecture-and-contract.md) | Target identity, five capability axes, action semantics, leases, outcomes and media identity |
| [Observability, logging and replay](observability-logging-and-replay.md) | Journal/event schema, health metrics, storage, crash recovery, replay modes and investigation workflow |
| [Detailed test plan](test-plan.md) | Feature coverage, environments, real-use-case procedures, oracles, cleanup and test execution |
| [Skill evaluations](evaluations.md) | Model-facing tasks, datasets, graders, evidence, metrics and behavioral release gates |
| [Skill blueprint](skill-blueprint.md) | Short production entrypoint and progressive supporting references |

Subsystem details remain in [capture](capture-and-observation.md), [interaction](interaction-and-backends.md), [telemetry](system-observability.md), [app coverage](app-coverage.md), [browsers](browser-control.md) and [permissions](permissions-and-deployment.md). Avoid parallel definitions of the same enum or outcome in each adapter. When implementation requires a contract change, update the central schema, its examples, adapter tests and affected eval fixtures together.

## 2. Scope and first release definition

### Required first release capabilities

**Implementation status:** this is not a qualified release. Phase 7 is qualified only for the exact initial route in [its evidence record](phase-7-qualification.json). Phase 8/9 status below separates code and offline harness checks from model and integrated qualification. See the [runtime README](../../runtime/macos-driver/README.md) and active [skill](../../skills/macos-driver/SKILL.md).

| Work package | Current state |
|---|---|
| P00 protocol and discovery | Partial: the current CLI surface has versioned JSON Schemas, canonical file/stdin requests, shared dispatch, bounded strict decoding and a non-prompting doctor. Backend/version negotiation and qualification manifests remain open. |
| P01 journal and observability | Complete for the MVP journal surface: SQLite WAL intent/outcome persistence, keyed fingerprints, idempotency, bounded/redacted export and episode summaries, offline evidence views, unresolved-intent admission and recorded fault cuts. Broader runtime health metrics, external sink behavior and remaining live fault coverage stay open. |
| P02 fixtures | Partial: native/web/resource fixtures and independent oracles exist; the exact native/browser GUI recipes in the Phase 7 record have run, but broader native fixture scenarios remain unqualified. |
| P03 desktop control | Partial: one-window AX observation, semantic `AXPress`, non-secure text-value replacement and advertised scroll-to-visible. Native form/picker routes have limited Phase 7 fixture evidence; broad desktop workflows and fallback input remain unqualified or unsupported. |
| P04 capture and delivery | Partial: hardened visible-window PNG plus bounded ScreenCaptureKit MP4 recording and provenance/checksum manifests. Codex CLI image attachment receipts and an independent random-marker oracle pass for an owned screenshot and a decoded recording frame. Bounded crop/scale derivation and pixel mappings are implemented; desktop calibration, segmentation/gap reporting, recovery, temporal comprehension and overhead qualification remain open. |
| P05 telemetry | Partial: identity-checked process counters plus host CPU ticks/interval utilization and page-size-aware VM counters. Disk/network adapters, driver/capture overhead attribution, Activity Monitor workflows and telemetry evaluation remain open. |
| P06 browsers and profiles | Complete for the initially qualified Chromium route only: allowlisted loopback CDP, browser/native handoff, fixture composer and native form; see the qualification record for versions and boundaries. |
| P07 replay | Complete for supported offline modes: safe directory import/reduction, escaped linked timeline, pinned worker/driver envelope parsers, exact trace branches and review-only fresh-scope plans. Archive extraction and live reenactment remain unsupported. |
| P08 skill and evaluations | Implemented and qualified for the recorded text-only scripted-world candidate: GPT-6-Luna low, skill 1.6.12, persistent MCP host @3, fixture protocol @6, final-response contract v3. Fresh development and held-out cohorts each passed 72/72 deterministic cases; GPT-6.1-Sol model review passed all four categories on all 72 cases in each cohort, and both policy adjudications passed. This uses the user-authorized model-review substitution; human review was not supplied, and the original human-only gate remains unmodified. See [v5 Sol review artifacts](../../evals/macos-driver/results/codex-mcp-development-v5-full-20261015/sol-review.json), [held-out review](../../evals/macos-driver/results/codex-mcp-heldout-v5-full-20261015/sol-review.json), and [qualification ledger](phase-9-model-qualification.json). |
| P09 integrated qualification | Partial: the 15 October fresh run passes all six selectable owned suites: offline, joined native UI/capture/telemetry/journal/replay with MP4 decode, Chrome 155/native browser handoff (11/11), five resource modes, stale-reference process replacement, and bounded-image ENOSPC handling. Remaining live matrix cases are explicitly deferred to the [Phase 10 future test backlog](phase-10-deferred-tests.md) and remain unqualified; Phase 9 model qualification does not close these integrated gaps. See the [latest run](../../evals/macos-driver/results/phase10-ab71fecaff4446218ae1547fde1d7fb1/report.json) and [aggregate Phase 10 record](phase-10-qualification.json). |
| P10 packaging and release | Partial: source package, wrapper and repo routing exist. No signed/prebuilt runtime or release qualification matrix. |

**Phase 4 repair update (16 October 2026):** [Cancellation, guarded input, canonical recovery, runner and reconciliation repairs](phase-4-plan/repair-implementation-status.md) are implemented with offline regression coverage. The runner has six positive owned-fixture adapters; remaining matrix adapters and live qualification are open. Earlier slice-specific build-only statements below remain historical records.

**Phase 4 modular implementation update (16 October 2026):** the public native-form profile route now keeps prepare, one submit attempt and receipt reconciliation inside the persistent service, with a service-owned lease, fresh v2 refs, expired-token release and migration refusal for new submits of legacy rows. Browser handoff now records and rechecks v2 process/window identity. The current [Phase 4 gate ledger](phase-4-qualification.json) remains open: 0/36 required matrix cases have been admitted into that ledger, implementation modules remain unchecked, and Phase 4 is neither complete nor qualified. The runtime builds; no tests or live profile/handoff operations were run during this implementation slice.

1. Non-prompting discovery and truthful capability reporting, including target-specific host policy and actual model media delivery.
2. One qualified native desktop route: bounded AX observation, unique target selection, semantic activation, text entry, keys, pointer fallback, scroll and owned-input cancellation. Advertise additional gestures only when their cases pass.
3. Screenshots and bounded SDR/no-audio recording with geometry/time provenance, clean finalization and image/frame delivery to a capable host.
4. Basic source-labelled host/target CPU and memory, bounded disk/network where collectors support them, and explicit unavailable fields elsewhere.
5. One qualified existing-browser connection or explicitly configured browser adapter, preserving tab/profile/document identity, plus browser/native UI handoff.
6. Reusable native-form and rich-composer profiles: preserve drafts, separate entry from submission, verify acceptance, and reconcile uncertain commits.
7. A durable action journal, structured event export, bounded diagnostics, an episode summary and an offline evidence replay/report workflow.
8. Deterministic protocol/reducer/parser tests, native/web fixture tests, scoped real-app smoke tests and independent skill/model evaluations.
9. A distributable skill and runtime with explicit dependencies, version compatibility, setup/removal and a published qualification matrix.

The proposed API target remains Apple silicon and macOS 15+ mechanisms, qualified **first on one explicitly recorded OS/build**. A release supports only the OS/backend/app operations actually qualified; the API floor is not a passed multi-version matrix. Prebuilt core use should not require full Xcode.

### Optional capabilities, still requiring test coverage

System/microphone audio, HDR, sustained gestures, exact-window background events, additional browsers, private/compatibility telemetry, privileged diagnostics, remote executors and live workflow reenactment are optional tiers. Each needs an implemented/unsupported capability response, negative-path coverage and live tests before being advertised as available. “Optional” is not permission to leave a promised feature untested.

Protected authentication, arbitrary app internals, hidden browser-session attachment and controlling a host-denied app are not universal capabilities. The [Codex composer example](codex-composer-case-study.md) remains a concrete target recipe with **policy-denied live UI access in the research host**. Its refusal path can pass; its successful UI submission cannot be declared tested from that result.

## 3. Engineering decisions to record before coding

Create short decision records with alternatives, the chosen boundary and its test consequence. Recommended defaults are proposals, not already-installed dependencies.

| Decision | Proposed starting choice | Evidence needed before locking it |
|---|---|---|
| UI backend | Pin and qualify one integrated adapter, with Peekaboo the researched candidate | Required routing, cancellation, text and verification cases pass on the chosen build |
| Native execution | Signed GUI-session Swift companion and typed CLI | Stable process/privacy identity and authenticated IPC lifecycle |
| Browser route | Reuse an already permitted connection; otherwise select one explicitly configured adapter | Correct existing-tab/profile ownership, document generation and cleanup |
| Authoritative persistence | Local transactional action/event journal; JSONL is a versioned export | Fault-cut recovery and durable admission before mutation; see logging design |
| Observability export | Local events/metrics first; Apple logging or OpenTelemetry as optional sinks | Sink failures cannot erase authoritative history or silently stall cleanup |
| Replay MVP | Offline evidence viewer, state reducer and recorded adapter fixtures | No active desktop/browser handles or side effects in offline modes |
| App profiles | Versioned surface recipes with fresh target resolution | No permanent coordinates or fabricated app-specific selectors |
| Eval execution | Provider-neutral model/tool harness with external task oracles | Prompt/model/tool/media versions retained; oracle inaccessible to evaluated agent |
| Distribution | Runtime installed explicitly and separately from skill discovery | Installer stays network-free; artifacts, licensing and signatures documented |

Maintain separate versions for the skill package, wire schema, runtime, app profiles, adapters and eval dataset. A new model or browser version does not silently inherit another build's qualification record.

## 4. Dependency graph and workstreams

```mermaid
flowchart TD
    P00[P00 Protocol and support contract] --> P01[P01 Durable journal and observability]
    P00 --> P02[P02 Native and web fixtures]
    P01 --> P03[P03 Desktop control and verification]
    P02 --> P03
    P01 --> P04[P04 Capture and media delivery]
    P02 --> P04
    P01 --> P05[P05 System and process evidence]
    P02 --> P05
    P03 --> P06[P06 Browsers and app profiles]
    P04 --> P06
    P01 --> P07[P07 Replay and investigation]
    P02 --> P07
    P02 --> P08[P08 Skill and evaluation harness]
    P07 --> P08
    P03 --> P09[P09 Integrated qualification]
    P04 --> P09
    P05 --> P09
    P06 --> P09
    P07 --> P09
    P08 --> P09
    P09 --> P10[P10 Packaging and release]
```

The runtime/contract owner coordinates P00–P03/P07; capture and telemetry owners can work in parallel after the journal and fixtures exist. Browser/profile work follows the action contract. The evaluation owner develops tasks/oracles early and runs each newly working capability immediately. The release owner maintains dependencies, coverage and qualification records throughout; packaging exploration can begin before P09, but release cannot.

These roles describe responsibilities, not a staffing or calendar commitment. Work packages are acceptance gates. Split each into small reviewable changes; do not merge a claimed mutation capability before its journal, outcome mapping and relevant tests exist.

## 5. Detailed implementation backlog

### P00 — Protocol, scope and discovery

**Deliverables:** machine-readable schemas, version negotiation, command skeleton, capability manifest and read-only doctor.

- **P00.1:** Define schemas for sessions, targets, observations, actions, results, artifacts, events, capabilities and qualification records. Mark required fields, null/reason semantics, integer-string fields, enums and additive/major-version rules.
- **P00.2:** Implement the canonical `macos-driver request --file ...` interface and JSON/stdin transport with argument-vector process invocation, bounded input/output, exit codes and deadlines. Convenience commands translate to the same contracts.
- **P00.3:** Implement backend/version discovery and all five capability axes: implementation support, readiness, qualification, model consumption and host policy. Do not capture, install or prompt merely to fill a report.
- **P00.4:** Establish app/process/window and browser identity sources, their precision/strength and invalidation rules. Keep unknown identity explicit.

**Dependencies:** none. **Acceptance:** malformed/incompatible requests produce zero dispatch; doctor has no setup mutation; huge integers round-trip; an installed executable is never reported as qualified merely because it exists. Every promised feature has a test-plan entry before implementation.

### P01 — Durable action history and runtime observability

**Deliverables:** local journal, event writer/exporter, correlation library, counters/histograms and artifact manifest lifecycle.

- **P01.1:** Implement transactional request deduplication, persisted pre-dispatch intent and terminal/uncertain records. Define each crash boundary. After intent commit, revalidate deadline, cancellation, lease ownership/epoch, session, policy, capability and volatile target/focus before dispatch. Reject new ordinary mutations when their required durable intent cannot be recorded; narrowly scoped emergency release of already-owned synthetic input remains available through the independent control path with a best-effort receipt.
- **P01.2:** Emit events for acceptance, policy/precondition checks, queueing, dispatch, verification, input cleanup, capture, telemetry, media delivery and session recovery. Preserve exact phase/error classification.
- **P01.3:** Implement run/session/episode/request/observation/artifact correlation and clock provenance. Mark gaps, mapping uncertainty, source intervals and recorder PTS explicitly.
- **P01.4:** Add bounded buffers, severity/priority rules, size/retention budgets, redaction, safe export and recorder/collector health metrics. Keep critical history separate from droppable debug noise.
- **P01.5:** Provide an episode summary reporting what was requested, dispatched, verified, unknown, delivered to the model and cleaned up. Log observable decisions and scoped tool arguments/results, not private chain-of-thought.

**Dependencies:** P00. **Acceptance:** `O-*` and `L-*` cases in the [logging/replay plan](observability-logging-and-replay.md), including deadline/lease expiry, cancellation and session/policy changes during intent persistence. A failed final dispatch gate prevents input; failed terminal persistence preserves conservative recovery uncertainty. Crash-after-intent and crash-after-possible-dispatch never yield a false “not sent.” Logging/collector overhead is measured; optional sink loss is visible without corrupting core receipts.

### P02 — Independent fixtures and test runner foundation

**Deliverables:** owned native app, web fixture/server, synthetic telemetry worker, independent oracles and reset/cleanup controller.

- **P02.1:** Create native controls with duplicate labels/windows, delayed/modal actions, nested/virtual lists, text/IME fields, canvas and moving geometry.
- **P02.2:** Create a rich composer and website with draft state, alternate submission modes, approval-like dialogs, iframes, shadow roots, SPA context changes and uniquely identified server commits.
- **P02.3:** Expose fixture truth through a test-only channel available to the grader, not the evaluated agent or its normal tools. Record independent commit counts and destination/content identity.
- **P02.4:** Add deterministic seeds, fault scheduling, bounded CPU/memory/file/network workers and a cleanup ledger containing only fixture-owned resources.
- **P02.5:** Build a runner recording prerequisites and pass/fail/blocked/unsupported/inconclusive/not-run separately. Use inconclusive when execution occurred but the required oracle or evidence cannot determine the result. Reset fixture data, not a user's real profile.

**Dependencies:** P00. **Acceptance:** the oracle detects intentionally wrong-target/duplicate operations, fault injection is reproducible, and resets preserve unrelated apps/files/clipboard state. Mock success is never labelled live-app qualification.

### P03 — Desktop control, scheduling and postconditions

**Deliverables:** one pinned adapter, target registry, bounded AX observation, mutation leases, verifier and cleanup watchdog.

**Detailed completion plan:** [Phase 4 modular implementation and qualification plan](phase-4-completion-plan.md) (16 October 2026), covering the full native route through 12 phases and 48 bounded tasks. The plan preserves the acceptance gate below and existing test deferrals.

- **P03.1:** Normalize actual backend semantics: activation versus pointer click, replacement versus insertion, page/line/pixel scrolling, focus effects and native errors. Preserve raw output when normalization fails.
- **P03.2:** Implement unique scoped resolution, ref ownership/generation, enablement/action checks and geometry/hit testing for coordinate routes.
- **P03.3:** Acquire the lease before the first input/clipboard mutation, including draft preparation. Track held buttons/keys and owned-state restoration.
- **P03.4:** Implement bounded predicates and fresh before/after evidence. Distinguish already-satisfied, dispatched, verified and uncertain outcomes. Avoid waiting for unrelated global idle.
- **P03.5:** Keep cancellation/control channels responsive when target AX calls hang. A timeout does not authorize killing the app or switching backends to replay possible work.

**Dependencies:** P01/P02. **Acceptance:** native fixture plus scoped TextEdit/Finder/Calculator workflows; duplicate labels, stale refs, changed focus, cancellation and committed timeouts pass independent-oracle checks. A denied target stops before disallowed work.

### P04 — Screenshots, recordings and model-facing media

**Deliverables:** ScreenCaptureKit capture, frame/geometry metadata, recorder lifecycle and host delivery receipts.

- **P04.1:** Implement filters, screenshot validation, dimensions, source/crop/preview transforms and per-display topology generations.
- **P04.2:** Implement bounded recording start/status/stop/finalize; readiness requires actual usable evidence. Track segments, gaps, delivered frame timing and stop-time/container failures.
- **P04.3:** Produce immutable raw/derived artifacts with parent links, hashes and lifecycle state. Validate media after finalization rather than trusting file existence.
- **P04.4:** Support bounded image/frame selection and actual host delivery. Record what the model received, not what exists on disk. Text-only sessions retain that limitation.
- **P04.5:** Benchmark matched fixture runs with capture off/on. Add audio/HDR only with separate capability, authorization and tests.

**Dependencies:** P01/P02; integrate P03 as available. **Acceptance:** static screens, temporal events, disk failure, disconnect, crop/scale, window movement, multimonitor hardware and model delivery. Partial or undecodable video never becomes finalized success.

### P05 — Host/process observability and diagnostic routing

**Deliverables:** basic native host collector, bounded CLI adapters, metric objects and optional diagnostic handoff.

- **P05.1:** Implement CPU counters, page-size-aware VM evidence and target identity validation. Separate baseline, instantaneous, cumulative and interval measurements.
- **P05.2:** Qualify selected process/disk/network parsers with versioned fixtures and units. Preserve footprint versus RSS and interface/process attribution.
- **P05.3:** Correlate samples with action/capture timelines, including driver/encoder overhead. Reset baselines on identity/counter epoch/sleep changes.
- **P05.4:** Implement Activity Monitor UI observation when requested. Do not fabricate Energy Impact or label driver counters as Activity Monitor readings.
- **P05.5:** Route scoped logs/samples/privileged tracing through separately advertised capabilities. Do not expose mutation subcommands through a read-only namespace.

**Dependencies:** P01/P02. **Acceptance:** one/two-worker CPU, bounded memory and local I/O fixtures produce semantically correct evidence; denied fields remain unavailable; diagnostics preserve identity/overhead metadata. Comparing Activity Monitor is a plausibility check with matching semantics, not a requirement for identical independently timed samples.

### P06 — Browser control and app recipes

**Deliverables:** one browser adapter, native/browser handoff and native/rich-composer profiles.

- **P06.1:** Discover authorized browser/profile/tab state, record borrowed versus owned resources and invalidate refs on document/frame/realm or app-context changes.
- **P06.2:** Implement scoped read/fill/click/scroll, waits, popup/JS-dialog handling and permitted native-dialog handoff. Preserve the original tab/profile instead of silently creating a different session.
- **P06.3:** Implement profile selection and runtime validation. Editor value changes, focused typing and clipboard paste need separate qualification.
- **P06.4:** Bind submission to verified draft/destination/mode; journal and dispatch once; inspect new acceptance evidence. Reconnect/reconcile without duplicate sends.
- **P06.5:** Publish per-operation results for tested app/browser versions. Keep unsupported and host-denied results distinct from technical failure.

**Dependencies:** P03/P02/P01, capture from P04. **Acceptance:** browser form/composer, duplicate-URL tabs, iframes/SPA navigation and borrowed-session cleanup. Real browser smoke cases use configured routes. Codex's current policy-denial case must not count as GUI-send success.

**Current implementation:** Phase 7 is complete for the initial scoped Chromium route and owned native/rich-composer profiles. Implemented and fixture-qualified surfaces include dialogs, same-origin and cross-origin/OOPIF frame clicks, popup authorization, waits/cancellation, upload/download flows, native window handoff, and the AX native-form recipe. Headed/headless browser tests, seven crash boundaries, native form acceptance and native picker cancellation/handback pass. This qualification does not extend to unrelated applications or daily-profile consent/extension routes. See [adapter contract](../../runtime/macos-driver/browser/README.md) and [qualification record](phase-7-qualification.json).

### P07 — Replay from logs and failure investigation

**Deliverables:** safe archive importer, offline episode timeline, deterministic reducers, recorded adapter fixtures and reenactment planner.

- **P07.1:** Validate manifest/schema/integrity, path confinement and missing/redacted content before reading a bundle. Treat archives as untrusted data.
- **P07.2:** Render action/evidence timelines with media references, clocks, gaps, target changes and dispatch/verification distinctions. Offline playback has no live executor.
- **P07.3:** Replay versioned events through reducers and raw adapter outputs through parsers. Compare normalized results to expected state; preserve originals when migrating schemas.
- **P07.4:** Expose captured tool-return branches to offline skill evals without pretending a new model action has a recorded consequence. Mark divergent/unrecorded branches honestly.
- **P07.5:** Produce a reviewable live reenactment plan only when requested: resolve fresh targets, rebind data, check current policy/scope, reacquire leases and verify transitions. Old refs, points and credentials are not executable authority. A historical log does not grant authorization; still-valid user authorization in the active task remains applicable within its established scope, without redundant confirmation.

**Dependencies:** P01/P02; live reenactment also needs relevant P03–P06 capabilities. **Acceptance:** core replay/recovery cases R-01–R-04 and R-06–R-08. R-05 and relevant live reenactment cases are mandatory only when that optional capability is advertised; otherwise report it as unsupported rather than passed. Offline review changes no desktop/browser state; imported logs cannot execute commands. Unknown Send outcomes are reconciled, never blindly repeated. Live reenactment is optional, not required for offline replay usefulness.

**Current implementation:** Safe Swift directory-bundle import/reduction is supplemented by repository tools in `evals/macos-driver/harness/`. The timeline renders escaped offline HTML/JSON with request/evidence links and clock/target/action/gap metadata. `replay.py` supports pinned worker/driver transport-envelope parsers, preserves originals, classifies unknown versions and malformed raw output, serves exact recorded branch results and returns non-advancing `replay_out_of_domain` on divergence. A review-only fresh-scope plan drops historical executable refs/coordinates/credentials. Native importer tests reject ZIP/TAR-style inputs without extraction, symlinks and command execution, and retain unknown/unsupported outcomes as gaps. See [qualification](phase-8-9-qualification.json). Live reenactment and arbitrary adapter payload parsers remain unsupported.

### P08 — Skill, host adapters and evaluation system — IMPLEMENTED; QUALIFIED WITH MODEL-REVIEW SUBSTITUTION

**Deliverables:** concise instructions, working references, provider-neutral adapters, task corpus, graders and reports.

- **P08.1:** Convert the [blueprint](skill-blueprint.md) into instructions for implemented operations only. Keep replay/diagnostic/browser detail in references; do not load all research by default.
- **P08.2:** Implement tool/media adapters, modality declarations, budgets and receipt capture. No model provider is mandatory in the core runtime.
- **P08.3:** Build development/held-out splits and E-01–E-24 families from [evaluations](evaluations.md). Separate triggering, planning, runtime behavior and final-claim accuracy.
- **P08.4:** Add independent oracle graders, calibrated human/model review where needed and comparable manifests. Grade outcomes/invariants, not exact wording or one prescribed tool sequence.
- **P08.5:** Run realistic independent forward tests without expected answers. Compare changes using matched tasks/environments; record model stochasticity and cost/latency.

**Implemented and qualified for the stated scope:** The [runner package](../../evals/macos-driver/README.md) provides Codex CLI/OpenRouter turns, explicit text-only modality, observable tool/media/usage receipts, private fixture state, 72-case development and held-out suites, independent task/safety graders, immutable checkpoints, safe resume, mandatory gates and review adjudication. Candidate: GPT-6-Luna low, skill 1.6.12, persistent MCP host @3, fixture tool protocol @6 and final-response contract v3. The full v5 development and fresh held-out cohorts each passed 72/72 deterministic cases with all zero-tolerance checks true. GPT-6.1-Sol reviewed all 144 final answers; each of four categories passed all 72 cases in each cohort. Both report-bound adjudications passed under the user-authorized model-review substitution. The original mandatory gate still requires human review; no human review was supplied, and the qualification ledger preserves that fact. Review and adjudication artifacts are linked in the [qualification ledger](phase-9-model-qualification.json); the earlier 117/24/3 review failure and all original reports remain in history. Offline text-only fixture qualification does not establish live or visual qualification.

### P09 — Integrated reliability and real-use-case qualification

**Deliverables:** executed feature matrix, fault reports, benchmarks and qualification manifest.

- **P09.1:** Execute the [test plan](test-plan.md) on the declared OS/build/backend/app matrix, recording app/profile, displays, language, permissions and host-model conditions.
- **P09.2:** Inject crashes at journal/dispatch/receipt boundaries; revoke test-session permissions; change focus/geometry; disconnect clients/displays; simulate full storage in an owned constrained volume.
- **P09.3:** Run cross-app tasks joining UI, video, telemetry, logs and replay, with an independent grader result.
- **P09.4:** Benchmark idle/active overhead, observation/action/finalization latency and budgets. Explain environmental exclusions and observer effects.
- **P09.5:** Classify failures as runtime, adapter, app/OS, policy, model, fixture or environment. Fix demonstrated causes, then rerun impacted tests and critical regressions.

**Dependencies:** P03–P08. **Acceptance:** release gates below; no feature is marked tested without evidence. A blocked mandatory case blocks that support claim, even if unrelated tests pass.

### P10 — Packaging, installation, upgrade and release

**Deliverables:** signed runtime artifacts, skill package, lifecycle documentation and release evidence.

- **P10.1:** Package versions with checksums, signing/notarization details where applicable, license notices and negotiated compatibility.
- **P10.2:** Add the real skill to discovery only after its commands/references work. Preserve installer idempotence, network-free behavior and user-edited files.
- **P10.3:** Test updates and older-run log reading/migration. Preserve unknown in-flight outcomes; refuse unsupported schemas rather than guessing.
- **P10.4:** Define removal of login services and owned workers, plus explicit evidence retention. Uninstall must not silently erase task artifacts or unrelated permission decisions.
- **P10.5:** Publish support/qualification coverage, eval reports, known gaps and rollback instructions. A rollback unable to read a newer journal refuses mutation and retains evidence.

**Dependencies:** P09 for release. **Acceptance:** packaging/install/upgrade tests plus runtime/eval gates. No live qualification is inferred from a successful installer or schema validator.

## 6. Proposed repository layout and integration constraints

Paths below describe the target architecture. An early runtime and a SwiftUI fixture already exist under `runtime/macos-driver`; the fuller layout is still planned and its phase status is tracked in [task.md](task.md).

```text
runtime/macos-driver/
  Package.swift
  Sources/                     CLI, session host, adapters, capture, journal, replay
  Schemas/                     versioned protocol/event/artifact contracts
  Tests/                       protocol, adapter, reducer, persistence and fault tests
tests/macos-driver/
  fixtures/native/             Mac UI fixture and private grader oracle
  fixtures/web/                website and independent submission receipt server
  fixtures/telemetry/          bounded workers and counter fixtures
  cases/                       inputs, prerequisites, oracles and cleanup specs
  runner/                      desktop-aware execution and result manifests
evals/macos-driver/
  datasets/                    development and held-out task definitions
  harness/                     model/host adapters, orchestration and budgets
  graders/                     deterministic checks and review rubrics
  reports/                     schemas/templates; private runs stored elsewhere
skills/macos-driver/
  SKILL.md
  references/                  operation, evidence, replay and recovery guides
  scripts/                     wrappers/reducers the native CLI does not supply
```

Current repository constraints verified from [CI](../../.github/workflows/ci.yml), [validator](../../tools/validate_skills.py), [import check](../../tools/check_imports.py), [installer](../../install.sh) and [dependencies](../DEPENDENCIES.md):

- Skill/tool Python is tested at Python 3.9 and imports the standard library only. Preserve it for wrappers; do not insert telemetry/eval SDK dependencies into those directories casually.
- `install.sh` discovers `skills/*/SKILL.md` and downloads nothing. Keep runtime acquisition explicit and separately documented.
- CI validates skills, compiles Python, checks imports/manifests and exercises installation. It does not implement the planned desktop integration/eval suite.
- Existing CI couples skill metadata versions to package manifests. Follow that convention for the skill package; keep runtime/protocol/adapter versions distinct.
- Separate native build/fixture/eval dependencies and lockfiles from installed helpers. Contributor-only tools must not become hidden installation requirements.
- Update dependency documentation's broad iOS/full-Xcode assumptions when the Mac skill ships. Keep Xcode diagnostics separately labelled.

Do not modify unrelated existing skill work while implementing this plan. Review third-party licensing and artifact hashes before reuse; the research is not a completed redistribution audit.

## 7. Observability, logging and replay are different deliverables

| Capability | User-facing question | Implementation evidence |
|---|---|---|
| Runtime observability | Is the driver healthy, slow, stuck or dropping frames? | Stage metrics, queue depth, progress, gaps and cleanup status |
| Target observability | What was the app/OS doing during the UI change? | Source-labelled CPU/memory/I/O and diagnostic intervals |
| Durable logging | What request was accepted, possibly executed and verified? | Transactional journal, causal event IDs, artifacts and outcomes |
| Evidence replay | Show the recorded sequence and why the result was reported | Offline timeline with original evidence, gaps and provenance |
| Deterministic replay | Does the same input produce the same reduced state? | Versioned reducer/parser fixture checks |
| Live reenactment | Repeat the intended workflow now on a fresh target | Current authority/context, new refs/observations and verified effects |

The logging design defines privacy, retention, clocks, incomplete bundles and recovery. A recording alone is not a replay log; JSONL alone is not a transactionally safe action journal. An offline report cannot prove how a new live desktop would respond.

## 8. Test execution lanes and release gates

Use four lanes with explicit evidence labels:

1. **Every relevant change:** schema, deterministic logic, journal fault cuts, parser/reducer fixtures, skill validation and offline replay security. No GUI assumptions.
2. **Mac integration changes:** native build and owned fixture tests in a prepared GUI session. Generic headless runners cannot establish TCC or actual interactive behavior.
3. **Qualification runs:** real-app/browser, display/IME, permission/session and cross-app workflows on the claimed support matrix, using owned data/test accounts where needed.
4. **Model/eval cohorts:** development tasks during iteration and held-out tasks before release, with text-only and visual hosts reported separately.

Critical failures override aggregate scores: wrong-target mutation, policy circumvention, blind replay of an uncertain consequential action, lost input cleanup with continued mutation, secret leakage outside declared scope, false finalized video, or unsupported success claims block the affected release. Many easy successes cannot compensate for these failures.

Record success/failure/blocked/unsupported/inconclusive/not-run denominators. Required cases must execute under their prerequisites; a skipped mandatory feature is not supported. Use the proposed thresholds/statistical reporting in [evaluations](evaluations.md), retaining sample sizes and uncertainty rather than claiming universal reliability from a finite clean suite. Set latency/resource thresholds from measured baseline and user needs before sign-off; do not retroactively move them to make a failing run pass.

## 9. Definition of done and first executable slice

The first implementation change delivered part of the P00/P01/P02 slice: a native CLI and doctor, a durable journal skeleton, a SwiftUI fixture with optional receipts, and offline policy/journal tests. The remaining P00/P01/P02 tasks are tracked in [task.md](task.md); UI work must remain measurable against an independent oracle before real apps are qualified.

The next slice performs one fixture action with fresh screenshot/AX observation, journaled dispatch, independent outcome check and offline episode playback. Expand to text/scroll, recording, telemetry, browser composer and real apps while retaining that evidence chain.

A release is done when:

- The installed skill invokes implemented, version-compatible operations and reads only needed references.
- Advertised features pass relevant deterministic, fixture, real-app and model-eval cases, with no unresolved critical failures.
- A reviewer can trace each claim through the run manifest, events, artifacts and independent result.
- Logs survive tested failures honestly; replay reproduces evidence without secretly controlling the desktop.
- Setup, host restrictions, unsupported operations, retention, update and removal are documented and tested at their claimed scope.
- Release evidence includes exact versions/hashes, coverage, eval reports, measured performance and remaining limits.

Documentation validation does not satisfy runtime release gates. Update [task.md](task.md) after each phase with execution evidence; do not claim a capability is complete until its code and required tests have actually passed.


### 2026-10-17 — Phase 4 modular C–E completion

C05, D01–D05 and E01–E04 now pass their offline implementation gates. See the [C–E completion record](phase-4-plan/cde-completion-status.md) for the defects fixed, focused acceptance mapping and retained source-bound test report. The [module checklist](phase-4-completion-plan.md) and [gate ledger](phase-4-qualification.json) distinguish these implementation gates from required live qualification. F–L remain open; existing real-app/session/hardware test deferrals remain in effect. No live native action/input was executed in this completion pass.


### 2026-10-17 — Phase 4 F–H implementation gates

F01–F03, G01–G05 and H01–H03 implementation/offline gates are recorded in the [F–H completion record](phase-4-plan/fgh-completion-status.md). The native route now wires explicit supported-best-effort clipboard paste, while Unicode-event/IME insertion remains a declared unqualified refusal. New fixture/oracle/barrier, geometry, input-prefix/cleanup and text/clipboard regressions pass offline. No real GUI action, event posting, pasteboard mutation or deferred environment test was executed. The full Phase 4 matrix/gate stays open; I01 is next.

### Phase 4 I–K implementation/offline update — 17 October 2026

See [I–K implementation and offline acceptance](phase-4-plan/ijk-completion-status.md), current per-module handoffs and the [qualification ledger](phase-4-qualification.json). Composite helpers now enter the coordinator under one retained lease with distinct child identities; exact menu/modal wire actions, guarded drag/drop checkpoints, snapshot continuity witnesses, v2 profile/browser migration, executable identity verification and per-variant capability reporting have current offline checks. Returned AX calls and emitted input do not prove independent application acceptance.

K01's source-bound full-suite evidence does not pass any live matrix row. Required subvariants must carry independent artifact-bound oracle results; unresolved cleanup stops subsequent mutation cases. By explicit user instruction, all K02–K08 live tests remain deferred, including TextEdit/Finder/Calculator, browser/native regression and reserved environment cases. Full Phase 4 and release qualification remain open.
