# Phase 4 complete implementation and qualification plan

Date: **16 October 2026**. Updated: **17 October 2026**. Status: **A–J declared implementation/offline gates and K01 passed; K02–K08 incomplete with owned live scope reopened; L and full live qualification remain open**.

This plan turns [the Phase 4 review](phase-4-qualification-analysis.md) into small implementation tasks intended to be handed to GPT-6-Luna **one module at a time**. It covers Phase 4 / P03 completely, including the first-release native input requirements in [implementation-and-validation.md](implementation-and-validation.md), not only the three existing semantic actions. A model name does not establish correctness: every module needs its specified evidence.

Current execution update: the [F–H completion record](phase-4-plan/fgh-completion-status.md) records the F01–H03 implementation/offline acceptance gates completed on 17 October. The [C–E completion record](phase-4-plan/cde-completion-status.md) records the sequential C05, D01–D05 and E01–E04 acceptance work completed on 17 October. The [repair implementation status](phase-4-plan/repair-implementation-status.md) records the guarded input integration, independent cancellation, trusted reconciliation provider and executable fixture adapters added on 16 October. Remaining module checkboxes and the full Phase 4 gate stay open pending their required implementation and qualification evidence.

## 1. Completion target

Complete the native desktop route on one explicitly recorded macOS build and app matrix:

- Bounded AX discovery with typed errors, complete-scope uniqueness and live instance-bound references.
- Semantic activation, typed value changes, focus, selection and exact replacement.
- Explicit foreground keys, text insertion and pointer fallback, with guarded geometry and owned-input cleanup.
- Container-specific scroll/reveal, menu/modal handling and the standard drag/selection cases promised by this plan.
- Durable idempotency, responsive cancellation, bounded verification, and evidence-driven recovery without replaying possible work.
- Independent fixture qualification and the original TextEdit/Finder/Calculator acceptance workflows.
- Versioned contracts, compatible recipe integration, exact capability reporting and a qualification ledger.

Optional tiers remain explicit: exact-window background event injection, sustained/relative gestures, multi-touch, arbitrary canvas automation, private APIs and additional OS/app families. Denial tests for these do not count as positive qualification. Secure-field input is excluded from this completion scope; secure-field refusal and redaction must pass. IME-dependent insertion is qualified only for explicitly tested configurations, with unsupported compositions refused or reported honestly.

**Do not shrink the required first-release route to AX-only to close the gate.** Existing user deferrals remain effective. The plan includes future real-app, replacement and hardware/session qualification, but writing this plan does not authorize executing those deferred tests. Until required deferred evidence is available, report implementation complete / qualification pending, not Phase 4 complete.

## 2. Repository map and notation

All paths below are relative to `/Users/samin/Documents/Puppet Master`.

| Short name | Path / purpose |
|---|---|
| `S/` | `runtime/macos-driver/Sources/MacOSDriver/` — existing runtime target |
| `T/` | `runtime/macos-driver/Tests/MacOSDriverTests/` — existing XCTest target |
| `SC/` | `runtime/macos-driver/Schemas/` — schemas |
| `EX/` | `runtime/macos-driver/Examples/` — request examples |
| `FX/` | `runtime/macos-driver/Fixtures/DriverFixture/` — native fixture |
| `P/` | `docs/macos-driver/phase-4-plan/` — module specifications |
| Existing runtime seams | `Accessibility.swift`, `Models.swift`, `Journal.swift`, `RuntimeSupport.swift`, `main.swift` |
| Dependent callers | `NativeFormProfile.swift`, `BrowserHandoff.swift`, browser native integration scripts |
| Existing public wrapper | `skills/macos-driver/scripts/macos_driver.py` |
| Existing native evidence runners | `tools/phase10_integrated_smoke.py`, `tools/qualify_macos_replacement.py` |

Files named in module cards that do not exist yet are **proposed additions**. Do not assume their functions or CLI switches already exist. Keep the current Swift package targets initially; add source files within `S/` and `T/`. Reuse the same executable with internal supervisor/worker modes so packaging changes remain small.

## 3. Architecture decisions to keep consistent

### Process ownership

Use three core roles: short-lived CLI client; long-lived native supervisor; isolated serial AX worker. The supervisor handles bounded IPC, request state, journal transitions, the desktop lease and cancellation. The AX worker owns AX handles, registry and its observer run loop. It must never own the only cancellation channel. The supervisor must never synchronously call target AX APIs on its control lane. When synthetic input is enabled, add a fourth role: an owned **input watchdog/emitter process**, which receives one-use permits and owns held-input cleanup. It detects supervisor-channel loss and attempts owned releases without waiting for another CLI invocation. This extra process is required before held-input support is enabled.

Start with one AX worker and one active desktop mutation. A stalled worker may be abandoned/terminated by the supervisor, invalidating its refs. Target processes are never killed for an action timeout. Worker termination cannot retract a delivered action. If the supervisor fails, the worker must observe parent-channel loss and stop admitting work; an existing permitted/in-flight operation stays uncertain. Recovery must fence or terminate the old owned worker before a replacement receives new mutation authority. A filesystem lease alone is not fencing if a surviving child can still dispatch.

The native supervisor and existing browser/profile paths must contend for the **same canonical desktop lease**, not per-target substitutes. A canonical session recovery index also records outstanding dispatch/input fences across journal roots, so selecting another directory cannot hide uncertain work. Independent journal roots must not create independent permission to inject into the same GUI session. Tests may inject isolated lease roots only with fake emitters/owned isolated sessions; production cannot opt out through an arbitrary state-directory setting.

### Protocol and compatibility

Introduce a native v2 contract in `SC/native-control-v2.schema.json` and `S/NativeContracts.swift`. Keep the current v1 browser/media/telemetry/replay contracts intact. Route v2 native requests explicitly; never reinterpret an old tree-path reference as a new opaque handle. Existing v1 completed actions remain readable through their original idempotency identity. New legacy native mutations must either use a tested compatibility adapter with genuinely valid new refs or return a migration-required error instructing callers to observe through v2. The default plan is explicit migration-required refusal for old native mutation refs.

Migrate internal native recipe and browser handoff callers to the new core without changing their externally promised prepare/submit/reconcile semantics. Internal recipe code receives a scheduler context, not a nested desktop lock. Freeze schema examples in A02 before dependent modules use them.

### Shared internal contracts

These are proposed interfaces; A02/A03 turn them into compiling types. Keep their responsibilities fixed even if Swift spelling changes:

| Type | Required information / behavior |
|---|---|
| `Deadline` | monotonic start/deadline; checked remaining time; injectable clock; never pass zero as an AX expiry |
| `AXHandle` | worker-local opaque handle; never encode a pointer or CF object in JSON |
| `AXRead<T>` | value, known absence, unsupported, invalid target, permission error, timeout, native failure; retain native error code |
| `TraversalResult` | nodes/matches, visited count, complete flag, truncation reasons, failed reads, continuation token |
| `NativeTargetRef` | producer/session/worker epoch, process generation, opaque window/element tokens, snapshot/subtree generation, expiry |
| `ActionContext` | action ID, request fingerprint, deadline, cancellation generation, lease epoch, delivery constraints |
| `NativeDispatchReceipt` | immutable dispatch facts, possible/emitted unit prefix, original outcome/verification and evidence IDs |
| `VerificationRecord` | append-only predicate result, identity, sampled times, evidence refs, causal confidence |
| `HeldInputRecord` | owner action/lease epoch, exact possible-down keys/buttons, emitted releases, unresolved cleanup |

Persist no native handles. Restart invalidates refs while preserving historical receipts. A saved snapshot is evidence, not fresh mutation authority.

### Dispatch and recovery rules

1. Strict decode, access/policy check, then durable same-key lookup; no live target lookup is needed to return a stored result.
2. Resolve target without mutation; acquire the global lease before focus, clipboard or input changes.
3. Commit intent; validate cancellation/deadline/identity/capability immediately before dispatch.
4. Persist dispatch-possible and a one-use permit tied to worker/lease/action epochs before sending permission to the AX worker or event emitter.
5. Receiver checks permit/cancellation/deadline and dispatches once. A lost permit acknowledgment means possible dispatch, never automatic resend.
6. Persist receipt; verify bounded predicates separately. Later reconciliation appends evidence without rewriting historical dispatch facts.
7. Release owned synthetic input and owned temporary state; unresolved input or outcome keeps the appropriate admission fence closed.

Cancellation before a permit exists can prove no dispatch. Cancellation after permission may only prove that later units stopped. Missing evidence means unknown. Current value equality can verify a state but cannot alone prove that a non-idempotent command committed exactly once.

### Default engineering limits to freeze in A01

Proposed starting values, not measured performance claims: request 1 MiB; native response 4 MiB; per-string 100 KiB; observation 1,500 nodes/depth 24; child page 128; observation 5 seconds; action 1–60,000 ms; ordinary AX call cap 250 ms or remaining budget, whichever is lower; control/status/cancel acknowledgment 250 ms under the owned blocked-worker fixture; cleanup attempt begins within 250 ms; overall response deadline plus 500 ms supervisor grace; at most one active mutation and eight bounded pending read requests. Allow a documented action-specific AX call cap where modal behavior requires it, never an unbounded call.

Freeze the thresholds before qualification. A measured failure is a failure; investigate or make a reviewed, documented contract revision and rerun the full affected set. Do not silently increase thresholds to hide a failed run. OS scheduling means these are qualification ceilings on a declared host, not a hard real-time guarantee.

## 4. Phases and module checklist

Execute sequentially by default. Within a phase use the listed module order. Each unchecked item is a separate Luna work unit.

| Phase | Module IDs | Deliverable | Specification |
|---|---|---|---|
| A | A01–A03 | Frozen scope, v2 contracts, test seams | [A — Contracts](phase-4-plan/A-contracts.md) |
| B | B01–B04 | Deadline-aware AX adapter and complete traversal | [B — AX foundation](phase-4-plan/B-ax-foundation.md) |
| C | C01–C05 | Native service, worker registry and ref invalidation | [C — Service and identity](phase-4-plan/C-service-identity.md) |
| D | D01–D05 | Durable receipts, scheduler, cancellation and recovery | [D — Scheduling](phase-4-plan/D-scheduling-recovery.md) |
| E | E01–E04 | Verifier and semantic actions | [E — Semantics](phase-4-plan/E-semantic-actions.md) |
| F | F01–F03 | Independent fixture, fault controls and runner | [F — Fixtures](phase-4-plan/F-fixtures.md) |
| G | G01–G05 | Geometry, input ownership, pointer and key dispatch | [G — Foreground input](phase-4-plan/G-foreground-input.md) |
| H | H01–H03 | Insertion, clipboard and text qualification cases | [H — Text](phase-4-plan/H-text.md) |
| I | I01–I03 | Scroll/search, menus and standard drag | [I — Composite interactions](phase-4-plan/I-composite-interactions.md) |
| J | J01–J03 | CLI/profile/handoff integration and compatibility | [J — Integration](phase-4-plan/J-integration.md) |
| K | K01–K08 | Offline, live fault, real-app and environment evidence | [K — Qualification](phase-4-plan/K-qualification.md) |
| L | L01–L02 | Qualification ledger and final completion audit | [L — Completion](phase-4-plan/L-completion.md) |

- [x] A01
- [x] A02
- [x] A03
- [x] B01
- [x] B02
- [x] B03
- [x] B04
- [x] C01
- [x] C02
- [x] C03
- [x] C04
- [x] C05
- [x] D01
- [x] D02
- [x] D03
- [x] D04
- [x] D05
- [x] E01
- [x] E02
- [x] E03
- [x] E04
- [x] F01
- [x] F02
- [x] F03
- [x] G01
- [x] G02
- [x] G03
- [x] G04
- [x] G05
- [x] H01
- [x] H02
- [x] H03
- [x] I01
- [x] I02
- [x] I03
- [x] J01
- [x] J02
- [x] J03
- [x] K01
- [ ] K02
- [ ] K03
- [ ] K04
- [ ] K05
- [ ] K06
- [ ] K07
- [ ] K08
- [ ] L01
- [ ] L02

## 5. Execution rules for Luna

Read this master once, then only the selected phase card, its dependencies' handoffs, and the named source files. Use symbol search rather than stale line numbers. Do not reread all prior evaluation conversations or delegate to other agents unless the user explicitly requests it.

Each module has one bounded deliverable. If a card has several named substeps, implement them in order and checkpoint after each. For larger modules (C03/C04, D03/D04, G03, H02), use three separate Luna turns: interface/fake tests, implementation, then integration/verification. Name their intermediate handoffs `<ID>-1`, `<ID>-2`, `<ID>-3`; only close the parent after all three pass. If the diff needs an unrelated subsystem or a contract change, record the dependency and stop that module at a reviewable boundary; do not improvise an alternative backend. Prefer a focused source file plus focused tests; schema/example updates are allowed necessary companions. Do not refactor the entire runtime at once.

Preserve unrelated work and old evidence. No resets, blanket cleanup, user-app termination, TCC reset, automatic permission grants, daily-profile reuse, secret logging, paid model calls or live model evaluations are required by this plan. Current host-denied targets remain denied. Do not execute reserved tests merely because a test command exists.

Module tests below are planned acceptance work. Execute them when implementing the module under a user instruction that includes implementation and verification, or when separately authorized. This planning turn runs no tests. Build alone does not establish qualification.

### Reusable implementation prompt

> Implement only module **<ID>** from `docs/macos-driver/phase-4-completion-plan.md` and its linked phase card. Read the master architecture/contracts and the dependency handoffs first. Preserve unrelated changes and current policy restrictions. Follow the module's ordered steps, exact file responsibilities and acceptance cases. Implement and verify the focused module; do not run deferred live tests. Record changed files, exact commands/results, remaining limitations and the next module in `docs/macos-driver/phase-4-plan/handoffs/<ID>.md`. Mark the module complete only with its required evidence. If a dependency or qualification prerequisite is unavailable, record the concrete blocker without weakening the contract.

### Handoff format

Create a short per-module record with: ID/status (`planned`, `implemented_unverified`, `passed`, `blocked`); dependency versions; files and public interfaces; tests run with result artifact paths; failures and fixes; untouched limitations; next ID. Separate mock results from live evidence. Mark a tracker checkbox only for `passed`, and never convert a blocked live module into passed because its runner was written.

### Command conventions

From the repository root, existing commands are:

```sh
swift build --package-path runtime/macos-driver
swift test --package-path runtime/macos-driver --filter <TestClass>
python3 -m unittest discover -s tools -p 'test_phase4_*.py'
```

Test class names in cards are proposed names to create. The Python discovery command becomes meaningful after those test files exist; zero discovered tests is not a pass. The proposed live runner is `tools/qualify_macos_phase4.py` with `--suite`, `--cases`, `--run-dir`, `--scope-file`, and `--seed`; F03 defines these arguments. Commands shown in K are unavailable until F03/J are implemented. Always use the binary built from the recorded source; do not let the wrapper silently select a different stale build.

## 6. Final gate

Phase 4 is complete only when all required module gates and all applicable rows in the frozen A01 matrix pass, including keys/pointer/scroll/cancellation and TextEdit/Finder/Calculator. Every required result needs an independent oracle, immutable artifacts, matching input hashes and cleanup evidence. Unsupported optional variants remain listed. Any required deferred, blocked, inconclusive or not-run row keeps completion false. Updating Phase 4 must not reopen Phase 10 or imply the whole product is release-ready.

## 7. API references and known limits

Use current local SDK declarations when implementing, and verify availability on the qualification build. Apple's [AX timeout documentation](https://developer.apple.com/documentation/applicationservices/1459345-axuielementsetmessagingtimeout?changes=l_4) specifies object-specific timeout behavior and the special meaning of zero. Apple's [event-posting API](https://developer.apple.com/documentation/coregraphics/cgevent/post%28tap%3A%29) posts an event into the stream; application acceptance therefore needs separate evidence. Apple's [pasteboard change-count documentation](https://developer.apple.com/documentation/appkit/nspasteboard/changecount?changes=l_6) supports detecting ownership changes. The plan's conservative clipboard limitation follows from the absence of an atomic compare-and-restore operation in the interface being used: a pre-write count check alone cannot eliminate every concurrent-writer race.

## 8. Blockers and prescribed responses

| Blocker | Next action for Luna | What must remain unclaimed |
|---|---|---|
| Same-label window/control identity cannot be proved | Preserve retained instance/session ownership; invalidate uncertain refs; require fresh selection. Add a narrowly scoped public identity strategy only with tests. | Exact continuity based only on title, path or geometry. |
| AX call remains blocked despite messaging timeout | Keep supervisor responsive, fence/terminate only the owned worker after grace, preserve unknown dispatch, reconcile with fresh public evidence. | Cancellation of application work already delivered. |
| New executable/service lacks AX or event-posting readiness | Implement/test with fakes; record the specific executable identity and missing permission; schedule normal user permission setup when live qualification resumes. | Permission success inferred from an older binary or another process. |
| Fixture does not advertise reveal or typed attribute | Add a genuinely supporting owned fixture control and a separate unsupported-target case. | Positive support from a forced setter or synthetic success stub. |
| Application text model ignores AXValue changes | Preserve exact replacement semantics; add/qualify an explicit alternative insertion mechanism for the workflow, selected before dispatch. | Application acceptance from AX read-back alone. |
| Pasteboard representation cannot be restored or ownership races | Refuse the stronger preservation mode or report the declared limited mode; preserve observed newer contents; keep cleanup uncertainty visible. | Atomic restoration or universal clipboard preservation. |
| Input watchdog itself dies while a key/button may be down | Retain durable possible-down state, fence new input, perform only justified owned cleanup on recovery. | Guaranteed immediate cleanup after every process/OS failure. |
| A real-app workflow needs a missing operation | Return to the owning E/G/H/I module, add the smallest explicit supported operation, then rerun relevant qualification. | A shell/UI-automation workaround outside the driver satisfying its acceptance test. |
| Required lab/app case is still deferred or unavailable | Finish code, offline verification and runner preparation; leave that case deferred/blocked and Phase 4 qualification open. | Full completion through relabelling the case optional. |
| Source/build changes after a passing run | Preserve historical evidence; rerun affected cases and the final cohesive qualification cohort for the selected build. | Qualification automatically inherited by an untested binary. |

## 17 October 2026 I–K update

The [I–K implementation/offline record](phase-4-plan/ijk-completion-status.md) and refreshed module handoffs supersede earlier planner-only/disabled-route notes. I's automatic behavior is implemented through bounded internal adapters; the public surface exposes exact individual actions, not generic app-title recipes or an automatic public app-launch/close workflow. Application-specific observation/lifecycle adapters remain recipe responsibilities and are not claimed as qualified.

The user reopened owned fixture, browser, TextEdit/Finder/Calculator scratch workflows and available non-disruptive display checks on 17 October 2026. Permission resets, lock/logout, keyboard-layout changes and unavailable lab/hardware cases remain excluded. K02–K08 remain unchecked: passing owned slices and profile/browser regressions do not replace missing composite/fault/app adapters or mandatory lab evidence. See [current K continuation status](phase-4-plan/k-continuation-status.md).
