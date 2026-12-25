# K live qualification remediation — 31 October 2026

## Objective and authorization

Finish K using actual independent live evidence. The user authorized non-disruptive tests on the current machine and explicitly approved operator abandonment of action `11e85d40-4cf6-42dc-93d2-62168dc9869a`. Permission resets, lock/logout and IME/source changes remain pending a disposable account/VM. Do not infer permission to disrupt the daily session. Terra at medium effort owns the independent test pass after implementation. All reports must retain failures; no acceptance thresholds may be relaxed after seeing results.

## Phase A — expose precise blockers before any fixture launches

Files: `NativeDesktopSessionGuard.swift`, `NativeAXReadOnlyService.swift`, `Models.swift`, `main.swift`, public v1 schema, `qualify_macos_phase4.py`, `macos_phase4_live.py`.

1. Publish `native_session.ready` and explicit blockers in doctor. Missing lock state must remain `lock_state_unavailable`; do not coerce it to false.
2. Publish mutation admission as `clear` or the precise recovery error. Inspect the canonical cross-journal index; never change index entries in doctor.
3. Preflight live fixture runs with these fields. Observation-only work can proceed under a mutation fence only when session readiness is established. Campaign import remains evidence validation rather than fixture execution.
4. Retain actual native observation errors instead of misreporting an error envelope as incomplete tree coverage.
5. Test missing evidence, lock/permission failures, observation-only behavior under a fence, malformed/missing doctor fields and no native invocation following refusal.

Implemented in this continuation. This removes misleading diagnostics and futile launches; it does not establish missing session authority.

## Phase B — restore the approved recovery path

**Superseded 24 December 2026.** The whole input journal directory below no longer exists, including the database and WAL that remained on 31 October, so steps 2–6 cannot run. The replacement is the [lost-journal recovery route](../../../skills/macos-driver/references/runtime-status.md#lost-journal-operator-recovery). It uses the retained [19 October inspection](../../../evals/macos-driver/phase4/runs/2026-10-19-k-clipboard-recovery-inspection/inspection.json) as unauthenticated evidence. The earlier approval predated the loss, so the user gave a fresh acknowledgement of the [lost-journal inspection](../../../evals/macos-driver/phase4/runs/2026-12-24-k-lost-journal-inspection/inspection.json), and the [disposition](../../../evals/macos-driver/phase4/runs/2026-12-24-k-lost-journal-inspection/disposition.json) was executed on 24 December 2026. Phase B is complete; mutation admission is clear. The original steps are kept as history.

Input journal: `/var/folders/_y/4j0prlr92lv9hf9jyw3gdj8r0000gn/T/p4-lcswwq20/journal`.

Expected SHA-256 of the historical `report_json` bytes: `cc7697a20e61162e2c83ce879d9abbcb14529ad1041c451a837f245c022ade04`.

1. Save canonical recovery-index entry and original SQLite receipt using read-only access; compare against the retained baseline. The CLI receipt digest is a separate digest binding action, request fingerprint, target, process and report; use the value returned by validated recovery inspection for `--receipt-sha256`, never the raw report hash above.
2. Run `recovery-inspect` against this exact journal. **Attempted: returns JOURNAL_INCOMPLETE.** The database/WAL remain, but `store.marker` and `fingerprint.key` are absent. No disposition has executed.
3. Prefer restoring the exact original marker/key from an authenticated backup. Search only known owned evidence/backups; never invent a new key, reinitialize the database or drop its WAL. No original backup was found in the repository evidence inventory during this pass.
4. If no backup exists, implement a separate recovery-only journal opener, not a relaxation of normal Journal initialization. It must open the existing private regular SQLite database without CREATE or schema migrations, validate schema and integrity, confirm exact action/index/journal binding and receipt digest, verify exited process generation and completed clipboard/held-input cleanup, and disable fingerprint generation, dispatch and replay.
5. Add tests for missing/corrupt databases, WAL-backed receipts, wrong hashes, symlinks, changed process identity, incomplete input/clipboard cleanup, transaction interruption and repeated disposition. Only this narrowly restricted path may support marker/key-loss recovery; security review and full offline proof precede use.
6. Execute the already-approved disposition only after the path passes. Verify original report bytes unchanged, one durable disposition, replay forbidden and only the named fence released. Preserve the historical failed case.

Exit: canonical admission is clear and historical receipt is intact. User approval is already supplied; do not ask again for this action. The incomplete-store restriction is a technical blocker, not a missing approval.

## Phase C — establish reliable session authority on the supported OS

Observed host: console active, login complete, AX trusted, raw lock field absent. Production currently requires explicit unlocked evidence. The independent probe agrees with the missing field.

1. Document available public signals and their guarantees. `CGSessionCopyCurrentDictionary` describes the window-server session; its documented interface does not establish that an absent private lock field means unlocked.
2. Evaluate AppKit protected-data availability and its notifications as separate signals. Do not equate keybag availability with graphical unlock without an explicit platform guarantee and validation across the promised session modes.
3. Build an independent passive diagnostic in a reserved account if an alternative source is selected. Record source identity, OS/build, console/login identity, raw state and monotonic event order. Do not feed fixture/private oracle state into runtime authority.
4. In that reserved environment, test startup unlocked, startup locked, lock/unlock, short transition between reads, sleep/wake, fast-user switching and logout/login; include remote sessions only if promised. Every loss invalidates references and prepared input. Restoration requires a new observation. A missed/unavailable signal must refuse.
5. Implement a source abstraction only after the source semantics are established. Keep per-action and per-input-unit checks and revision invalidation. Offline tests cover unknown/conflicting samples and transitions; real OS transitions must supply independent evidence.
6. If no sufficient source exists, keep this environment unsupported for mutation under the current contract and report the limitation. A bypass environment variable, operator assertion, omitted-key default or legacy action route does not close this blocker.

Exit: current worker reports readiness using validated authority and T07 passes its actual transition contract. This remains unresolved; no safe replacement signal has been established.

References: https://developer.apple.com/documentation/coregraphics/cgsessioncopycurrentdictionary()
https://developer.apple.com/documentation/appkit/nsapplication/isprotecteddataavailable
https://developer.apple.com/documentation/appkit/nsapplicationprotecteddatadidbecomeavailablenotification

## Phase D — freeze coverage and benchmark inputs before collection

1. Use the current host as the first development qualification candidate. Generate exact platform, architecture, OS build and device model through the existing device-plan helper. Mark this as a candidate; do not assert the proposed macOS 15+ development baseline is qualified.
2. Release owner confirms whether the promise is this exact configuration or supplies additional required builds/devices. Add those entries before collecting device-bound reports; changing plan bytes invalidates prior bindings.
3. Prepare the observer benchmark configuration with the exact limit keys/units in `k08-overhead-contract.md`. Proposed initial budgets for review: 20% quiet host CPU, 90% whole-window busy CPU, 10 percentage-point noise drift, 10 target CPU points, 64 MiB target RSS increase, 5 s observer CPU, 10 s capture CPU, 5 s sampler CPU, 2 s collector CPU, 512 MiB command RSS, 64 MiB recording, 1000 ms observation p95, 1000 ms action p95, 2000 ms finalization p95; three repetitions. These are proposed engineering budgets, not accepted release criteria or measured results.
4. Confirm budgets before running; retain thermal/power/noise exclusions as failed or blocked trials, not silently dropped samples. Match the current CLI polling/capture route only.
5. Persistent native-worker cost and action latency during capture require separate instrumentation: pin worker generation, bracket worker counters over matched off/on windows, measure actual native action interval inside capture-ready/finalization bounds, and use independent effect timestamps. Define limits and raw artifacts before implementation/collection. Existing post-window results cannot substitute.

Exit: reviewed plan and benchmark configuration, immutable for the selected campaign. Reserved benchmark environment is still pending.

## Current implementation boundary

Phase A is implemented. B was completed through the lost-journal route on 24 December 2026. C needs a validated authority source and reserved live evidence. D has proposed budgets, not approved release criteria. The current machine is authorized only for non-disruptive tests. Terra medium is verifying A and the authorized live preflight; this delegation is underway, not just a suggested future assignment.

## Phase E — Terra medium verification and live sequence

Give GPT-6.1 Terra medium one bounded verification assignment: inspect the remediation diff, run full offline qualification, build, retain doctor/probe evidence, and attempt only an observation-only live case if readiness permits. No source edits, nested delegation, permission changes, recovery dispositions, clipboard changes or session transitions. Report exact paths, commands, counts, source stability and cleanup. A blocked preflight is a valid diagnostic outcome, never a passing K row.

After phases B/C pass, extend the delegated scope explicitly in this order:

1. K02: semantic, input, text and composite owned fixtures, one case before widening each suite.
2. K03: instrumented faults with separate pinned binaries; stop immediately on unknown unreconciled state or incomplete cleanup. Use the paired offline/live unknown-outcome contract.
3. K04–K06: owned TextEdit, Finder and Calculator cases, preserving preexisting windows/documents/state.
4. K07: owned profile/browser handoff and evidence replay. No inherited Phase 9 model pass for changed contracts.
5. K08 non-disruptive geometry/replacement on available hardware. Record absent hardware rather than assuming it.
6. Reserved account: session transitions, operator-driven IME recipes, Activity Monitor comparison and accepted benchmark campaign.
7. Repeat on each declared configuration. Package all 35 underlying rows plus offline proof per configuration into the OS/device aggregate.

## Phase F — final gate and completion record

Run the offline suite after the last source change; retain exact source/build hashes for every live report. Validate all artifacts and independent oracle variants, complete cleanup and absence of unresolved input/action fences. Build a fresh candidate cohort while retaining historical failures separately. Mark individual K modules complete only with their required evidence, then regenerate the gate. L01/L02 are separate completion-plan tasks; do not mark them complete merely because K tests pass. Any unavailable required environment remains an explicit blocker. Current K remains incomplete.
