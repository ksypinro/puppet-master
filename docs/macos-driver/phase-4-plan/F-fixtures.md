# F — Owned fixture, independent oracle and deterministic runner

Output: qualification infrastructure with explicit case outcomes. Building the runner is different from passing its live cases.

## F01 — Extend fixture state and independent operation oracle

**Depends on:** A01/A02; may be prepared earlier without operating the UI. **Files:** `FX/DriverFixture.swift`, new `FX/FixtureOracle.swift`, `FX/FixtureControls.swift`, `runtime/macos-driver/Fixtures/README.md`, `tools/test_phase4_oracle.py`.

**Steps:** add independent window/control instance IDs, writable/read-only/disabled/secure controls, semantic toggle/slider, real text model and selection, duplicate labels, deep/wide tree fixture where practical, nested/virtualized lists, pointer/key event surface and drag destination. Use small AppKit-backed controls where exact accessibility behavior is required; do not fake application model updates in the driver. Oracle records case/run/instance IDs, monotonically increasing operation sequence, actual content/selection/viewport/drop state and event counts. Add public synthetic acceptance receipts separately. Only the harness gets the private oracle path; the driver and candidate model do not.

**Acceptance:** deliberate wrong-target and duplicate operations are distinguishable; a missing/truncated oracle yields inconclusive; reset is case-scoped and does not erase unrelated evidence. Secure test values never enter public receipts. **Stop:** do not claim SwiftUI/custom AppKit fixture success qualifies ordinary third-party editors.

## F02 — Deterministic interference and crash barriers

**Depends on:** F01/D03. **Files:** `FX/FixtureFaultController.swift`, test-only runtime fault hooks, `T/NativeFaultHookTests.swift`, `tools/test_phase4_faults.py`.

**Steps:** provide named barriers before/after intent, permit, native call, fixture commit and receipt. Separate driver hooks from fixture barriers; the fixture independently signals actual effect. Permit harness-controlled same-process window/control replacement, focus switch, draft edit, geometry move, no-op action, delayed commit and blocked AX callback. Production binaries must not accept arbitrary fault commands; gate hooks to a declared test build and private owned fixture endpoint. Include seeded ordering and explicit barrier acknowledgments; never rely on a lucky sleep to create a race.

**Acceptance:** reproduce each ordering with fake emitters; untrusted/normal clients cannot enable hooks; committed-but-response-lost yields one oracle effect and unknown until public evidence allows reconciliation. **Stop:** fault hooks cannot supply a successful outcome to runtime verification.

## F03 — Phase 4 runner and report contract

**Depends on:** F02/E04. **Files:** add `tools/qualify_macos_phase4.py`, `tools/test_phase4_runner.py`, case data under `evals/macos-driver/phase4/`.

**Steps:**
1. Implement `--suite {offline,semantic,input,text,composite,faults,apps,environment,regression}`, optional `--cases`, required unique `--run-dir`, optional `--seed`, and `--scope-file` for live authorization/environment details. No suite default should launch apps.
2. Preflight binary/build/schema/fixture hashes, permissions and the scope declaration without prompting or changing the machine. Deferred case IDs require their explicit reopened scope in the file; a flag alone cannot supply human authorization.
3. Create one owned scratch root and unique fixture bundle/session; record baseline, execute driver requests, collect independent oracle, compare expected dispatch/effect/cleanup, retain stdout/stderr and artifacts with hashes. Never put secrets in argv or public reports.
4. Report pass/fail/blocked/unsupported/inconclusive/not-run/deferred distinctly. Include durations, limits, run/seed/environment, source hashes before/after and exact case inventory. A required missing case prevents an aggregate pass.
5. Always clean only owned resources, verify cleanup, and retain failed evidence. Treat cleanup failure as a qualification failure with ownership details.

**Acceptance:** fake subprocess tests for every verdict, lost oracle, changed inputs, timeout, partial JSON, cleanup failure, selective runs and deferral enforcement. The runner detects deliberate duplicate/wrong-target outcomes. **Handoff:** document exact CLI examples and minimum scope-file schema before K uses it.
