# Phase 10 deferred test backlog

**Status:** deferred by the user on 15 October 2026. These cases have not passed. Deferral records scheduling scope only; it does not qualify the affected operations or open the release gate.

The fresh owned Phase 10 run at [phase10-ab71fecaff4446218ae1547fde1d7fb1](../../evals/macos-driver/results/phase10-ab71fecaff4446218ae1547fde1d7fb1/report.json) passed all six selected suites. The following tests are intentionally left for a future reserved lab session.

## Future tests

- [ ] **T07 — Real session and permission transitions.** On a disposable test account/VM, exercise missing and revoked Accessibility/capture permission, lock, logout/login and sleep/wake. Verify explicit readiness/denial states, invalidated references and recorded gaps. Do not reset the daily user's TCC database or grant broader permissions.
- [ ] **T09 — Display and input configurations.** On designated hardware, use a calibration grid across Retina/external displays, scaling, negative origins, movement and rotation. Verify transformed points hit only the oracle target; reject stale geometry, letterboxing and display gaps. Record input method and topology.
- [ ] **T10/T11 — Recording transitions and timeline gaps.** Record an owned fixture with independent start/static/change/final markers, a stalled producer and dropped/held-frame variants. Verify readiness precedes action, callbacks and PTS uncertainty are retained, and decoded media contains only evidenced states and ordering.
- [ ] **T12 — Recording failure, recovery and storage pressure.** Disconnect the client, close the source, restart the helper, deny output and fill a bounded artifact volume during capture. Reconcile the same recording handle; preserve partial/failure state; prove no false final file, duplicate recording or orphan stream. Include broader output-operation exhaustion in addition to the already-passed screenshot `ENOSPC` case.
- [ ] **T13/T14 — Delivery reliability and capture scope.** Repeat actual media delivery to text-only, image, video and remote clients. Verify receipts distinguish video from frames/OCR, bind selected timestamps and hashes, enforce audio-off defaults and bounded queue/storage behavior, and report slow-consumer gaps without claiming delivery from a local path.
- [ ] **T26 — Additional process/window replacement races.** Exercise concurrent replacement, stale windows and target-ID reuse. Verify every stale action is refused before dispatch and independent fixture state does not change.
- [ ] **T32–T38 — Declared real-app/browser matrix.** Use owned scratch documents and explicitly authorized fixtures/apps; record each OS, app/browser version, route and operation. Verify content/state independently, preserve user documents and exclude unsupported routes rather than inheriting another app's qualification.
- [ ] **T36 — Activity Monitor comparison.** Show an owned worker identified by PID plus process generation. Capture the selected view/filter/refresh state; compare source semantics and intervals without requiring identical asynchronous values; do not quit or force-quit processes.
- [ ] **O03 — Observer-overhead and latency benchmark.** Predeclare thresholds before running. Use repeated matched capture/observer-off and capture/observer-on trials with host-noise controls. Report distributions for idle/active CPU, memory, storage, action/observation/finalization latency, and separate driver/encoder/target costs.
- [ ] **OS/device matrix.** The [coverage adapter](phase-4-plan/k08-device-contract.md) is implemented and offline-checked. Declare exact release-promised OS/build/architecture/device-model configurations, collect device-bound reports and aggregate all 35 underlying cases plus offline safety proof per configuration. Actual live coverage remains deferred; exclusions do not pass. Additional peripheral promises require their corresponding underlying campaigns.

## Reopen criteria

1. Reserve and identify the account/VM/hardware/app matrix required by the selected cases.
2. Confirm the test fixture, independent oracle, cleanup owner and predeclared benchmark thresholds.
3. Run only the selected owned suites; retain failures, blocked cases, source hashes, environment and cleanup evidence.
4. Update the qualification matrix from the evidence. Keep any case unqualified if its setup was unavailable or its oracle did not pass.

Phase 9's GPT-6.1-Sol model-review substitution is not human review; its original human-only gate remains unsupplied. Phase 10 and release remain partial until their applicable qualification and release gates pass.


### O03 implementation update — 30 October 2026

The [K08 matched benchmark adapter](phase-4-plan/k08-overhead-contract.md) now collects source-bound CLI AX polling/scoped-recording measurements and post-window native action latency with predeclared limits. Offline checks pass; the O03 live checklist remains open. Additional routes for persistent native notification-worker resource attribution and action latency during capture are still required before claiming those scopes. OS/hardware encoder CPU and physical disk I/O are not inferred from command CPU and MP4 size.
