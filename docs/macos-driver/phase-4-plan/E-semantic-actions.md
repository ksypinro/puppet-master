# E — Verifier and semantic action implementations

Output: the existing three operations become robust and new typed semantics use the same coordinator. All live actions require D; tests can use the fake adapter.

## E01 — Bounded predicates and fresh evidence

**Depends on:** B04/C05/D05. **Files:** `S/NativeVerifier.swift`, `T/NativeVerifierTests.swift`.

**Steps:** implement a whitelist of typed predicates: value equals, enabled/selected/focused, expected window present, visible within container, and new public receipt relative to a captured baseline. Predicate target references are independent of the activated control where appropriate. Use monotonic parent budgets, bounded polling and notification wakeups; never wait for whole-app idle. Evidence contains sample time, identity/generation, predicate, result and redacted values/digests. Unknown reads remain unknown. Expired refs require a scoped fresh observation; re-resolution cannot silently choose an identical-looking replacement. Bind evidence to the coordinator and reconciler through an internal interface.

**Acceptance:** immediate/delayed success, persistent false, unreadable state, deadline, stale predicate target and unrelated activity. `dispatched_unverified`, `verified_state` and `accepted` must be distinguishable. No predicate invokes mutation. **Stop:** do not add arbitrary executable predicates or model-generated scripts.

## E02 — AXPress and typed ensure/value operations

**Depends on:** E01/D03. **Files:** `S/NativeSemanticActions.swift`, `T/NativeSemanticActionTests.swift`.

**Steps:** press only advertised AXPress after fresh policy/identity/enabled/delivery checks. Implement typed numeric set with native type/writability/range validation and expected-current-state precondition. Boolean ensure reads the current state first; return already-satisfied without mutation when appropriate, otherwise use the qualified control action and verify the intended state. A checkbox is not automatically writable because it exposes a boolean value. Unsupported roles/types require a supported recipe or refusal. Press never silently becomes pointer click. Preserve modal callback timeout uncertainty.

**Acceptance:** press exactly once; unsupported action; unknown/disabled state; numeric 40; nonfinite/out-of-range/wrong type; already-enabled zero dispatch; ensure transition once; changed state before permit; semantic-only constraint. **Stop:** no guessed toggle-on-by-pressing-twice logic.

## E03 — Safe replacement, focus and semantic selection

**Depends on:** E02. **Files:** `S/NativeTextActions.swift`, `S/NativeFocusSelection.swift`, `T/NativeTextActionTests.swift`, `T/NativeFocusSelectionTests.swift`.

**Steps:**
1. Replacement requires proven non-secure supported text role, readable old value, affirmative AXValue writability and exact expected current state. Dispatch one setter and verify both typed AX result and stated predicate; qualify application-model effects separately through fixtures.
2. Focus is a separate mutation with foreground authorization, selected window, supported focus mechanism and fresh focused-element verification. Frontmost PID alone is not the receiver.
3. Semantic text selection uses documented range units (UTF-16 for AX text range), bounds and settable range capability. Item selection requires exact supported item/container semantics. Keep range selection separate from pointer drag.
4. Ensure secure/unknown-subrole refusal and redacted errors. Selection/value reads can be internally needed without making them public observation output.

**Acceptance:** read-only/static/secure/unknown field zero setters; stale expected draft; emoji and combining sequences; out-of-range selection; focus goes to another field; selection setter ignored by app; exact read-back. **Stop:** insertion and clipboard belong to H.

## E04 — Semantic reveal and migrated three-route facade

**Depends on:** E03. **Files:** `S/NativeReveal.swift`, `S/Accessibility.swift`, `T/NativeRevealTests.swift`, v2 examples.

**Steps:** implement advertised AXScrollToVisible with SDK/runtime availability checks, target/container identity and bounded visibility predicate. Distinguish dispatch from proven viewport visibility. No action advertised means unsupported; do not synthesize a wheel event here. Retire the unsafe path/label re-resolution and swallowed-error helpers from the active native mutation path. Keep compatibility functions only as thin adapters that cannot bypass the coordinator or issue new authority from legacy snapshots.

**Acceptance:** supported target becomes visible; AX success with unchanged viewport remains unverified; wrong container; unavailable OS/action; stale row; nested container; unsupported route emits no input. No direct AX write/action remains outside the controlled adapter path for these routes. **Handoff:** the core semantic slice is ready for the first owned fixture run, not yet broadly qualified.
