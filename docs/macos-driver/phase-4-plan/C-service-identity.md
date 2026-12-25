# C — Native service lifetime and trustworthy references

Output: a read-only native service with retained AX instances and responsive status. Mutation is added only in D. Inspect `BrowserClient.swift` for repository transport conventions; do not copy its blocking calls onto the new control lane.

## C01 — Private bounded IPC transport

**Depends on:** A02/A03. **Files:** `S/NativeIPC.swift`, `S/NativeClient.swift`, `T/NativeIPCTests.swift`.

**Steps:** use private Unix sockets under a validated owned directory, peer credentials and an instance handshake; enforce socket path length, file type/ownership/modes and symlink rejection. Use bounded length-prefixed JSON frames, explicit protocol versions, request IDs and timeouts. Make partial reads/writes, EOF and malformed responses explicit. Separate control and work connections or use independently scheduled channels so a blocked work response cannot block cancel/status. Same-user peer credentials are not a claim of protection from every same-user malicious process.

**Acceptance:** oversized/truncated frames, wrong version/ID/peer, slow reader, connection loss, stale socket and concurrent startup tests; no infinite read or lock wait. IPC error after sending a mutation never authorizes retry. **Stop:** transport tests carry fake data only.

## C02 — Supervisor lifecycle and client connection

**Depends on:** C01. **Files:** `S/NativeSupervisor.swift`, `S/NativeServiceLifecycle.swift`, small internal-mode dispatch in `main.swift`, `T/NativeLifecycleTests.swift`.

**Steps:** implement internal `native-service` mode plus explicit public session status/close; bounded singleton startup lock; readiness handshake with executable/build/protocol/instance identity; bounded idle shutdown only when no active mutation, held state or unresolved service work exists. Starting a service does not prompt for permissions. Persist enough owned-child identity to fence stale workers after a supervisor crash. Track PID with process start identity before any cleanup kill; never kill an unrelated reused PID. Do not automatically delete an existing journal or key on startup failure.

**Acceptance:** simultaneous clients produce one service; wrong binary/protocol is rejected; stale owned socket recovery is bounded; client disconnect does not destroy authoritative action state; shutdown refuses unsafe outstanding work. **Stop:** lifecycle is not live input qualification.

## C03 — Isolated AX worker and responsive control loop

**Depends on:** C02/B02. **Files:** `S/NativeAXWorker.swift`, `S/NativeWorkerProtocol.swift`, `T/NativeWorkerTests.swift`.

**Steps:** start an internal `native-ax-worker` process with private inherited channels and a supervisor nonce/epoch. Confine AX calls and observer run loop to that process. Supervisor routes work asynchronously while serving status/control. Limit queue depth and response size. Worker exits on parent-channel loss and refuses stale epochs. A watchdog can terminate only this owned worker after deadline/grace; invalidate its refs and report uncertainty for any permitted work. Do not start a replacement mutation worker until old dispatch authority is fenced.

**Acceptance:** a fake worker that never answers cannot stall status/cancel; old-worker replies cannot finish a newer action; bounded queue overflow is explicit; supervisor/worker crash combinations do not create concurrent dispatchers. **Stop:** use fake no-op commands until D supplies one-use mutation permits.

## C04 — Live instance registry and opaque refs

**Depends on:** C03/B04. **Files:** `S/NativeTargetRegistry.swift`, `T/NativeTargetRegistryTests.swift`.

**Steps:** retain worker-local app/window/element AX handles; issue random opaque tokens with process, producer, worker/session, snapshot and subtree generations and monotonic expiry. Check fresh ownership, retained handle validity, parent/window boundary and action-critical state before use. Treat descriptive labels/IDs as assertions, not instance identity. Match same-title windows by retained instances; if public APIs cannot prove the required relationship, refuse and require a new observation. Bind virtualized content identity separately when an AX object is reused for different data. Cap registry size and invalidate evicted refs explicitly.

**Acceptance:** same-path/same-label replacement, same-title windows, PID reuse, forged token, worker restart, expired ref, registry eviction and virtual-row reuse all reject old authority. Valid stable refs continue working. Tests use backend identities, not only string comparisons. **Stop:** do not invent native window IDs from title/geometry heuristics.

## C05 — Invalidation events, polling and read-only end-to-end wiring

**Depends on:** C04. **Files:** `S/NativeAXObserver.swift`, `S/NativeObservation.swift`, `T/NativeInvalidationTests.swift`.

**Steps:** register per-app observers for supported destruction/focus/window/value/layout events, retaining registration cleanup ownership. Route notifications to generation invalidation and verifier wakeups; fresh reads remain authoritative. Unsupported notifications use bounded polling. Invalidate only relevant state: ordinary value change need not invalidate an unrelated button; scroll/navigation invalidates affected row authority, and helper/session/process change invalidates all dependent refs. Connect native observe/expand to registry-backed results. Session identity unavailable means constrained/unready status rather than made-up attestation.

**Acceptance:** dropped/coalesced/late notifications, unsupported registration, polling deadline, observer teardown and process exit; repeated observations do not leak observers/handles. Old-generation events cannot invalidate a new unrelated instance. **Handoff:** service supports real read-only observation; all mutation endpoints still refuse until D/E.
