# B — Deadline-aware AX access and complete traversal

Output: an AX boundary that reports what it could and could not inspect. Use `S/Accessibility.swift` as the current behavior reference, not as a requirement to keep its monolithic structure.

## B01 — Monotonic budgets and cancellation checkpoints

**Depends on:** A03. **Files:** `S/NativeDeadline.swift`, `T/NativeDeadlineTests.swift`.

**Steps:** implement checked deadline arithmetic using an injected monotonic clock; calculate remaining time once per checkpoint; reject expired requests before converting to Float; clamp each AX timeout to the positive remaining budget and configured per-call cap. Represent cancellation with a generation/token that can be checked independently of the AX executor. Define child budgets that cannot outlive their parent action. Keep wall-clock dates for display only.

**Acceptance:** exact deadline, one tick before/after, very large arithmetic, interrupted operation and nested-budget tests; no underflow, wraparound, zero/negative timeout or budget reset. No sleeps in fake-clock tests. **Stop:** do not claim this alone cancels a blocking AX call.

## B02 — Implement the real typed AX adapter

**Depends on:** B01. **Files:** `S/SystemAXBackend.swift`, `T/SystemAXBoundaryTests.swift`; keep direct AX functions inside this boundary wherever practical.

**Steps:**
1. Wrap each AX read/action/write with deadline and cancellation checks, then set/check a timeout on the exact object used for that call. Verify current SDK signatures and availability during implementation.
2. Map known absence separately from unsupported, invalid object, permission loss, cannot-complete/timeout and other native errors. Never turn every failure into `[]` or `nil`.
3. Use CF type IDs before casting boolean/number/string/range/point/size/element/array. Preserve numeric type and reject nonfinite values. Bound copied payloads; an overlarge already-returned value still produces an explicit limit result and no mutation authority.
4. Support `AXUIElementIsAttributeSettable`, advertised action names, indexed child-array reads and attribute counts. Secure field values must not be returned or logged. Unknown role/subrole cannot establish non-secure editability.

**Acceptance:** boundary tests use an injected low-level shim to check timeout application, native-error mapping, unsupported values and truncation. A timeout-setting failure prevents the subsequent API call. **Stop:** no new action is exposed to users yet.

## B03 — Replace uniqueness traversal with a bounded complete-scope resolver

**Depends on:** B02. **Files:** `S/AXTraversal.swift`, `T/AXTraversalTests.swift`; later callers replace `matchingElements`/`copyElements`.

**Steps:**
1. Use an explicit stack/queue, visited-object set, global node/deadline budget, per-depth limit and indexed child pages. Do not materialize an unbounded full child array.
2. When depth is exhausted, mark that branch incomplete and continue eligible queued siblings. A child read failure remains a failed branch, never an empty proven branch.
3. Return `unique`, `ambiguous`, `not_found_complete` or `incomplete`; two matches suffice for ambiguity, but one match is unique only when its declared search scope is complete.
4. For retained exact refs, use narrow identity/liveness checks rather than re-enumerating the entire window for every action. Selector discovery still needs complete-scope uniqueness. State the scope in every result.

**Acceptance:** `AXTraversalTests`: duplicate behind a deep branch; sibling after depth limit; unreadable branch; wide tree; cycle; exact node limit; deadline mid-page; two duplicates early; complete unique; complete absence. Assert zero mutator calls in every traversal test. **Stop:** limits cannot be treated as successful uniqueness.

## B04 — Versioned observation and safe expansion

**Depends on:** B03; registry binding completes in C04. **Files:** `S/NativeObservation.swift`, `T/NativeObservationTests.swift`, v2 schema/examples.

**Steps:** serialize typed observations with per-attribute availability, action/writable-capability facts, bounded values, coverage and explicit scope. Produce expansion tokens containing server-side scope/generation/budget identity; do not trust client-supplied paths. Expansion returns a new observation generation and does not refresh mutation authority for an unrelated old ref. Incomplete observations may show useful data but must expose their limits. Until C04 binds actual objects, observations cannot issue usable mutation refs.

**Acceptance:** truncation/error evidence survives encoding; secure strings are absent; replayed/forged/expired continuation tokens fail; a page cannot escape its parent scope or exceed total bounds. Add schema round-trip tests and assert tokens never serialize native pointers. **Handoff:** observation DTOs are ready for the registry and service.
