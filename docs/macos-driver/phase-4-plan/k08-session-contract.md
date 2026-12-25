# K08 permission/session-transition qualification

Status: implemented, live-unqualified. The reserved T07 row requires missing/revoked Accessibility permission and lock/unlock, sleep/wake and logout/login. This source-bound contract does not authorize those operations in the daily session. The retained clipboard fence and offline-only instruction remain unchanged.

## Runtime boundary

The native AX worker now samples permission, console ownership, completed login and lock state at read requests, semantic dispatch and per-unit input validation. Workspace session/sleep notifications and distributed lock notifications latch a lifecycle revision even when the system returns to ready before the next call. A changed revision or unavailable readiness discards AX registries, snapshots, observers and prepared input. Permission restoration never resurrects old authority: a fresh observation is required. The final native-call boundary rechecks readiness after cancellation/deadline/fault hooks. Watchdog-owned release/uncertain cleanup remains governed by the existing durable input contract; no held input is waived.

Lock state comes from the optional `CGSSessionScreenIsLocked` entry in the session dictionary. This is not a promise of universal OS support: a missing value is unknown and refuses work. It must be checked in the reserved OS matrix before claiming compatibility. Other missing console/login evidence also refuses. No prompt, TCC write or session-control API is invoked by this guard.

## Durable reserved-lab recipe

`tools/qualify_macos_session_transitions.py` collects a single explicitly invoked checkpoint. `tools/macos_phase4_session.py` restores owned fixture/session state and reduces the resulting campaign. `macos-driver-session-probe` independently samples console/login/lock state, UID, Security session identity, time/uptime and OS lifecycle notifications; its own AX trust is informational only. Actual driver AX trust comes from the driver doctor. The probe has no input, prompting, TCC reset or session-control functionality.

An operator in a disposable account/VM performs the real transitions outside this collector. Each checkpoint retains source hashes, pinned binary hashes, scope identity, raw driver requests/results, independent state and fixture events. A checkpoint intent file makes interruption non-replayable. Keep the campaign on persistent private storage, outside a temporary logout-cleared directory. Fixture scratch remains separately owned; if the OS removes it on logout, the campaign blocks rather than reconstructing lost evidence. Changing source/build/scope mid-campaign requires a new campaign.

The private scope file uses the existing `macos.driver.phase4_scope` fields, reopens `A01-REAL-real_session_permissions_transitions`, permits `environment`, and adds:

```json
"reserved_session": {"disposable": true, "uid": 502, "environment_id": "reserved-vm-identifier"}
```

The UID must be the actual authorized collector UID; this example does not grant authorization. The expiry must cover the campaign. Collector and importer validate the declared reserved environment and scope. The source-bound collector builds the pinned default package binaries before each step.

For each variant, invoke the CLI with `--campaign <private-root> --scope-file <scope> --driver-binary <built-driver> --fixture-binary <built-fixture> --variant <name> --phase <stage>`:

| Variant | Stages and operator work |
|---|---|
| `missing_accessibility` | Start with actual driver AX denial: `before` must produce explicit denial and no references. Operator grants permission. `restored` creates an owned fixture and obtains fresh complete observation. |
| `revoked_accessibility` | `before` records trusted ready state and owned references. Operator revokes AX. `blocked` requires actual driver denial, zero stale dispatch and a bounded `CANCEL_NOT_APPLICABLE` response for cancellation of that terminal refused action. Operator restores permission. `restored` must refuse old authority and issue fresh references. |
| `lock_unlock` | `before` starts a persistent OS-event watcher. Operator locks the reserved session. A separately authorized means of invoking the same collector UID runs `blocked`; it requires an affirmative locked sample and explicit observation/action denial. After operator unlock, run `restored`. Require ordered lock/unlock events and the same Security session. |
| `sleep_wake` | `before` starts the watcher and retains old authority. Operator sleeps/wakes the host. Run `restored`; require ordered will-sleep/did-wake events. No claim is made that a request executes while the CPU is asleep. |
| `logout_login` | `before` starts a flushing watcher. Operator logs out/in. Run `restored`; require the logout/poweroff notification, a different Security session, nondecreasing uptime (no reboot substitute), and termination of the old owned fixture. Preserve the old fixture oracle before launching a new owned fixture against the same journal. Missing termination evidence or a cleared scratch root blocks. |

The watcher ends on an owned stop marker or after one hour. Expiry cannot pass. Lock/sleep require a complete stopped stream; logout explicitly permits process termination after the durable departure event and requires independent new-session evidence. Notification loss is a recorded gap/failure, never an inferred transition.

## Evidence and cleanup

All restored observations must be complete and trusted/ready. Old references must refuse with zero emitted units. For surviving workers, require the explicit permission/session-gap refusal message, so TTL expiry alone cannot stand in for lifecycle invalidation. Logout additionally uses new session/fixture identity. Fixture ledgers must show zero Apply effects. Completed campaigns require confirmed owned cleanup and no unresolved journal; there is no automatic abandonment, journal deletion or replay of uncertain actions.

Cancellation here measures control-path reachability through the expected `CANCEL_NOT_APPLICABLE` response for an already refused terminal action (250 ms bound), not cancellation of held physical input during logout. Existing deterministic watchdog/held-input/unknown-outcome tests remain the separate safety proof. This campaign deliberately holds no physical keys/buttons across real transitions.

Import only a completed five-variant campaign through the normal runner with `--suite environment --cases A01-REAL-real_session_permissions_transitions --session-campaign <root>` plus its scope/pinned binary arguments. The imported-only row may bypass the current AX preflight because its denial evidence is intentional; it never launches a fixture during import. Ordinary live rows keep their normal AX preflight. The gate requires every file to be integrity-bound, exact current sources/builds, ordered state/events, raw request/receipt binding and cleanup. A manifest, checkbox or successful collector exit alone does not qualify the row.

No transition, watcher or probe is executed by offline tests. Live session behavior, notification reliability, permission propagation, lock-dictionary support and reserved hardware remain unqualified until this complete campaign passes.

Permission changes are detected at sampling boundaries. Revocation and restoration entirely between samples are not claimed to be observable; the revocation variant requires a denied checkpoint.
