# A01 — Frozen scope and qualification decisions

Status: **A01 passed for scope definition only**. No runtime behavior or qualification result is claimed.

## Scope and version policy

- Phase 4 covers the complete required P03 native route. Positive support is required for bounded observe/resolve, press, ensure-boolean, numeric value, focus, range selection, replace, insert, append, key/hotkey, foreground move/click, clipboard paste, scroll/reveal, menu/modal, standard drag, cancellation, and reconcile. Each operation has a distinct positive row and relevant refusal/recovery rows in `acceptance-matrix.json`, mapped to later module and original test IDs.
- Use an explicitly versioned native v2 contract. Preserve v1 behavior and historical idempotency identities. Do not reinterpret old tree-path references as opaque v2 refs; legacy native mutations default to migration-required refusal. No adapter fallback may evade a denied or incompatible route.
- Qualification is per operation, route, exact OS build, app/backend/helper versions, session/display/input configuration and evidence cohort. The OS build is a recorded qualification input, not a hardcoded assumed support level. Source/schema/backend changes invalidate affected evidence and require the affected cases and cohesive final cohort to be rerun.
- A case passes only with its independent application oracle, correct dispatch/outcome/verification accounting and cleanup evidence. Fixture evidence is separate from real-app/lab qualification. Any required deferred, blocked, inconclusive or not-run case keeps Phase 4 qualification open.

## Proposed limits frozen for this plan

The `proposed_limits` object in the matrix copies the master plan's proposed ceilings: 1 MiB request, 4 MiB native response, 100 KiB per string, 1,500 nodes/depth 24, 128-child pages, 5-second observation, 1–60,000 ms action timeout, ordinary AX cap of 250 ms or remaining budget (whichever is lower), 250 ms control/status/cancel acknowledgment in the owned blocked-worker fixture, cleanup attempt beginning within 250 ms, response deadline plus 500 ms supervisor grace, one active mutation and eight pending read requests. A documented action-specific AX cap is allowed for modal behavior but must remain bounded. These are **proposed, frozen-for-this-plan qualification limits**, not measured performance claims or hard real-time guarantees. A failure requires investigation or a reviewed contract revision and rerun of affected qualification; thresholds must not be silently raised.

## Input and text scope

- Required pointer tier: foreground move and separately qualified left single-click, left double-click and right-click; standard left-button drag is a separate required operation. Middle-click, triple-click, modifier-click variants, long-press, sustained/relative gestures, multi-touch, arbitrary canvas automation and exact-window background injection remain visibly optional until added and qualified. A refusal test does not count as positive qualification.
- Required keys use an explicit named key/modifier set, ordered bounded units, emitted-prefix accounting and owned key-up cleanup. Unknown keys/modifiers are refused.
- Text operations must keep replace, insertion, append and paste semantics distinct, with explicit mode/mechanism. Fixture text covers ordinary Unicode, multiline, emoji, combining characters and RTL. IME composition is qualified only on named tested configurations; unsupported composition is refused or reported honestly. Secure-field input is outside scope; refusal and redaction remain required.
- Semantic/background, exact-window background and foreground-pointer delivery are distinct capabilities. A requirement may not silently downgrade to another route.

## Deferred evidence and release boundary

The Phase 10 backlog remains authoritative. The matrix marks the reserved real-session permission transitions (T07), designated display/input hardware configurations (T09), process/window replacement races (T26), real TextEdit/Finder/Calculator workflows (T32–T34), IME/device-specific proof, Activity Monitor comparison (T36), observer-overhead/latency benchmark (O03), and OS/device matrix as `deferred` where applicable. These are not optional passes and have no A01 evidence artifacts. Mocked/fault-injected fixture cases may qualify implementation behavior but cannot replace those live rows. Phase 4 remains implementation complete / qualification pending until every required deferred case is run with its required evidence.

## Matrix conventions

- Every row uses exactly: `case_id`, `operation`, `required`, `original_test_ids`, `owner_module`, `environment`, `oracle`, `preconditions`, `expected_dispatch`, `expected_verdict`, `status`, `evidence`.
- Initial ordinary rows are `not_run`; Phase 10 reserved cases are `deferred`. Evidence is empty for unrun rows and states the deferral source for deferred rows.
- Original T-series IDs come from `test-plan.md`; future implementation ownership uses the module IDs in the Phase 4 plan. Composite operation labels in negative rows identify the relevant contract paths; each required operation still has its own positive case.
- Existing test-plan scenario ceilings are proposed execution ceilings, not measured performance. The numeric engineering limits above are the master plan's proposed defaults.

## A01 review notes / ambiguities

- T17 asks for hover/move plus single/double/right/middle/triple/modifier/long-press variants, while A01 explicitly makes only left single/double and right required. The matrix records hover/move with the required foreground pointer row; optional click variants remain excluded from required positive scope.
- T18–T20 distinguish editing, IME/secure handling and clipboard. The matrix maps normal insert/replace/append to required native cases and treats IME as configuration-specific, while secure entry stays excluded with refusal/redaction required.
- The deferred backlog's T32–T38 real-app/browser matrix is broader than the A01-requested TextEdit/Finder/Calculator rows. Only A01's named native workflows are added here; the remaining browser/Codex routes are governed by their source matrix and remain outside this A01 native acceptance set. T32–T34 themselves are explicitly deferred, not waived.
- The master plan lists replacement races under T26 in the deferred backlog, while T02/T04 already define deterministic identity/traversal negatives. The matrix keeps both: fixture-level negatives can run under their owning module; the real replacement-race evidence remains deferred.
- The completion plan calls these thresholds defaults to freeze in A01 but labels them proposed. This record freezes them as plan-level qualification ceilings only; no claim is made that any host met them.

## A02 implementation status

A02 passed offline contract verification on 2026-10-16; details and limits are in `handoffs/A02.md`. Native v2 requests remain intentionally non-dispatching until dependent runtime modules land. This status is implementation evidence only and does not change any qualification matrix row to passed.

A03 passed offline interface/fake verification on 2026-10-16; details and boundaries are in `handoffs/A03.md`. Executor confinement remains a documented responsibility of the worker owner, not a compile-time guarantee of these protocols. No live qualification status changed.

B01 passed offline monotonic deadline/checkpoint tests on 2026-10-16; see `handoffs/B01.md`. Existing live AX integration remains unchanged. Cancellation is only checked between calls; no blocked-call interruption is claimed.

B02 passed offline adapter and full-suite verification on 2026-10-16; see `handoffs/B02.md`. AX actions remain unwired. The local beta SDK compile is not a release OS support qualification.

B03 passed offline complete-scope traversal verification on 2026-10-16; see `handoffs/B03.md`. It inherits the caller's parent deadline and returns incomplete when any eligible scope cannot be proven complete. The resolver remains unwired from the existing live Accessibility path; no live qualification status changed.

B04 passed offline observation-schema and continuation-authority verification on 2026-10-16; see `handoffs/B04.md`. Expansion accepts only a server-issued token and bounded page size; client paths/offsets are not authority. The observation endpoint and worker registry remain unwired pending service/registry modules; no live qualification status changed.

C01 passed local fake-payload IPC verification on 2026-10-16; see `handoffs/C01.md`. Separate work/control sockets, same-UID peer checks, bounded monotonic framing and instance correlation are implemented. Same-user malicious-process isolation and all service lifecycle/worker behavior remain later work; no live qualification status changed.

C02 passed offline lifecycle verification on 2026-10-16; see `handoffs/C02.md`. The private service runs a bounded readiness/status/close loop, persists only owned-child identity, and refuses cleanup when a PID has been reused. Its idle exit is safe only while work remains non-dispatching; C03 must connect worker activity and fencing before the work lane can accept operations. No live qualification status changed.

C03 passed offline worker verification on 2026-10-16; see `handoffs/C03.md`. Worker work and control use separately inherited socketpairs, readiness is nonce/epoch checked, and fake hung work remains cancellable without blocking the independent control reply. The worker exposes only no-op commands; native AX and mutation dispatch remain off. Durable recovery fencing must be connected before D permits mutation. No live qualification status changed.

C04 passed offline registry verification on 2026-10-16; see `handoffs/C04.md`. Target references retain worker-local backend handles and bind process/producer/session/worker/generation/expiry identity. Resolve rechecks process and backend ownership and proves direct ancestry using bounded, cancellable AX traversal. Descriptive strings are not identity. The live service and observer integration remain C05 work; no live qualification status changed.

C05 implementation is present but remains `implemented_unverified`; see `handoffs/C05.md`. The current source builds, and earlier focused fake-backend/worker tests passed before the final continuation-budget and process-termination-hook refinements. The C05 tracker item remains unchecked until those focused tests are rerun. No live AX permission, notification, process-exit or observer-lifetime qualification is claimed.

D01 and D02 implementations are present but remain `implemented_unverified`; see their handoffs. D01 adds transactional receipt persistence and an early replay lookup. D02 adds a canonical per-user GUI-session lease, durable lease epochs and a recovery index independent of journal state directories. Latest Swift build passes, but no focused or full test suite was run for these current revisions; their tracker items remain unchecked. No mutation-dispatch capability is enabled by these modules.

D03 implementation is present but remains `implemented_unverified`; see `handoffs/D03.md`. The worker accepts a bounded one-use permit envelope and deduplicates it within the worker epoch, but its only action result remains explicitly `not_dispatched` / `not_implemented`. No native mutation endpoint is connected or enabled. Focused reducer/permit/journal fault tests remain required before marking D03 complete.

### D04 implementation note — 2026-10-16

- Request-scoped cancellation now uses the independent worker control lane, with bounded pre-start tombstones so a control frame that overtakes its work frame cannot leave the later request undispatched by accident.
- Cancellation acknowledgments remain separate from historical action reports. Client interruption is represented by a coordinator hook; public CLI wiring remains deferred until the action route is enabled.
- D04 is compile-checked only (`swift build --package-path runtime/macos-driver`); its tracker checkbox remains unchecked pending focused fault-injection and package verification.

### E01 implementation note — 2026-10-16

- `native.wait` now runs in the owned AX worker and returns bounded, digested predicate evidence. It supports typed current-state reads only; evidence does not expose the read value.
- The observation's owning window is the current visibility boundary. Nested scrolling/viewport clipping remains a separate semantic interaction capability.
- E01 is compile/schema-checked only; tracker remains unchecked pending focused verifier tests and package verification.

### E04 implementation note — 2026-10-16

- Reveal uses the public AppKit AXScrollToVisible action only when available at runtime and advertised by the target; it verifies visible geometry and never falls back to synthesized input.
- Apple documents `NSAccessibility.Action.scrollToVisibleAction` as the AppKit action; local SDK inspection plus `#available(macOS 26.0, *)` resolves compatibility.
- E04 remains unchecked pending focused fake-backend and live fixture qualification.

### G02 implementation note — 2026-10-16

- Event units are permit/action/worker scoped and serialized. A successful CoreGraphics post is only recorded as an emission; application effect remains unknown.
- The real emitter is not connected to public dispatch. No held-input sequence may be enabled before G03's independent watchdog owns down/up state and emergency release.
- G02 is limited pending sequence/cancellation tests and G03 watchdog integration.
- G03 now launches an independent watchdog subprocess with a dedicated parent-liveness socket, durable held-input ledger, targeted internal cancellation signal, and cleanup-aware close. It remains limited because public native action routing and independent runtime qualification are still absent; keep event dispatch disconnected until those gates pass.
- G04/G05 add fail-closed pointer and physical-key sequence planners. Their proof objects and sequences are not wired to dispatch; do not route any real events until G03's independent watchdog and per-unit freshness checks exist.
- I01 accepts only bounded integral pixel-wheel plans through a declared foreground mechanism and adds a bounded reveal-search state machine; no semantic fallback or live scroll route is implied.
- H01 supports explicit selected-text AX insertion/append only when exact text and UTF-16 selection baselines match; `unicode_text` remains a no-dispatch path. AX read-back never substitutes for the independent fixture document-model oracle.

- J01 exposes only the currently implemented semantic AX allowlist through the durable service coordinator. Foreground/composite routes stay no-dispatch, and v2 reconciliation remains unavailable until independent causal evidence is connected. J02 now routes native form profile prepare/submit/reconcile through a service-owned lease and v2 worker refs; browser handoff migration and focused/live qualification remain open.
- J03 doctor rows separate implementation from readiness and qualification; static host readiness never claims a specific target is qualified.


### C–E completion decisions — 2026-10-17

The [C–E completion record](cde-completion-status.md) supersedes historical build-only notes above for C05/D/E. Their module implementation gates pass offline; full Phase 4 remains unqualified.

- New v1 native mutations now return MIGRATION_REQUIRED. Historical v1 results still replay; opaque v2 observation authority is required for new work.
- select_item is an additive v2 semantic operation, restricted to a writable selected attribute on a row in a table/outline or a radio item in a tab group. It requires expected_boolean. It does not replace the frozen range-selection acceptance row or qualify any app family.
- Text preconditions/readback compare exact UTF-16 code units. Unicode canonical equivalence is insufficient for exact replacement.
- Visible-within-container means nonempty intersection after clipping every bounded authoritative ancestor viewport up to the exact retained container. It does not attest absence of overlays/occlusion.
- A native wait receives its declared monotonic budget and at most 500 ms response grace. Work-lane queue waiting and all frame segments share one deadline; partial traffic does not renew it.
- Default SIGINT terminates the short-lived CLI; the supervisor detects client EOF and requests future-unit cancellation while retaining durable action ownership.


### F–H implementation completion — 2026-10-17

The [F–H completion record](fgh-completion-status.md) supersedes older compile-only/planner-only notes for F/G/H. Module implementation/offline gates pass; live acceptance is still pending.

- Runtime fault hooks require the compile flag MACOS_DRIVER_FAULT_INJECTION plus a private owned-fixture scope. Normal binaries ignore the environment activation request. Fixture/harness barriers remain independent and cannot provide runtime acceptance evidence.
- Named keys are physical mappings; explicit physical:0 through physical:127 is supported. No logical letter-to-layout mapping is inferred. Paste uses Command+physical:9 only for verified com.apple.keylayout.US/ABC, checked before every unit; no input-source changes occur.
- Paste requires text.clipboard_preservation=supported_best_effort, expected_current, range_start/range_length, clipboard delivery and allow_foreground. Original supported rich/plain representations are private memory only. A nil/unreadable pasteboard inventory is unknown and refuses, rather than being treated as empty.
- Pasteboard change counts are not an atomic compare-and-swap; observed newer writers are preserved, and immediate restoration after a blocked provider/process/OS failure is not guaranteed. OS/provider timeout and live race behavior remain K qualification. Unknown cleanup is an admission fence.
- selected_text is the implemented insertion/append mechanism. unicode_text is explicitly refused; IME/dead-key equivalence is unqualified. Append requires the selection already at the verified end; no hidden selection/value replacement occurs.
- The runner has eight positive fixture adapters (the earlier six plus insert and append). Missing fault/clipboard/real-app/environment adapters report blocked; their existence is not inferred from a passing offline suite.
