# K offline interruption repairs — 21 October 2026

The user selected **keep the recovery fence; continue offline work**. No live action, abandonment, replay or fence release was performed. The retained clipboard action remains unknown and unresolved. The full frozen 36-row matrix is unchanged.

## Implemented repairs

1. **Preserve confirmed emission facts after shutdown failure.** `NativeInputDispatcher` saves a validated execute result before requesting watchdog shutdown. Missing or malformed shutdown acknowledgement now preserves known dispatch and emitted-prefix count while recording unknown outcome and cleanup. Before-execute cancellation still proves zero submission; malformed shutdown cannot claim complete cleanup.
2. **Distinguish possible emission from zero dispatch.** `NativeInputWatchdog` tracks whether it entered an emitter call without receiving a valid receipt. An exception or malformed receipt at that boundary produces `emission_acknowledgement_lost` and attempts owned releases. The dispatcher reports unknown dispatch when no prefix was confirmed; confirmed earlier events stay dispatched. `emitted_units` counts confirmed events only. The next unit may also have posted. Cleanup success does not establish application acceptance or permit replay.
3. **Validate execution and shutdown replies.** Replies bind action identity and ordered units; require affirmative emission receipts with nonzero timestamps and unknown application effect; bound cleanup counts; reject impossible complete/remaining-ownership combinations; and require the recovery identity, empty execution prefix and consistent stopped/cleanup state on shutdown. The production shutdown path and startup recovery path use the same validator.
4. **Check durable recovery behavior offline.** New tests simulate every prefix of the prepared four-modifier hotkey, double-click and drag plans. They check cancellation, deadline, failed guards, lost control, emitter exceptions, malformed acknowledgements, reverse owned releases, absence of suffix/replay, and restart from a private durable ledger. Journal tests retain unknown facts and admission fences across restart and conflicting reports.

## Evidence

[Full offline report](../../../evals/macos-driver/phase4/runs/2026-10-21-k-offline-interruption/phase4-qualification.json): **321 Swift tests and 58 Python tests passed**, with unchanged sources and complete cleanup. The initial focused run passed 17 tests before the additional journal restart test and final full run.

[Retained fence verification](../../../evals/macos-driver/phase4/runs/2026-10-21-k-offline-continuation/retained-fence-verification.json): action `11e85d40-4cf6-42dc-93d2-62168dc9869a` remains unresolved, with zero operator dispositions. Its original action/event/receipt history and index entry match the retained pre-disposition snapshot. [Operator decision](../../../evals/macos-driver/phase4/runs/2026-10-21-k-offline-continuation/operator-decision.json): abandonment is not authorized and live mutation work stays deferred.

## Qualification boundary and next work

All event emitters and physical-state providers in the new tests are fake; AX preparation uses the existing fake backend. Private ledgers exercise real persistence without using the canonical desktop ledger. These tests establish offline state handling, not the live 250 ms bound, application acceptance, process EOF behavior, real clipboard restoration or target routing.

K02–K08 and L remain unchecked. No additional frozen row adapter is declared complete. Offline implementation can continue with genuinely nested/virtualized scroll, menu/modal and drag fixtures/adapters, complete journal/control-loss cut coverage, and owned real-app/display adapters. Live evidence requires later resumption by the user, supported recovery of the retained action, a fresh scope and unchanged sources/builds. The six excluded reserved/environment rows remain deferred. See [remaining work](k-remaining-work-2026-10-18.md) and [current status](k-continuation-status.md).
