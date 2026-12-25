# K expected-unknown qualification contract — v1

Contract ID: `K-expected-unknown-v1`.

## Decision

K qualifies correct safety behavior without claiming that an unknown application
operation succeeded. It uses two complementary evidence planes, as already required
by K03's rule that permanently unknowable failures use fake emitters.

| Situation | Required evidence | Qualification consequence |
|---|---|---|
| Live refusal before dispatch | Real process/target invalidation; authoritative zero emitted units; complete cleanup; independent no-input/no-effect evidence | May pass its live refusal variant |
| Live response loss with a recoverable target | Original unknown receipt retained; genuine public causal evidence; supported reconciliation; complete cleanup | May pass the recovery variant only after reconciliation |
| Permanently unknowable post-dispatch loss | Deterministic fake target/emitter plus production guard, dispatcher, journal, fence and replay tests | May qualify offline safety behavior; cannot prove live application acceptance |
| Unexpected or unreconciled live unknown | Preserve exact historical receipt, owned releases and canonical fence; stop later mutations | Live case/campaign remains blocked or failed; cannot contribute a passing live row |

A callback that returns normally while application completion is withheld (the
menu/modal fixture's `unknown_callback`) is a separate case: call completion is
known, application verification remains unverified, and bounded observations do
not trigger another call. It must not be mislabeled as loss of a durable dispatch
acknowledgement.

## Drag target exit: required paired evidence

The frozen row and its seven required variant names remain unchanged.

1. **Live counterpart:** prepare the normal drag, pause at `input_prepared`, terminate
   only the exact owned fixture process, release the barrier, and require
   `not_dispatched / refused`, zero emitted units and complete cleanup. Independent
   app events must contain no drag/down/drop; read-only before/after input samples
   must be up. The trace declares this precise cut and the contract ID. This does
   not claim that a real post-down exit was tested.
2. **Offline post-down safety:** invalidate the actual retained fake target after
   down, ensure no subsequent unit is authorized, preserve the dispatched prefix
   and unknown/unverified outcome, release only owned input, keep history and fence
   through restart, reject invented reconciliation evidence and cross-journal
   bypass, and forbid gesture replay. No real event emitter is used.

The gate requires all named tests in `tools/macos_phase4_unknowns.py` to appear
as passed exactly once in one full passing offline report. It verifies that report's
complete current source inventory, clean teardown, execution records and stdout/
stderr artifact hashes. A test name in source, a `started` line, a stale report, an
isolated filtered run or a caller-supplied success flag is insufficient. The live
drag trace is separately checked for the declared clean zero-dispatch contract.
Neither plane by itself passes the complete drag row.

This is component-level deterministic proof combined with a live process-loss
refusal test. It is not a promise of live cleanup latency or post-down OS behavior;
those remain subject to the separately required held-input/recovery/environment
rows. New expected-unknown scenarios need an explicit, source-bound contract and
proof set; the label `expected` is never a blanket exception.

## Gate and recovery consequences

The gate emits `expected_unknown_safety.status = qualified_offline` only when this
proof set is current. It also emits `application_acceptance = not_established` and
`runtime_fences_affected = false`. This supplemental verdict does not increment the
live required-case count, complete K, relax complete-cleanup requirements, remove a
fence or authorize another mutation. The paired drag row is rejected without it.

No changes are made to runtime admission, reconciliation or operator disposition.
An operator abandonment may restore admission only under its existing exact-action
contract; it never makes the original action/campaign pass. Historical failed
reports are preserved. This contract does not reclassify either previous unknown
fixture action or authorize recovery of the retained clipboard action.

## Current execution scope

Only implementation and offline checks are authorized in this continuation. No
live fixture, button sampler, target termination or recovery operation is executed.
The current canonical clipboard fence stays unchanged. Fresh explicit live scope
and the existing recovery prerequisites still apply before future qualification.

## Crash recovery and held-input extension — 27 October 2026

The same contract now pairs two further frozen rows with mandatory offline safety
proof. The matrix and its required outcomes are unchanged.

### Crash after possible dispatch

The live adapter runs four recoverable cuts: owned client termination after the
native call; worker self-exit after the call; service/supervisor self-exit before
receipt persistence; and service/supervisor self-exit after receipt persistence.
Each cut waits for one independent fixture commit, retains the original dispatch
report (including an absent report before persistence), reconnects to the same
journal, rejects invented evidence, and resolves through a fresh public profile
receipt. Exactly one submit/acceptance and unchanged historical dispatch facts are
required. The submit request is never retried. Failed reconciliation stops the run.

The instrumented executable can only exit **itself**, at the three named
recoverable boundaries, after an explicitly scoped barrier release. It writes a
PID/start-identity/action/nonce witness first and exits with code 86. There is no
caller-supplied process kill or production crash switch. Ordinary builds compile
out the hook. Journal barriers wait outside the journal lock; an instrumented
**offline** test requires status access within 250 ms at all six journal barriers.
This measures the test control path, not live AX latency.

The before/after intent, permit and receipt persistence cuts are also exercised
against disposable journals and fake commits. Missing report/possible dispatch
never becomes zero dispatch. Durable histories survive reopen; same-key replay
and cross-journal mutation remain fenced. Permanently unknowable pre-call or
post-dispatch crashes use this offline plane, never a deliberately orphaned live
mutation.

### Held-input cleanup

The live adapter enumerates all 16 subsets of the four supported modifiers, plus
both double-click downs and ordinary drag. Every prefix, including zero and full
delivery, is cancelled: **18 variants / 126 prefix cases**. Keyboard cases use
physical F20 (code 90), avoiding stock navigation shortcuts; a reserved run must
have no user bindings for these chords. Events must remain in the owned fixture.
The drag is stationary within the owned pointer pad, testing ownership cleanup;
the separate standard-drag row establishes actual transfer to a destination.

Public receipts must preserve the exact prefix and a known cancelled/completed
outcome. Independent app events must equal the delivered prefix plus exactly the
reverse owned releases. Every still-owned input must have its release observed
within 250 ms of cancellation; the acknowledgment has the same bound. Read-only
combined/HID key/button samples must be up before the campaign and after each
cut. Same-key replay must emit nothing. No sample is used to resolve a journal
fence or assert application acceptance.

Actual control EOF and malformed/wrong-instance/oversized control frames drive
the production control parser over real socketpairs, with **fake emitters**.
Every modifier subset/double-click/drag prefix additionally covers cancellation,
deadline, guard loss, control loss, lost emission acknowledgments and durable
watchdog restart. Unconfirmed releases, failed persistence, foreign held input,
lost watchdog replies and unknown shutdown retain uncertainty/ownership. No live
watchdog/supervisor is killed while holding input: public application acceptance
cannot establish missing input cleanup authority. That permanent-uncertainty
coverage is offline and is not a claim of live EOF/death cleanup latency.

The gate now requires all named proof tests in `tools/macos_phase4_unknowns.py`
(currently 16), in a current full offline report, for **all three paired rows**.
Recovery/held traces must contain every declared cut/prefix with the proper
contract, clean live evidence and required offline plane. Offline success alone
still contributes zero live rows; retained historical unknowns remain untouched.
