# J — Public routing, existing recipes and capability integration

Output: all native callers use the new core and old capabilities retain their contracts. Read the existing integration scripts before migration; do not replace meaningful assertions with schema-only checks.

## J01 — CLI/wrapper routing and v1 migration behavior

**Depends on:** E/G/H/I and A02. **Files:** `S/main.swift`, `S/Models.swift`, `skills/macos-driver/scripts/macos_driver.py`, `SC/`, `EX/`, `T/NativeRoutingTests.swift`.

**Steps:** route v2 native requests through strict decoding and NativeClient; add explicit convenience commands only after their canonical equivalents work. Keep existing browser/capture/telemetry/evidence commands on their current contracts. Freeze the legacy behavior: existing v1 receipt lookup still works; old path-based native mutation refs get a clear migration-required error before any backend work. Expose v2 observe/action/wait/status/cancel/reconcile/session commands and sample full request/response pairs. Preserve stdout as one protocol result; service diagnostics go to bounded private logs. Propagate executable/version identity so the wrapper cannot silently attach to an incompatible supervisor.

**Acceptance:** equivalent canonical/convenience requests; malformed/oversized inputs cause zero service/input work; v1 non-native regression; old receipt retrieval; legacy mutation refusal; mismatch errors. New command usage text matches examples. **Stop:** do not upgrade unrelated wire schemas incidentally.

## J02 — Native form and browser handoff migration

**Depends on:** J01/C04/D02/D05. **Files:** `S/NativeFormProfile.swift`, `S/BrowserHandoff.swift`, native profile/handoff tests and `browser/tests/native-integration.py`, `browser/tests/native-handoff.py`.

**Steps:** replace direct AccessibilityReader mutation calls with the coordinator and pass one internal lease context through preparation/submission. Keep existing draft preservation, destination checks, public receipt reconciliation and no-auto-resubmit semantics. Record native producer/window instance tokens in profile/handoff state, version records and explicitly expire incompatible in-progress legacy records rather than guessing identity. Browser CDP geometry may suggest a candidate AX window; require selected live instance/focus/ownership proof and never claim heuristic geometry correlation is exact. Use the returned exact native ref for actions. Update saved native identity while preserving browser target/profile ownership rules. Do not make browser and native schedulers acquire the same lock recursively.

**Acceptance:** prepare zero commits; submit one; lost acknowledgment reconciles through public receipt; changed draft/window/destination refuses; repeated keys do not redispatch; browser picker returns to the same authorized browser target. Existing journal replay still has no executor. **Stop:** mock browser success cannot qualify the live browser route after this change. The native profile service migration is implemented but unqualified; the browser handoff ref migration remains outstanding.

## J03 — Truthful doctor, status and user-facing guidance

**Depends on:** J02/A01. **Files:** doctor construction, `runtime/macos-driver/README.md`, `skills/macos-driver/SKILL.md`, `skills/macos-driver/references/runtime-status.md`, `T/NativeCapabilityTests.swift`.

**Steps:** list operation/mechanism variants separately with implementation, readiness, qualification, model consumption and policy axes. Report worker/permission/identity/geometry/cleanup limitations without launching a target or prompting. Mark new operations `implemented_unqualified` until K/L evidence is admitted. Explain ref expiry, v1 migration, exact text modes, foreground side effects, uncertain results, cancellation acknowledgment and reconciliation. Link the supported matrix rather than hard-code a global qualified flag. Preserve the policy-denied Codex route and no fallback after possible dispatch.

**Acceptance:** capability combinations for missing permission, stale worker, unsupported OS/action, unknown mapping, pending cleanup and exact matching qualification record. A qualification record for another build/app/variant does not mark the current route qualified. **Stop:** documentation publication cannot promote test status.
