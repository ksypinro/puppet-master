# Phase 4 qualification analysis

Reviewed 15 October 2026. This is a source and retained-evidence review; no new live tests were run and no runtime implementation was changed.

## Verdict and scope

Phase 4 is **implemented for three narrow semantic routes, partially evidenced, and not fully qualified**. There are implementation gaps as well as missing tests. The checked implementation items in `task.md` should not be interpreted as completed P03 acceptance.

Phase 4 in `task.md` maps to **P03 — Desktop control, scheduling and postconditions** in `implementation-and-validation.md`. P03 requires a target registry, bounded AX observation, mutation leases, a verifier and responsive cancellation. Its acceptance includes a native fixture plus scoped TextEdit, Finder and Calculator workflows, with independent checks of ambiguity, stale references, focus changes, cancellation and committed timeouts.

The current request decoder accepts only `press`, `replace_text` and `scroll_to_visible`. Pointer clicks, keyboard input, insertion/paste, drag, general wheel/trackpad scrolling and typed toggle/slider/selection setters are not implemented by this native action adapter. Unsupported routes must remain explicit; their absence cannot count as passing their positive tests.

## What already exists

- AXPress and macOS 26+ target-advertised AXScrollToVisible dispatch.
- Full text replacement with an expected-current-value precondition and exact AX read-back.
- Process start identity, recent snapshot references, role/title/identifier checks, foreground/enabled checks, policy checks, and a mutation lease.
- Durable intent and pre-dispatch markers, immutable terminal outcomes, and no automatic retry after uncertain dispatch.
- Unit coverage for admission helpers, protocol rejection, snapshot binding, lease exclusion and journal durability/recovery.
- Live evidence for the owned native form and process-restart stale-reference refusal. The latest native report records one independent submission commit. The replacement report records `TARGET_LOST`, zero dispatch markers and an unchanged independent oracle.

Evidence: [native report](../../evals/macos-driver/results/phase10-ab71fecaff4446218ae1547fde1d7fb1/native/evidence/report.json), [replacement report](../../evals/macos-driver/results/phase10-ab71fecaff4446218ae1547fde1d7fb1/replacement/evidence/report.json). These are retained historical results, not a fresh certification of every current source file or app family.

## Implementation gaps to resolve

### 1. Window and element identity can survive replacement incorrectly — high priority

`Accessibility.swift:107–135,170–179` selects windows by title and resolves elements by child-index path plus descriptive attributes. `Models.swift:146` and `Journal.swift:539–563` do not bind the observation to a durable window or element instance. Process generation and the 30-second snapshot lifetime do not distinguish two windows/controls recreated within the same process with identical labels and paths.

**Fix:** introduce opaque refs backed by a live target registry, scoped to helper/session and process generations. Retain window/element AX handles and validate ownership/liveness, using lifecycle notifications as invalidation hints plus fresh checks. Supplement with a public stable window identity where available; do not claim that a title or identifier alone is an instance identity. If continuity cannot be established, expire the ref and require observation. A helper restart must invalidate its issued refs. Holding an AX object is not by itself proof of liveness.

**Qualification:** replace the selected window and then a control inside the same process, preserving title, identifier, role and tree path. Old refs must produce zero dispatches; new refs must work. Include same-title windows, reordered siblings and virtualized controls. This extends the existing process-restart test, which does not cover these cases.

### 2. Uniqueness checks can treat incomplete traversal as proof — high priority

`matchingElements` at `Accessibility.swift:360` has no node/time budget or completeness result. Its loop condition stops the entire search when it pops a node at the depth limit, potentially leaving other queued branches unread. `copyElements` at line 375 turns AX errors into an empty list. A single discovered match therefore does not prove there is no second match in an unread branch.

**Fix:** return matches plus traversal completeness, limits and native errors. Use node/depth/time/attribute-size budgets, cycle detection and bounded child reads. Reaching a depth limit must not silently stop unrelated branches. Only establish uniqueness within an explicitly complete scope; otherwise refuse mutation with a distinct unresolved/ambiguous result. Apply the same error accounting to observation coverage.

**Qualification:** duplicates beyond the depth limit, in a sibling after a deep branch, behind a failing child read, and in a wide/cyclic tree must never permit dispatch. A genuinely unique target in a complete scope must remain usable.

### 3. End-to-end deadlines and responsive cancellation are incomplete — high priority

`Accessibility.swift:107–135` performs AX reads before configuring their timeout. Later reads on windows and children, action-name discovery and post-write read-back are not consistently given a freshly computed remaining budget. Setting a timeout on the application AX object does not set it on every child. The observation has node/depth limits but no total time budget. The native action path is synchronous and has no independent cancellation/control lane.

Apple's installed SDK header documents that AX messaging timeouts apply to the specific object, and zero selects the global/default timeout rather than immediate expiry. Consequently the zero-remaining case at line 168 must be rejected before calling AX. See [Apple's timeout API](https://developer.apple.com/documentation/applicationservices/1459345-axuielementsetmessagingtimeout) and the installed `AXUIElement.h:380–402`.

**Fix:** centralize AX calls behind an adapter that checks a monotonic deadline before every call, sets a positive timeout on the actual object, checks setter errors, and preserves native errors. Use an isolated AX worker with a responsive supervisor/control channel. Cancellation must stop subsequent dispatch, preserve possible-dispatch uncertainty, and block conflicting work until reconciled; terminating a worker must never imply that an already sent action was undone. Never kill the target application to satisfy a timeout.

**Qualification:** stall window lookup, child enumeration, action discovery, dispatch and read-back independently. Predeclare response and cancellation bounds. Test cancellation before intent, before dispatch, during the AX call and after app commit but before receipt. Check responsiveness and the independent commit count, including recovery after SIGINT/worker death.

### 4. Text replacement does not check writability — medium priority

`Accessibility.swift:236–254` admits readable text fields, text areas and static text, but does not call `AXUIElementIsAttributeSettable`. Readability and role do not establish that AXValue can be written. An unsupported write currently reaches the possible-dispatch path and can leave an avoidable uncertain result.

**Fix:** require a successful affirmative AXValue writability check before the dispatch marker. Preserve secure-field exclusion and expected-value checks. Expose capability failures distinctly. Apple's [writability API](https://developer.apple.com/documentation/applicationservices/1459972-axuielementisattributesettable) supplies this check; it remains an admission check, not a guarantee against later app changes.

**Qualification:** writable field, read-only field/static text, secure field, unavailable capability, changed draft, Unicode and multiline replacement. Negative cases must have zero setter invocations. Check both AX read-back and the fixture's actual model value; the fixture currently uses a custom NSTextField bridge, so its success cannot establish behavior in arbitrary editors.

### 5. Generic postcondition verification and reconciliation are missing

Press and reveal truthfully return `dispatched_unverified`; replacement verifies only immediate AXValue. There is no generic bounded predicate/verifier or `already_satisfied` ensure contract. Generic uncertain native actions also lack an exposed evidence-based reconciliation operation; the existing reconciliation paths are recipe-specific. Observation alone does not automatically clear a generic unresolved journal action.

**Fix:** add bounded, explicitly requested predicates with fresh evidence, such as a counter transition, expected value, visible target in the correct container, or a newly created receipt. Separate immutable dispatch receipts from later verification/reconciliation events. Add an ensure operation only with explicit desired-state semantics; do not reinterpret every press as idempotent. Unknown outcomes remain unknown when no adequate public evidence exists, even if a private test oracle knows the result.

**Qualification:** immediate/delayed success, no state change, already-satisfied state, mismatched read-back, committed action with lost response, and an outcome that cannot be determined. No false success or repeat dispatch. For reveal, verify viewport/target state independently rather than treating AX success as visibility.

### 6. Same-key receipt retrieval depends on a live, fresh target

`Accessibility.swift:98–146` validates the live target and snapshot before looking up an existing result. Therefore an identical completed request can return `STALE_SNAPSHOT` after 30 seconds, or fail after target exit, instead of returning its durable result. `Journal.swift:597–610` also reconstructs verification as satisfied/unknown rather than returning all original receipt fields.

**Fix:** after request validation and applicable access/policy checks, perform journal fingerprint/conflict lookup before live AX validation. Return the original durable receipt without redispatch, even when the target has exited. Preserve the original verification result. Keep conflicting same-key payloads rejected.

**Qualification:** identical replay immediately, after snapshot expiry, after target exit and after helper restart; changed payload with the same key; concurrent duplicates. Each must retain the original result or explicit pending/unknown state and must not increment the oracle.

## Qualification sequence

1. **Declare the supported scope.** First qualify the three existing semantic routes on a named owned fixture and OS build. Keep broad P03 acceptance open. Do not add coordinate/keyboard fallback merely to make a test pass.
2. **Fix admission, traversal, identity and receipt lookup.** Introduce an injectable AX boundary so error, timeout, replacement and call-count cases can be checked deterministically. Preserve the durable journal contract.
3. **Complete the supervisor and verifier.** Define deadline/cancellation bounds and evidence-driven recovery before expanding action breadth.
4. **Extend the native fixture and oracle.** Add instance IDs, read-only/disabled controls, same-label replacements, nested reveal targets, delayed/no-op actions and deterministic barriers around dispatch/commit/receipt. Record actual model changes and per-target operation counts. Keep the private oracle out of driver/model inputs.
5. **Run the owned native matrix.** Cover T04/T05/T06, the supported portions of T15/T16/T18/T21/T23/T24/T25, and the required replacement cases. Run every route positively and exercise negative guards through the actual adapter, not only pure helper functions. Use reproducible injected ordering instead of timing sleeps alone.
6. **Run scoped real-app acceptance when the deferred backlog is reopened.** TextEdit: scratch plain-text note, save, exact bytes/path/dirty-state oracle. Finder: owned scratch folder/create/rename/open with filesystem identity and UI checks. Calculator: discovered controls for `(12+8)*3`, displayed 60 and operation trace. If a workflow needs an unsupported operation, implement and qualify that operation or retain an explicit gap; do not substitute shell work for the driver action under test.
7. **Publish a Phase 4 ledger.** Record runtime/fixture/source hashes, OS/app versions, operation, case, oracle, result, artifacts, timing and cleanup. Distinguish pass, fail, blocked, unsupported, inconclusive and not-run. Only elevate capabilities for the exact qualified environment and route.

## Exit conditions and remaining boundaries

For a **scoped semantic-route qualification**, every declared positive and negative case must pass with zero wrong-target/duplicate operations, zero unsupported-input fallback, no false verification, bounded response/control behavior and correct durable recovery. Missing evidence leaves that case unqualified. A later observation cannot prove that a non-idempotent action never happened unless the application supplies sufficient evidence.

For **full P03 completion**, also satisfy its real-app acceptance and promised verifier/cancellation/registry behavior, or obtain an explicit revision of the acceptance scope. A narrow fixture pass is useful but does not close that gate.

The user's deferred [Phase 10 test backlog](phase-10-deferred-tests.md) still applies, including real-app workflows, additional replacement races and environment/session transitions. This analysis schedules no tests and does not reopen those deferrals. New pointer/keyboard/clipboard/drag routes would need their own input ownership, geometry, cancellation and cleanup implementation and qualification.

Recommended next implementation slice: **typed AX results and complete bounded resolution, instance-bound references, pre-dispatch writability, and early durable receipt lookup**, followed by the responsive worker/verifier and the owned fixture matrix. These changes address concrete correctness gaps before adding more input routes.
