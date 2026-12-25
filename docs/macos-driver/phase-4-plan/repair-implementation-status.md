# Phase 4 repair implementation status

Date: 16 October 2026. These changes repair the seven gaps identified in the implementation review. Phase 4 remains open until the frozen matrix has independent live evidence.

## Runtime repairs

1. **Independent cancellation.** Watchdog cancellation uses a separate lock and control stream, bound to instance, action and monotonic request generation. It can overtake a blocked work exchange, remembers cancellation that arrives before work, and ignores completed generations. AX-worker cancellation has its own bounded admission capacity. Parent-channel loss interrupts idle and active guard waits. Frame deadlines include both header and body.
2. **Validated IPC.** Event-sequence decoding calls the validating initializer. The watchdog validates again before consuming a one-use permit. Units reject mixed fields, invalid coordinates, unknown flags, wrong IDs/ordinals, unbalanced owned input, excessive size and delays. Physical key code zero is valid.
3. **Guarded input integration.** The coordinator now connects worker preparation to the watchdog and the durable report/receipt path. The worker retains a private validation token and checks exact process/window/focus identity and unchanged geometry before each unit. The watchdog requires that authorization before posting; guard loss stops the suffix and attempts owned releases. Preparation is read-only and occurs under the supervisor-held canonical lease. Supported routes are foreground move/click, physical keys/hotkeys, pixel scrolling and same-window standard drag. Image/window-local mappings and other unsupported variants refuse.
4. **Correct event construction.** Drag movement creates dragged events, double-click events carry click-state metadata, and horizontal wheel construction declares two axes. Event creation is testable without posting. Successful posting remains emission evidence; application acceptance requires a separate oracle.
5. **Canonical ownership and recovery.** Watchdog locks, durable PID/start identity and held-input state live beneath the canonical desktop session, independently of journal-root overrides. Startup checks legacy unresolved ledgers and recovers canonical ownership before accepting new mutations. New watchdogs require the exclusive process lock. Downs are preceded by an fsynced temporary ledger file, atomic rename and directory fsync. Cleanup attempts every known owned up even if a release persistence step fails; unresolved persistence retains the fence. New mutations refuse unresolved canonical held state. The service launches in a separate process group with private standard-I/O logging, and watchdog startup closes unrelated inherited descriptors.
6. **Executable qualification runner.** Live execution now has owned-fixture adapters for observation/resolve, press, boolean ensure, numeric value, replacement, and foreground move/click. Each case gets a unique bundle, journal and independent oracle; the driver never receives the oracle path. The runner retains request/response/build/oracle artifacts, checks exact model effects and duplicate/wrong-target effects, confirms owned cleanup, and preserves scratch state when recovery is unresolved. Remaining frozen cases report blocked/deferred. Offline discovery refuses zero tests. Runner and gate use the same complete source inventory, including tests, and reject source subsets or changed build inputs.
7. **Trusted reconciliation provider.** Native actions persist target/process binding and internal evidence separately from historical dispatch reports. Public requests select evidence IDs only. Authenticated no-dispatch reports can create emitter evidence; native-form reconciliation can create verifier evidence after matching the original public window instance, process generation, draft/destination digest and exactly one new public receipt relative to baseline. The public reconciliation route loads this evidence, appends a decision, and resolves admission only when the causal and cleanup requirements hold. Existing historical unknown receipts stay immutable. Generic value equality cannot create acceptance evidence.

## Additional integration defects fixed during the repair

- The persistent service journal now has a canonical recovery index; native admission binds each current lease epoch rather than requiring an epoch frozen at service initialization.
- Native-form submission excludes its own durable profile fence through an internal coordinator context, records the action ID before dispatch, and reconciles against native-v2 action storage.
- Profile observation decodes the worker's actual observation payload. Profile work runs off the control lane; prepared leases expire by monotonic time and are reaped during the service loop.
- Known unsupported optional AX attributes remain explicitly unsupported without falsely making a completely traversed tree incomplete. Numeric controls without text subroles can expose typed values; checkbox/radio CFNumber states are interpreted only after confirming their role. Numeric mutation requires an authoritative finite range and writable, enabled supported control.
- Journal access is serialized per connection so profile work, control queries and action callbacks cannot interleave transactions.

## Verification and practical limits

The retained offline report is generated by:

```sh
python3 tools/qualify_macos_phase4.py --suite offline \
  --run-dir evals/macos-driver/phase4/runs/2026-10-16-repair-regressions-final-2
```

The offline suite currently contains **152 Swift tests** and **9 Python tests**. The retained [offline report](../../../evals/macos-driver/phase4/runs/2026-10-16-repair-regressions-final-2/phase4-qualification.json) binds their output logs and complete source inventory.

Focused regression coverage includes cancellation during blocked IPC, late/wrong-generation cancellation, malformed decoded event plans, CoreGraphics event fields without posting, one-use permits, failed per-unit guards, owned release after partial input, release persistence failure, lost input IPC, queued cancellation before dispatch, process-group/stdio isolation, numeric range/type safety, unchanged causal counters, wrong-process/forged evidence, receipt immutability, empty discovery, malformed/truncated oracles and cleanup failure.

No live fixture actions, physical input, third-party app workflows, permission changes or deferred lab cases were executed for this repair. Real OS input consumption, crash cuts, watchdog death, physical human interference, session transitions and display calibration remain unqualified. Public causal acceptance currently has a concrete adapter for the native-form public receipt protocol; arbitrary application actions without suitable public evidence remain pending or unavailable. The runner has six positive case adapters; the rest of the matrix still needs its dedicated adapters and authorized live runs. This document does not close any module checkbox or release gate.
