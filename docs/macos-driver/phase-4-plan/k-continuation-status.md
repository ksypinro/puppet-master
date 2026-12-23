# K continuation status — 24 October 2026

**K is not complete. The user chose to keep the clipboard action fenced and continue offline work.** The earlier reopened scope covered owned fixture/browser, TextEdit/Finder/Calculator scratch workflows and available non-disruptive display checks; [its recorded scope file](../../../evals/macos-driver/phase4/scopes/2026-10-19-k-owned.json) is historical and expired. The current continuation runs no live mutations or operator disposition. Permission resets, lock/logout, keyboard-layout changes and the excluded reserved cases remain deferred.

## Previous semantic failure and completed recovery

The [19 October fault cohort](../../../evals/macos-driver/phase4/runs/2026-10-19-k-current-faults/phase4-qualification.json) passed cancellation before permit, after key-down and after mouse-down, including independent release timing. Its reconciliation case failed **during preparation**, before the planned lost-client cut: the draft setter dispatched once, but its readback was unavailable. The immutable receipt is `dispatched / unknown / unknown`, one emitted unit, cleanup `not_required`. This is not evidence of a duplicate action or of a successful reconciliation case.

The old harness then closed the service and fixture before checking the journal. It replaced the original failure with a generic cleanup message. Both processes have exited; their public UI evidence is no longer available. The [read-only investigation](../../../evals/macos-driver/phase4/runs/2026-10-19-k-current-faults/recovery-investigation.json) confirms the desktop recovery index still contains action `0fd4d21d-9b4a-414d-976e-d10f8a68ae8d` and its retained journal. No journal/index entry was deleted or rewritten. Policy and focus/geometry cases were blocked after this failure.

The original receipt omitted the AX read failure kind and code, so the exact native reason cannot be reconstructed. Transient AX messaging timeout, invalidated target and exhausted action budget must not be conflated. The private fixture oracle observed the draft change, but it is not an authorized public causal receipt and cannot clear the fence.

**Recovery follow-up:** the separately specified operator disposition below has now been implemented and explicitly approved for this action, preserving the original unknown receipt and prohibiting replay. The existing public reconciler only clears fences using trusted causal acceptance plus complete cleanup, or authoritative no-dispatch evidence. Neither exists for this action. Do not manufacture either, relaunch a same-label target as the original, edit the index, or switch state directories to continue mutations. A terminal abandonment/operator disposition would need an explicit contract and authorization; it is not implicitly equivalent to accepted or not-dispatched.

## Closed-target recovery implementation

The local operator commands `recovery-inspect` and `recovery-abandon` now implement the separate administrative disposition described above. They require the exact retained receipt, expired authority, affirmative process exit, no pending profile/clipboard recovery, and exclusive desktop lease ownership with no held input. Eligible terminal unknown receipts are either a single semantic call without input cleanup or a nonzero input prefix with complete cleanup. The input-prefix extension is independently tested and does not reuse the earlier action acknowledgement. The disposition is committed before releasing only the matching index entry. Tests cover interruptions around audit commit, exact retries, malformed records, wrong receipt, live target, pending cleanup and other outstanding fences. Historical receipts and idempotency keys remain unchanged.

The [actual retained-action inspection](../../../evals/macos-driver/phase4/runs/2026-10-19-k-recovery-inspection/inspection.json) confirms the original unknown receipt and affirmative target exit. Receipt SHA-256: `d5db8d1f5313785cb57da0b715a569d2747048889e74e478ff9f29a9028a0e0e`. The user explicitly approved abandonment and resumption of authorized tests. [The recorded disposition](../../../evals/macos-driver/phase4/runs/2026-10-19-k-recovery-inspection/disposition.json) is `operator_abandoned_unknown`. [Postflight verification](../../../evals/macos-driver/phase4/runs/2026-10-19-k-recovery-inspection/disposition-verification.json) confirms unchanged original action/event/receipt history, only the named index entry resolved, and no other outstanding index entries. No action was replayed. This does not qualify the failed reconciliation case or reduce the frozen matrix. The [runtime recovery contract](../../../skills/macos-driver/references/runtime-status.md#closed-target-operator-recovery) specifies the operator workflow.

## Repairs implemented after the failure

- Text replacement retries only a native `cannotComplete` **readback**, at most twice after the first read. It retains the original deadline/cancellation token and revalidates the same issued reference. It never repeats the setter or retries a mismatching value, permission failure, invalid target, unsupported attribute, or absent value.
- Security preflight retains native read failures instead of masking them as unsupported capability. Secure/unknown text values remain protected.
- Failed text readback retains the safe failure category/context and native error code, without text contents. Failed profile preparation identifies the durable native action for investigation.
- Cleanup inspects the journal before closing the service or app. An unresolved journal retains both recovery targets and scratch state. Cleanup details and the original execution failure are retained separately.
- The gate now excludes stale-source and unclean reports from the current passing-row count, as well as rejecting full qualification. Historical passes cannot inflate current progress.
- Regression tests cover transient/permanent read failures, bounded retries, cancellation/deadline/ref invalidation, sensitive-value non-disclosure, recovery-target preservation, and original failure retention.

These changes require fresh live qualification. They do not retroactively change any retained failed result or prove the live failure is repaired.

## Evidence and qualification limits

Post-recovery live evidence, recorded before the later clipboard/recovery repairs (now historical):

- [Four-case fault cohort](../../../evals/macos-driver/phase4/runs/2026-10-19-k-recovered-faults/phase4-qualification.json): all four selected cases passed; cleanup complete. Cancellation acknowledgements were 27.8–29.5 ms; independent key/mouse release latencies were 144.3/31.8 ms, below 250 ms. This includes a new successful lost-client/public-receipt reconciliation run, not a reclassification of the abandoned action.
- [Native-form regression](../../../evals/macos-driver/phase4/runs/2026-10-19-k-recovered-native-form/profile-regression.json): passed with complete cleanup and unchanged sources.

Historical and offline evidence:

- [Last complete normal cohort](../../../evals/macos-driver/phase4/runs/2026-10-18-k-current-cohort-03/phase4-qualification.json): **18/18 selected cases passed**, including supported clipboard preservation and Calculator's intermediate 20/final 60, with complete cleanup and unchanged sources at the time.
- [Prior offline report](../../../evals/macos-driver/phase4/runs/2026-10-18-k-refresh-offline-03/phase4-qualification.json): **291 Swift + 54 Python tests passed** before the latest repairs.
- [Latest offline report](../../../evals/macos-driver/phase4/runs/2026-10-21-k-offline-interruption/phase4-qualification.json): **321 Swift + 58 Python tests passed**, with unchanged source hashes and complete offline cleanup. This includes the earlier clipboard/recovery fixes and the new interruption/report validation work detailed in the [21 October offline record](k-offline-interruption-2026-10-21.md).
- The 19 October fault run passed cancellation but failed overall with unresolved recovery. Earlier policy, geometry-interference and reconciliation passes are historical evidence only.
- Native-form and headed-picker regressions from 17 October are historical; the headed-picker rerun has not started because the new clipboard fence remains unresolved.

Do not add historical passes across different source versions. The [generated gate](../phase-4-qualification.json) remains false; no full K module is admitted by these partial results.

## Current clipboard blocker and repairs

The [post-recovery normal cohort](../../../evals/macos-driver/phase4/runs/2026-10-19-k-recovered-cohort/phase4-qualification.json) passed 11 cases, then failed `A01-OP-clipboard_paste`; six later cases were blocked. Action `11e85d40-4cf6-42dc-93d2-62168dc9869a` remains `dispatched / unknown / unverified`, two emitted units, cleanup `complete`. Its retained journal is `/var/folders/_y/4j0prlr92lv9hf9jyw3gdj8r0000gn/T/p4-lcswwq20/journal`. Clipboard ownership progressed through prepared, written and restored. The private oracle saw one paste followed by key/modifier releases; it is not public causal evidence and cannot establish acceptance.

The original report omitted the watchdog stop reason, so the precise native failure is unproven. The post-trigger path depended on fresh AX layout/focus reads even though only the fixed paste plan's two owned key releases remained. Those releases now retain token, ordinal, deadline and cancellation checks without AX reads. Pre-trigger checks and other input operations are unchanged. The dispatcher now records an allowlisted stop reason on partial input. Offline regression changes focus/layout and rejects any attempted AX read during those two releases.

The harness retained recovery scratch and service, but its fixture exited after the runner's shell ended. Shell process-group teardown is a hypothesis, not proven cause. Owned fixture launch now uses an independent process session; normal cleanup still terminates its exact child. This improvement needs live requalification.

[Fresh recovery inspection](../../../evals/macos-driver/phase4/runs/2026-10-19-k-clipboard-recovery-inspection/inspection.json) confirms target process exit and original receipt SHA-256 `f7db3dcec4074a3697bb4905ae3b9133693261211c92e38ec034f2e3777c93b8`. The canonical held-input ledger is clear, clipboard restoration is recorded, and no profile recovery is pending. The receipt-bound [proposed operator command](../../../evals/macos-driver/phase4/runs/2026-10-19-k-clipboard-recovery-inspection/proposed-disposition.json) is prepared but **not executed**. The user explicitly declined abandonment and selected continued offline work under the [runtime recovery contract](../../../skills/macos-driver/references/runtime-status.md#closed-target-operator-recovery); approval for `0fd4d21d-9b4a-414d-976e-d10f8a68ae8d` does not cover this action. Abandonment preserves unknown acceptance, forbids replay, and cannot turn the failed cohort into a pass.

Live resumption is deferred by the user. If the user later explicitly authorizes recovery for this exact action, obtain a fresh inspection and current binary identity; the old prepared command is historical. Verify unchanged action/event/receipt history and only its index entry resolved, then run a fresh clipboard-focused case before the full normal/fault/native-form/headed-picker cohorts. Stop again on any unresolved cleanup or unknown action. Do not merge historical passes into current qualification.

## Offline continuation — 21 October

The dispatcher now preserves a validated emitted prefix if the subsequent watchdog shutdown acknowledgement is lost or malformed. Cleanup and outcome remain unknown. An emitter exception or invalid receipt after a possible event post records `emission_acknowledgement_lost`; an empty confirmed prefix in that case yields unknown dispatch, never authoritative zero dispatch. Execution/shutdown replies must have consistent identity, ordinals, event kinds, timestamps, unknown application effect and bounded cleanup state. Invalid replies cannot assert successful cleanup.

Deterministic offline tests cover every prefix of four-modifier hotkeys, double-clicks and drags for cancellation, deadline, guard failure and control loss; possible-emission response failures; restart release from durable owned ledgers; malformed replies; and immutable journal/fence behavior. All emitters and physical-state providers are fake. These checks do not establish live routing, process EOF handling or the 250 ms real cleanup bound. No additional frozen row adapter is counted complete.

[Retained-state verification](../../../evals/macos-driver/phase4/runs/2026-10-21-k-offline-continuation/retained-fence-verification.json) confirms the named index entry remains unresolved, no disposition was written, and original action/event/receipt history is unchanged. [The recorded operator decision](../../../evals/macos-driver/phase4/runs/2026-10-21-k-offline-continuation/operator-decision.json) retains the user's offline-only choice.

## Remaining implementation and qualification

**31 of 36 frozen rows have adapters; 5 still lack complete adapters.** The [detailed remaining-work table](k-remaining-work-2026-10-18.md) lists every row and implementation approach. The remaining frozen-row adapter work is OS/device coverage. The IME and observer benchmark adapters retain their explicitly documented capability/attribution limits. TextEdit, Finder and current available-display calibration are implemented but remain live-unqualified. Crash/recovery and held-input adapters are implemented with paired offline proof, but their live execution remains deferred. Excluded permission/session, replacement, composition, measurement and OS/device cases remain unqualified.

TextEdit's [owned read-only capability probe](../../../evals/macos-driver/phase4/runs/2026-10-18-k-textedit-capability/appkit-capabilities.json) established writable AppKit text attributes with unsupported enabled/subrole/protected attributes and a failed description read. K04 now implements the explicitly scoped capability boundary and driver-based save/reopen adapter described in the [TextEdit contract](k04-textedit-contract.md). Full live save/reopen evidence remains outstanding; no shell-written document counts as a workflow pass.

K02–K08 and L remain unchecked. Resume the authorized mutation campaigns against unchanged sources only after the new clipboard fence is resolved through its supported recovery contract. Every new uncertain action must be independently reconciled; the prior operator acknowledgement does not authorize abandonment of another action.

The failed `2026-10-19-k-recovery-offline` attempt is retained; missing Swift `try` annotations were corrected before the passing `-02` run.

## Scroll/reveal offline continuation — 24 October

The nested/virtual scroll fixture and all nine `A01-OP-scroll_reveal` adapter variants are implemented. Public observations drive bounded searches; independent app-local model and input records check effects. The runtime stops on partial/uncertain wheel reports and terminal searches cannot resume. The concurrent request recorder now allocates distinct artifact names under a lock.

The [source-bound offline report](../../../evals/macos-driver/phase4/runs/2026-10-24-k-scroll-offline/phase4-qualification.json) passes: **323 Swift tests and 68 Python tests**, with unchanged sources and complete cleanup. Normal and fault-injection builds also succeeded. Read-only verification confirms the retained action report and unresolved index entry are unchanged. Live scroll/reveal execution remains deferred, including semantic reveal availability, real event routing, cancellation timing and container replacement. This adds adapter coverage only; K remains incomplete and the clipboard fence remains in place.

## Menu/modal offline continuation — 24 October

All eight `A01-OP-menu_modal` variants are implemented: nested menu (including explicit right-click context opening), scoped duplicate label, disabled item, owned dismissal, delayed callback, cancellation before invocation, stale window and unknown callback completion. The fixture uses native AppKit popup/submenus and owned sheets. Observed `parent_token` links expose retained ancestry, and the adapter checks the actual popup/menu/window chain before each exact-reference menu action. Independent app-local records check callback identity/count, delayed commit timing and window replacement. Unknown completion is a returned callback with deliberately withheld application commit; it remains unverified, receives no retry, and runs last. It does not clear an uncertain runtime receipt.

The [latest offline report](../../../evals/macos-driver/phase4/runs/2026-10-24-k-menu-offline-02/phase4-qualification.json) passes **330 Swift tests and 80 Python tests**, with unchanged sources and complete cleanup. Normal and fault-injection builds succeeded. The initial [failed run](../../../evals/macos-driver/phase4/runs/2026-10-24-k-menu-offline/phase4-qualification.json) is retained: an existing concurrent-startup test closed the first listener before the second attempt finished, allowing legitimate sequential stale-socket replacement. The test now retains listeners through both attempts; production IPC behavior is unchanged.

Runtime fixes also recheck deadline/cancellation after the final menu-chain read, preserve the confirmed step count on a thrown press, stop on uncertain action reports, and distinguish affirmative zero-dispatch modal refusal from an unknown callback. Read-only verification confirms the retained clipboard action report and unresolved index entry remain unchanged.

**No live menu/modal run was performed.** Popup/sheet AX exposure, selected-window behavior, actual context-menu routing, callback timing and replacement races require a newly authorized live cohort. K02–K08 and L remain open; implementation coverage does not satisfy the qualification gate.

## Standard drag offline continuation — 24 October

All seven `A01-OP-standard_drag` adapters are implemented: accepted drop, rejected destination, occluded source, moved source, geometry change, cancellation at every prefix and target exit. The owned AppKit board transfers card A only from its real mouse-release handler. Public state is checked against independent input/model/drop records; rejected drops must actually reach column B, and cancellation may produce a partial drop without being mistaken for rollback. Durable receipt replay must produce no input or additional effect.

The default six-unit sequence is tested at prefixes 0–6. The geometry variant includes a refusal after preparation and a destination change while down followed by explicit cancellation. Automatic geometry/enablement guard failures at each prefix are separately tested offline. Destination enablement is now required during preparation and every guarded unit; the planner requires its exact source and same-window endpoints. A source-built read-only input sampler independently checks button state for the live cancellation/exit cases; it was built but not executed in this continuation.

The [latest offline report](../../../evals/macos-driver/phase4/runs/2026-10-24-k-drag-offline-02/phase4-qualification.json) passes **338 Swift tests and 90 Python tests**, with unchanged sources and complete cleanup. Normal and fault-injection builds succeeded. The prior passing run is retained; the final rerun adds rejection-versus-missed-target evidence checks. Read-only verification confirms the retained clipboard action report and unresolved index entry are unchanged.

**Historical target-exit design (superseded by the paired contract below):** the last variant exits the exact owned fixture after mouse-down. A confirmed emitted prefix plus successful owned release can still leave application outcome unknown. The runner retains that journal/fence and refuses overall case cleanup/qualification; independent button-up evidence does not establish application acceptance. It neither abandons that action nor changes journals to continue. This expected-uncertainty qualification/recovery contract needs resolution before a full live K pass can be claimed.

Live tests remain deferred. These adapters cover ordinary owned in-app card dragging, not cross-application pasteboard drag, trackpad or multi-touch behavior. K02–K08 and L remain open.

## Expected-unknown qualification contract — 24 October

The gate conflict is resolved by [K-expected-unknown-v1](k-expected-unknown-contract.md), implementing K03's existing boundary: permanently unknowable post-dispatch losses use deterministic fake-emitter tests, while live fault scenarios must be recoverable or authoritatively undispatched. Drag target exit now pairs a real exit after preparation/before emission with mandatory offline post-down guard, dispatcher, release, journal/fence and no-replay proof. No frozen row or required variant was removed. Live post-down OS behavior and latency are not claimed by this pairing.

The gate requires six named safety tests to pass exactly once in one current full offline report with valid artifact hashes and complete cleanup. It publishes `expected_unknown_safety` separately, with application acceptance explicitly not established and runtime fences unaffected. A live drag row cannot count as passed without its offline companion. A live unknown receipt, an operator abandonment, stale results or an unchecked expected-unknown label cannot replace clean live evidence.

The [current offline report](../../../evals/macos-driver/phase4/runs/2026-10-24-k-unknown-contract-offline-02/phase4-qualification.json) passes **339 Swift tests and 95 Python tests**, with unchanged sources and complete cleanup. The earlier passing run is retained; the final run additionally binds the contract document in the source inventory and checks that a live-only drag report cannot pass. All six required safety proofs are present.

Read-only inspection confirms the existing clipboard action report and canonical unresolved index entry are unchanged. No live fixture/input sampler, process termination, reconciliation or operator abandonment occurred. K remains incomplete; 25/36 rows have adapters and 11 remain. Next implementation work is crash recovery and held-input cleanup using this contract.


## Crash recovery and held-input adapters — 27 October 2026

Implemented `A01-NEG-crash_after_possible_dispatch` and `A01-NEG-cleanup_after_cancel` under the [paired qualification contract](k-expected-unknown-contract.md):

- Four recoverable cuts: client loss after call, worker self-exit after call, supervisor self-exit before receipt, and supervisor self-exit after receipt. Every live variant must preserve dispatch history, reject invented evidence, observe one independent commit, and resolve through genuine public causal evidence without resubmitting.
- All 16 modifier subsets plus double-click and stationary drag: 18 variants / 126 cancellation prefixes, exact prefix-plus-owned-release evidence, 250 ms acknowledgment/release checks, independent read-only input-up samples, and no-input replay checks.
- Journal barriers moved outside the journal lock. Fault-only self-exit is restricted to named recoverable cuts with process/action/nonce witnesses. No caller-selected PID kill or production crash switch.
- Mandatory offline proof expanded to 16 named tests. Production control parsing is exercised over real socketpairs with fake emitters for EOF and malformed/wrong-instance/oversized frames. All modifier subsets cover interruption, uncertain emission acknowledgments, and durable owned-input restart. Unconfirmed cleanup and foreign inputs remain fenced/refused.
- The gate requires both current offline proofs and complete live traces for all three paired rows. Unknown acceptance is never rewritten; no live watchdog death or post-loss latency is claimed.

[Current full offline report](../../../evals/macos-driver/phase4/runs/2026-10-27-k-recovery-offline-02/phase4-qualification.json): **343 Swift tests, one instrumented-only skip; 101 Python tests; zero failures; sources unchanged; cleanup complete**. [Separate instrumented offline checks](../../../evals/macos-driver/phase4/runs/2026-10-27-k-recovery-offline-02/fault-hook-validation.json): **7 passed**, including actual status access at all six journal barriers within 250 ms. No GUI fixture or real input emitter was run.

The first full run remains retained. Its subsequent repeated instrumented check exposed a test release-file permission publication race; the test now creates the file privately at creation, and both final validation sets pass. The failed instrumented log remains in `2026-10-27-k-recovery-offline/fault-hook.stdout.txt`.

[Retained-fence verification](../../../evals/macos-driver/phase4/runs/2026-10-27-k-recovery-offline-02/retained-fence-verification.json) confirms the original clipboard action report and unresolved canonical index entry are unchanged. No disposition or reconciliation was executed.

The refreshed gate reports `expected_unknown_safety=qualified_offline`, **0/36 current live rows**, and `phase4_complete=false`. Next implementation work is TextEdit's scoped capability and save/reopen workflow, followed by Finder and display calibration. Fresh live qualification remains conditional on the retained fence and explicit execution scope; excluded reserved cases remain deferred.


## TextEdit K04 implementation — 27 October 2026

Implemented `A01-REAL-textedit_create_save` with three qualification variants: Unicode plain-text create/save/close/reopen, changed-draft refusal, and duplicate-title refusal. The capability is restricted to the system TextEdit bundle/path and its standard `First Text View` editor, with affirmative writable attributes and explicit secure/disabled/read-only vetoes. Other applications retain their existing guards. Shortcut release tails permit only remaining key-up events after a command changes focus.

The adapter uses driver actions for all target document edits and file dialogs. A separately built read-only AX probe checks owned document content, URL, dirty state, close/reopen order and actual duplicate titles; exact UTF-8 bytes and file identity provide independent filesystem evidence. Preexisting/restored-document inventory reads metadata only. Unexpected restored documents preserve the app and stop the run. Unsupported dialog exposure, localization, or disambiguated duplicate titles block qualification. See the [K04 contract](k04-textedit-contract.md).

[Current full offline report](../../../evals/macos-driver/phase4/runs/2026-10-27-k04-textedit-offline-03/phase4-qualification.json): **349 Swift tests (one instrumented-only skip), 107 Python tests, zero failures, unchanged sources and complete cleanup**. [Instrumented offline checks](../../../evals/macos-driver/phase4/runs/2026-10-27-k04-textedit-offline-03/instrumented-validation.json): **16 tests passed** across document capability, key actions and fault hooks. The read-only probe was compiled but not executed. Earlier implementation/build attempts are retained.

[Retained-fence verification](../../../evals/macos-driver/phase4/runs/2026-10-27-k04-textedit-offline-03/retained-fence-verification.json) confirms the original clipboard action report and canonical unresolved entry are unchanged. No disposition or live desktop operation occurred.

**K04 implementation is complete; live qualification remains outstanding.** The refreshed gate retains `expected_unknown_safety=qualified_offline`, **0/36 current live rows**, and `phase4_complete=false`. Adapter coverage is **28/36**, with eight adapters remaining. Next implementation work is Finder's owned-window workflow, followed by display calibration. Live execution remains subject to the retained fence and the user's offline-only instruction.


## Finder K05 implementation — 28 October 2026

Implemented `A01-REAL-finder_create_rename_open` with all three required variants: create/rename/open, duplicate display names in distinct scratch parents, and controlled rename-conflict cancellation. Finder remains a shared process. Setup explicitly creates one owned scratch window, and the independent probe binds its returned ID to a unique AX/CG window. Existing windows are inventoried without reading their content trees; their metadata must remain unchanged except for focus.

Every target folder operation, navigation and conflict acknowledgment uses the native driver. The filesystem oracle checks exact directory identities, sentinel hashes and absence of unrelated changes across each transition. The evidence gate reconstructs the ordered workflow, requires independent conflict-modal and open-path evidence, and binds the full action/cleanup trace to raw requests and receipts. Cleanup checks the journal before closing only the owned window and cannot signal or terminate Finder. Unsupported window mapping, path/dialog controls, localization or runtime guards block qualification. See the [K05 contract](k05-finder-contract.md).

[Final full offline report](../../../evals/macos-driver/phase4/runs/2026-10-28-k05-finder-offline-02/phase4-qualification.json): **349 Swift tests (one instrumented-only skip), 118 Python tests, zero failures, unchanged sources and complete cleanup**. Eleven new Finder tests cover filesystem identity/content, preexisting window preservation, wrong path/title/generation refusal, uncertain-journal retention, safe cleanup, required modal evidence and tamper rejection. The source-built Finder probe compiled successfully; it was not executed. The initial probe compile error (Swift CFDictionary conditional cast) was corrected, and its log and earlier passing full run are retained.

[Read-only retained-fence verification](../../../evals/macos-driver/phase4/runs/2026-10-28-k05-finder-offline-02/retained-fence-verification.json) confirms the clipboard action report and unresolved canonical entry are unchanged. No live Finder window, probe, desktop input or recovery disposition was executed.

**K05 implementation is complete; live qualification is outstanding.** Adapter coverage is **29/36**, with seven adapters remaining. The gate remains `phase4_complete=false`, with **0/36 current live rows** and `expected_unknown_safety=qualified_offline`. Next implementation work is available-display calibration; reserved environment cases and live campaigns remain subject to their recorded scope and the retained fence.


## K08 available-display geometry implementation — 28 October 2026

Implemented `A01-REAL-display_input_geometry_hardware` with a dedicated owned AppKit calibration fixture and six required variants. Each available active display receives a 3×3 target grid in both supported desktop/AX coordinate spaces. Independent AppKit/CG frames and real down/up event locations must agree within one point in desktop and view-local coordinates. The adapter checks exact active-display inventory, current scale/rotation/pixel dimensions and unchanged topology. It moves only its owned window and never changes display settings.

Required refusals cover clipping, old geometry after an independently witnessed window shift, points outside all displays, actual interior gaps when present, and unproven window-local/image-pixel/Cocoa spaces. Gap-free configurations record the computed absence of a gap without claiming a live gap test. The public runtime still lacks trusted window/image transform provenance; these spaces remain unsupported. The offline image-map helper now rejects right/bottom crop boundaries and content rectangles extending beyond the image.

The evidence gate reconstructs all per-display/grid/space samples, checks ordered geometry epochs, requires balanced real hit/input evidence, rejects missing/duplicate/wrong-target/nonfinite/late hits, and binds each attempt to raw driver requests/receipts. See the [K08 geometry contract](k08-geometry-contract.md).

[Full current offline report](../../../evals/macos-driver/phase4/runs/2026-10-28-k08-geometry-offline/phase4-qualification.json): **351 Swift tests (one instrumented-only skip), 127 Python tests, zero failures, unchanged sources and complete cleanup**. Two new Swift tests cover crop/rotation boundaries and public-route unsupported-space/stale-generation refusal; nine Python tests cover coverage, gaps, topology, independent hits, epoch ordering, malformed evidence and receipt binding. The calibration fixture compiled but was never launched. No live desktop input or display probe was executed.

[Retained-fence verification](../../../evals/macos-driver/phase4/runs/2026-10-28-k08-geometry-offline/retained-fence-verification.json) confirms the existing clipboard report and unresolved canonical entry are unchanged. No disposition was executed.

**The geometry adapter is implemented; K08 as a whole remains incomplete.** Coverage is **30/36 adapters**, with six remaining. Live hardware calibration, permissions/session transitions, composition, measurement and the promised OS/device matrix remain unqualified. The gate retains **0/36 current live rows**, `expected_unknown_safety=qualified_offline`, and `phase4_complete=false`. Next work is implementing the reserved-case adapters without executing their live scenarios until separately authorized; replacement races are the next distinct workflow module.


## Real-app replacement-race implementation — 28 October 2026

Implemented `A01-REAL-replacement_races_real_apps` using an owned TextEdit process, with four required variants: same-label document window replacement, same-document AXIdentifier reuse, stale references after refresh, and successful fresh-reference press. Two same-basename scratch seeds have identical Unicode content so a changed-draft guard cannot substitute for stale-target handling. Driver actions open and close the documents; seed writes are setup only.

The independent TextEdit probe must show old-window absence, same-label replacement, unchanged clean contents after stale close/edit attempts, and disappearance after a fresh close-button press. Old/fresh authority must stay in the same producer/session/worker/process generation while receiving distinct window/control tokens. Every stale call must finish before the original reference expires and report `STALE_REFERENCE` with zero dispatch. The gate binds lifecycle stages, full driver Open recipes, raw requests/receipts, exact file identities/bytes and preservation of prior windows. Reuse refers to the actual `First Text View` AXIdentifier and display label, not forced OS pointer, window-number or PID reuse. See the [replacement contract](k08-replacement-contract.md).

[Current full offline report](../../../evals/macos-driver/phase4/runs/2026-10-28-k08-replacement-offline/phase4-qualification.json): **351 Swift tests (one instrumented-only skip), 134 Python tests, zero failures, unchanged sources and complete cleanup**. Seven new Python tests cover identity domains, independent lifecycle/content evidence, preserved windows, pre-expiry stale checks, raw-action binding and tampered/missing evidence. The initial focused test failure was a shared-object alias in its synthetic before/after manifests; the test fixture now creates independent copies, and the initial failure log is retained. Production runtime behavior was not changed by this adapter.

[Retained-fence verification](../../../evals/macos-driver/phase4/runs/2026-10-28-k08-replacement-offline/retained-fence-verification.json) confirms the original clipboard action report and unresolved index entry are unchanged. No live app/probe/input, process restart or disposition occurred.

**Implementation is complete; reserved live replacement qualification remains outstanding.** Adapter coverage is **31/36**, with five remaining: permission/session transitions, IME/layout/composition, Activity Monitor comparison, observer overhead/latency and OS/device coverage. The gate retains **0/36 current live rows**, `expected_unknown_safety=qualified_offline`, and `phase4_complete=false`. All reserved execution scopes and the offline-only instruction remain in effect.


## Permission/session-transition adapter — 29 October 2026

Implemented `A01-REAL-real_session_permissions_transitions` with five required variants: missing Accessibility permission, revoked permission, lock/unlock, sleep/wake and logout/login. The worker invalidates references and prepared input when sampled readiness changes or a lifecycle gap is recorded, and rechecks at native-call and input-unit boundaries. Unknown lock state refuses work; compatibility of the optional lock dictionary entry remains a live OS qualification requirement.

The [T07 contract](k08-session-contract.md) defines the private reserved-environment scope, durable non-replayable checkpoints, independent session watcher, raw request/receipt bindings, unchanged-target oracle, and confirmed cleanup. Operators perform transitions externally. The importer requires all five variants from the same sources, build and scope; it launches no app. Logout preserves the exited bundle, logs and oracle before relaunch. Terminal cancellation requires the existing bounded `CANCEL_NOT_APPLICABLE` response; held-input cleanup remains separately covered by the paired recovery contract.

[Final offline report](../../../evals/macos-driver/phase4/runs/2026-10-29-k08-session-offline-final/phase4-qualification.json): **356 Swift tests (one instrumented-only skip), 147 Python tests, zero failures, unchanged sources and complete cleanup**. Five new runtime tests cover readiness, transient gaps, reference invalidation and final dispatch/input boundaries; thirteen Python tests cover the synthetic campaign reducer, evidence rejection, reserved scope, checkpoint replay refusal, logout relaunch preservation and import-only routing. The package and independent probe build successfully. A focused routing test initially used the wrong argument order; it was corrected, and its failure log is retained alongside the final passing suite. No live probe, watcher, app or session transition ran.

[Read-only fence verification](../../../evals/macos-driver/phase4/runs/2026-10-29-k08-session-offline-final/retained-fence-verification.json) confirms that action `11e85d40-4cf6-42dc-93d2-62168dc9869a` and its unresolved index entry remain unchanged. No disposition was executed.

**Adapter coverage is 32/36; live permission/session qualification remains outstanding.** Four adapters remain: IME/layout/composition, Activity Monitor comparison, observer overhead/latency and OS/device coverage. The gate remains **0/36 current live rows**, `expected_unknown_safety=qualified_offline`, and `phase4_complete=false`. K08 as a whole is incomplete. The offline-only instruction and all reserved execution scopes remain in force.


## IME/layout/composition qualification adapter — 29 October 2026

Implemented `A01-DEFER-ime_layout_composition` with six reserved variants: IME commit, IME cancel, candidate revision/commit, dead-key commit, Unicode selection and selected-source change. **The qualified route is manual lifecycle evidence plus unsupported `unicode_text` refusal, not automatic composition.** The collector never changes input sources or synthesizes IME input. Actual automatic candidate navigation/commit/cancel and semantic writes into marked text remain unsupported/unqualified.

The [IME contract](k08-ime-contract.md) defines declared source IDs, exact expected text/UTF-16 selections, operator recipes and three exclusive checkpoints. The owned AppKit fixture records actual marked/insert/unmark/command callbacks and independently snapshots its selected source, text and ranges. Import requires all six variants, raw request/receipt and oracle binding, unchanged target state across the zero-dispatch refusal, current sources/build/host/scope, and confirmed cleanup. Inadequate dead-key or cancellation callbacks block rather than infer a pass. Interrupted checkpoints cannot silently replay.

Fixed selected-source detection to use `TISCopyCurrentKeyboardInputSource`: an active IME backed by US/ABC no longer qualifies as that underlying layout for paste. Existing fake-source tests cover refusal and per-unit source changes. SwiftUI fixture refreshes also preserve active marked text.

[Full offline report](../../../evals/macos-driver/phase4/runs/2026-10-29-k08-ime-offline/phase4-qualification.json): **357 Swift tests (one instrumented-only skip), 155 Python tests, zero failures, unchanged sources and complete cleanup**. Added one Swift regression covering zero semantic mutations for refused composition requests across Unicode ranges and eight Python tests for all six synthetic recipes, exact UTF-16 boundaries, event/evidence binding, wrong outcomes, missing callbacks, cleanup and import-only routing. The package and fixture build successfully; existing AppKit actor-isolation warnings remain. No live fixture, probe, composition or layout change ran.

[Read-only fence verification](../../../evals/macos-driver/phase4/runs/2026-10-29-k08-ime-offline/retained-fence-verification.json) confirms the retained receipt and unresolved recovery-index entry are unchanged. No disposition was executed.

**33/36 adapters are implemented, including the explicitly limited IME refusal-boundary adapter.** Three adapters remain: Activity Monitor comparison, observer overhead/latency, and OS/device coverage. The gate remains **0/36 current live rows**, `expected_unknown_safety=qualified_offline`, and `phase4_complete=false`. Live IME qualification is outstanding; offline synthetic evidence does not certify real input methods or automatic composition.


## Activity Monitor comparison adapter — 30 October 2026

Implemented `A01-DEFER-activity_monitor_comparison` with six required variants: idle, one CPU worker, two CPU workers, touched memory, wrong-generation refusal, and honest unavailable/different-metric semantics. The [T36 contract](k08-activity-contract.md) specifies a reserved same-UID disposable environment and a narrow English, one-second-refresh UI configuration. Operators prepare Activity Monitor; the collector performs no Activity Monitor action, settings change, Quit, Force Quit or process sampling.

A separate bounded AX probe captures actual selected view/filter/refresh, column order and unique PID/name row. The public native observation must also expose that PID row. Timed CLI counters are matched to the owned process's PID, kernel start time and generation, and the Activity Monitor generation remains stable. Independent fixture events bind all three sample windows to a completed 20-second workload (one/two CPU threads or 32 MiB touched memory). CPU retains core-percent semantics and predeclared plausibility tolerances. Displayed Memory and RSS remain distinct; unavailable I/O, energy, compressed memory and swap are reported with reasons rather than substituted or zeroed.

The three-stage pattern used by earlier adapters is expanded here into ordered `before`, `idle`, `cpu_one`, `cpu_two`, `memory`, `finished` checkpoints. Exclusive intent precedes scratch creation, raw evidence is retained, and incomplete cleanup or unsupported UI structure blocks qualification. Only completed, source/build/scope/host-bound campaigns can be imported. Live table/menu compatibility and metric agreement remain unqualified.

[Full offline report](../../../evals/macos-driver/phase4/runs/2026-10-30-k08-activity-offline/phase4-qualification.json): **357 Swift tests (one instrumented-only skip), 163 Python tests, zero failures, unchanged sources and complete cleanup**. Eight new Python tests cover a complete synthetic campaign, UI selection/filter/header/PID checks, core-percent semantics, distinct memory units, malformed/reset/wrong-generation counters, timing, raw evidence binding, cleanup and import-only blocking. The package, workload fixture and probe compile. The initial probe build exposed missing main-actor annotations; those were fixed and both the initial failure log and successful build log are retained. No live workload, Activity Monitor probe or UI operation ran.

[Read-only fence verification](../../../evals/macos-driver/phase4/runs/2026-10-30-k08-activity-offline/retained-fence-verification.json) confirms unchanged original action receipt and unresolved recovery-index entry. No disposition was executed.

**34/36 adapters are implemented.** Remaining implementation work is observer overhead/latency measurement and OS/device coverage. The gate remains **0/36 current live rows**, `expected_unknown_safety=qualified_offline`, and `phase4_complete=false`. K08 and live Activity Monitor qualification are not complete.


## Observer overhead / latency adapter — 30 October 2026

Implemented `A01-DEFER-observer_overhead_latency` for the explicitly named **CLI AX polling + scoped recording route**. Three to five counterbalanced repetitions across idle/active workloads and off/AX/capture/combined modes produce 24–40 mandatory trials. The [O03 contract](k08-overhead-contract.md) requires predeclared release limits, repeated matched baselines, pretrial and whole-window host CPU controls, stable hardware/build/source/scope, nominal sampled thermal/power state and complete independent workload evidence.

The reducer reports target CPU/RSS, AX-command cost, recording-command cost, sampler/wrapper and collector CPU, encoded output bytes, signed paired deltas and latency distributions. Recording receipts now expose readiness and actual finalization boundaries; finalization is not guessed from total duration minus requested capture time. Baseline evidence requires confirmed setup-observer service closure. Each resource window is followed by exactly one native press with a matching independent Apply event; action timing is explicitly post-window.

**Attribution limits remain explicit:** persistent native notification-worker resource cost and native action latency during capture are not measured by this route. OS/hardware encoder services remain unattributed. Command RSS is a per-command high-water mark, target RSS is bracket-sampled, and retained MP4 size is not physical disk I/O. These further benchmark scopes remain future work rather than inferred passes.

[Final full offline report](../../../evals/macos-driver/phase4/runs/2026-10-30-k08-overhead-offline-final/phase4-qualification.json): **359 Swift tests (one instrumented-only skip), 173 Python tests, zero failures, unchanged sources and complete cleanup**. Two new Swift tests cover optional lifecycle-timing serialization and omission of unavailable values. Ten Python tests cover the full synthetic 24-trial campaign, raw bindings, ordering, counters, noise, limits, missed windows, capture finalization, cleanup and no-campaign blocking. Build passes. A focused test had a missing parenthesis, and the first full run caught a scope recheck accidentally inserted into the reducer; both were corrected, with failed evidence retained. No live benchmark, capture or workload was executed.

[Read-only fence verification](../../../evals/macos-driver/phase4/runs/2026-10-30-k08-overhead-offline-final/retained-fence-verification.json) confirms unchanged original action receipt and unresolved recovery-index entry. No disposition was executed.

**35/36 frozen-row adapters are implemented within their documented scopes.** OS/device coverage remains without an adapter. The gate still reports **0/36 current live rows**, `expected_unknown_safety=qualified_offline`, and `phase4_complete=false`. Live performance thresholds and the additional native performance scopes above remain unqualified; K08 is not complete.


## 30 October 2026 — OS/device coverage implementation

Implemented the final frozen-row adapter, `A01-DEFER-os_device_matrix`, with an explicit release configuration plan, before/after runner identity checks and portable binary retention. The offline packager and gate reducer require every underlying case and offline expected-unknown safety proof on each declared configuration, revalidate independent oracles and hashes, and reject missing, excluded, failed, duplicate or stale evidence. Cross-host evidence stays inside the aggregate; the existing top-level gate's host consistency requirement is preserved.

Validation: [final offline report](../../../evals/macos-driver/phase4/runs/2026-10-30-k08-device-offline-final/phase4-qualification.json) passes **359 Swift tests (one instrumented-only skip) and 187 Python tests**, including 14 new synthetic aggregation checks. Source inventories match before/after/current. The retained action receipt and recovery-index entry are unchanged; see its adjacent `retained-fence-verification.json`. No live fixture, capture, workload, OS/device campaign or session transition ran.

**36/36 frozen rows now have adapters within documented scopes. K is not complete.** The gate still has **0/36 current live rows**, `expected_unknown_safety=qualified_offline`, and `phase4_complete=false`. Next work is the additional native-observer resource and under-capture action latency routes, followed by explicitly authorized live qualification across the release-promised configurations. The IME, hardware and benchmark scope limitations remain explicit in their contracts. The offline-only instruction and recovery fence remain in force.

## 31 October 2026 — live qualification resumed

The user reopened K live qualification. A narrowly selected owned-fixture observation was attempted under a private semantic scope. The [report](../../../evals/macos-driver/phase4/runs/2026-10-31-k-live-observe/phase4-qualification.json) records `A01-OP-observe_resolve` as blocked: `native.observe` returned `SESSION_NOT_READY`; the fixture and native service were cleaned up. The separately retained read-only `session-probe.jsonl` shows Accessibility trusted, on-console and login complete, with `locked: null`. The current guard requires an explicit `locked == false`, so this host cannot establish readiness using its present lock signal. Treating a missing value as unlocked is not supported by this observation.

The canonical recovery index still contains the previously retained unresolved action `11e85d40-4cf6-42dc-93d2-62168dc9869a`; its original journal receipt and index entry match the retained baseline. The user's previous instruction to keep that fence remains in effect. This cross-journal fence prevents the mutation cases; the separate closed-target unknown-outcome disposition requires explicit acknowledgement for that named action. A live pass cannot be inferred from that administrative disposition. The release OS/device matrix, benchmark limits and reserved transition/IME environment still need concrete inputs. K remains incomplete, with 0/36 current live rows.

## 31 October 2026 — remediation plan and Terra medium verification

The [detailed remediation plan](k-live-blocker-remediation-plan.md) specifies dependencies, files, checks, recovery conditions, proposed benchmark budgets, delegated test scope and final acceptance. The user approved abandonment of action `11e85d40-4cf6-42dc-93d2-62168dc9869a` and authorized non-disruptive testing on the current machine; reserved session/IME tests remain pending. This approval supersedes the earlier instruction to keep this named fence. Do not ask again for the same disposition.

Recovery inspection was attempted but failed `JOURNAL_INCOMPLETE`: the original database and WAL remain, while `store.marker` and `fingerprint.key` are missing. The original report and index entry still match the baseline; no disposition occurred. The obstacle is now technical, not lack of approval. Evidence: [recovery blocker](../../../evals/macos-driver/phase4/runs/2026-10-31-k-blocker-remediation/recovery-blocker.json). A safe restricted recovery path or authenticated restoration of the original metadata is still required.

Implemented actionable session diagnostics in doctor and worker errors, canonical mutation-admission diagnostics, preflight refusal before launching fixtures, and exact observation error preservation. Malformed doctor/readiness data now produces a blocked diagnostic instead of an unhandled exception. These changes do not coerce unknown lock state to unlocked.

GPT-6.1 Terra at medium effort independently ran the [final offline suite](../../../evals/macos-driver/phase4/runs/2026-10-31-k-terra-offline-final/phase4-qualification.json): **360 Swift tests (one skip), 190 Python tests, no failures**. Build passed. Its [final live semantic preflight](../../../evals/macos-driver/phase4/runs/2026-10-31-k-terra-semantic-final/phase4-qualification.json) selected only observation and blocked on `lock_state_unavailable` before fixture launch, with complete empty cleanup. Before/after inventories match current sources. Terra's malformed-evidence finding was fixed and retested. Root independently checked final reports/inventory and regenerated the closed gate. K remains incomplete; no live row was promoted.

## 24 December 2026 — lost-journal recovery route

The retained journal for action `11e85d40-4cf6-42dc-93d2-62168dc9869a` is gone: its directory `p4-lcswwq20` no longer exists, though its parent temporary folder does. The likely cause is macOS temporary-file cleanup, which is not proven. The recovery-only database opener planned on 31 October is therefore impossible.

Implemented `recovery-inspect-lost` and `recovery-abandon-lost` under the [lost-journal contract](../../../skills/macos-driver/references/runtime-status.md#lost-journal-operator-recovery). They need an inspection saved before the loss, affirmative journal absence, target exit, the canonical lease, and acknowledgement of both the unknown outcome and the lost journal. The disposition is durable before the one index entry is released.

[Offline report](../../../evals/macos-driver/phase4/runs/2026-12-24-k-lost-journal-offline/phase4-qualification.json): **371 Swift tests (one skip) and 190 Python tests, no failures**. The 11 new Swift tests cover interruption on both sides of the record commit, exact retry, changed or unsafe evidence, ineligible outcomes, a journal that still exists or reappears, unprovable absence, a tampered record and other outstanding entries.

The [read-only inspection of the real action](../../../evals/macos-driver/phase4/runs/2026-12-24-k-lost-journal-inspection/inspection.json) is eligible. The index and lease files were byte-identical afterwards. After reviewing the unverifiable facts, the user explicitly approved abandonment, and the [proposed command](../../../evals/macos-driver/phase4/runs/2026-12-24-k-lost-journal-inspection/proposed-disposition.json) was executed once. The [disposition](../../../evals/macos-driver/phase4/runs/2026-12-24-k-lost-journal-inspection/disposition.json) records `operator_abandoned_unknown_journal_lost` with acceptance `unknown`. [Verification](../../../evals/macos-driver/phase4/runs/2026-12-24-k-lost-journal-inspection/disposition-verification.json) shows that only this entry changed, no unresolved entries remain, the journal was not recreated, and `mutation_admission` is `clear`. The failed clipboard case is not reclassified. Live tests are still blocked: doctor reports `lock_state_unavailable`, and `accessibility_not_trusted` for this build and launch context. The gate remains 0/36 and K remains incomplete.

The harness created journals under the system temporary directory, so another unresolved journal could have been lost the same way. The next entry fixes this.

## 24 December 2026 — durable journals for live runs

`FixtureSession` now allocates each journal in `~/Library/Application Support/PuppetMaster/p4-journals/<id>`. Fixture apps, oracles, command files and fault barriers stay in temporary scratch, because they are disposable and the fault hooks accept barriers only there. Confirmed cleanup removes both folders. Unresolved cleanup keeps both, and `owned-resources.json` and `cleanup.json` name the journal. Lab checkpoints now record the journal and refuse any other one on resume.

Cleanup and the shared `journal_clear` check previously treated a missing journal as having nothing unresolved. A missing journal directory now fails cleanup and stops further actions. An unsafe root, or one too long for the driver's local sockets, blocks the case before launch.

[Offline report](../../../evals/macos-driver/phase4/runs/2026-12-24-k-durable-journal-offline/phase4-qualification.json): **371 Swift tests (one skip) and 197 Python tests, no failures**, including seven new placement tests. A separate smoke check started the real service from the new location using a nonexistent bundle ID. Both sockets opened, observation refused with `SESSION_NOT_READY`, and cleanup removed the journal. The recovery index was unchanged. This is not live qualification; the gate remains 0/36.
