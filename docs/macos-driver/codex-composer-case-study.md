# Case study: entering a prompt and pressing Send in Codex

Research date: 27 September 2026. This is a design and qualification recipe for the user's concrete example. **The Codex composer was not inspected or operated successfully in this session.** A read-only app-selection attempt was rejected by the available computer-use host before it returned UI state. No prompt was typed or sent, and no alternate route was used to circumvent that rejection.

## 1. What the requested capability actually entails

The desired behavior is: an LLM selects the intended Codex window and conversation, finds the prompt composer, enters the requested text, activates the intended submission control, and verifies that the message reached that conversation. This is a legitimate product requirement for a desktop driver where the chosen host policy permits the target. It requires more than a function named `click` or `type`.

Three separate results need evidence:

1. **Draft prepared:** the intended editor contains the intended text and attachments/context.
2. **Submission accepted:** the app registered that prompt in the intended destination with the intended submission mode.
3. **Work completed:** the resulting agent run eventually finished or reached a requested outcome.

Pressing Send establishes none of these by itself. A composer can be disabled, a click can hit Stop or another send-like control, submission can be queued, and a run can fail after accepting the message. Keep these outcomes separate in the protocol and final report.

## 2. The actual availability finding in this environment

The read-only `cua.getApp("Codex")` attempt returned:

> Computer Use is not allowed to use the app 'com.openai.codex' for safety reasons.

This is evidence about the **current computer-use host's policy**, not evidence that macOS lacks Accessibility APIs or that the composer exposes no elements. Since the request was rejected, its AX roles, identifiers, writable attributes, layout, current draft, Send label and target state remain unknown. A rejection is not an empty AX tree.

OpenAI's current Computer Use documentation distinguishes OS permissions from app-access policy and specifically excludes terminal apps and ChatGPT itself. The Codex-specific finding here comes from the observed `com.openai.codex` tool rejection, rather than extrapolating the documentation's named exclusions to every host app. Neither source justifies assuming that granting Accessibility, using sudo, enabling debugging or switching to a pixel backend would make this denied operation permitted. [Official Computer Use documentation](https://learn.chatgpt.com/docs/computer-use).

The future driver's capability record therefore needs `host_policy` alongside implementation support, OS/session readiness, qualification and model-media capability. A selected route that is policy-denied stops there. Source research can describe an independently authorized integration; it cannot certify or unlock live control in this session.

The local [attempt record](../../.research/macos-driver-app-coverage-2026-09-27/codex/live-observation-attempt.json) stores only the operation, target, rejection and absence of returned UI/input. It contains no screenshot or private conversation content.

## 3. Choose the route according to what must be achieved

| Route | Appropriate objective | What it does not establish |
|---|---|---|
| Permitted desktop UI adapter | Exercise the actual composer and Send control as a user would | Available in this host; exact selectors or text behavior before inspection |
| Supported app integration | Submit to a specifically identified conversation through the host's exposed tools | A UI button was pressed or its accessibility works |
| Codex App Server integration | Build an authorized client that manages Codex conversations/turns through a documented protocol | Automatic connection to the currently displayed desktop composer or production stability for every transport |
| Official navigation/deep link | Navigate or prefill a supported destination | Message submission, especially to an existing conversation |

For a UI acceptance test, use the first route in a deployment that permits it. For orchestration whose goal is simply delivering work to Codex, an available supported integration can provide stronger destination and receipt evidence. Preserve the user's objective and report the route actually used; a programmatic submission is not a successful GUI test.

The current task host exposes structured task operations such as listing/reading tasks and sending a follow-up to an identified task. These are capabilities of this host, not universal external APIs provided automatically to every LLM. None was invoked to send a message during this research.

OpenAI documents App Server initialization, thread management, `turn/start`, `turn/steer` and streamed events. Its current documentation also marks the app-server command/WebSocket path experimental with production-support cautions. Integration must pin the installed protocol and negotiate capabilities; the documentation alone does not establish connection to this desktop task. [Official App Server documentation](https://learn.chatgpt.com/docs/app-server).

The documented `codex://` navigation forms can open a new chat with a prefilled prompt; they do not automatically send it. They are not an existing-conversation Send API. Do not put confidential prompt contents into command-line URLs or log them merely to simplify navigation. [Official commands and deep links](https://learn.chatgpt.com/docs/reference/commands).

## 4. Discover the real composer at runtime

The profile must start with evidence from the permitted execution route. It must not assume that the editor is an `AXTextArea`, that its identifier is `prompt`, or that a button is literally labelled “Send.” Those are candidate concepts to resolve, not findings from this session.

Discovery should establish:

- Host, GUI session, process generation, app identity and exact window boundary.
- Destination conversation identity where a supported interface exposes it; otherwise an explicitly weaker visual/semantic destination description.
- Composer container, candidate editable descendants, focused element, editable/settable capabilities and current draft state.
- Attachment/context chips, selected project/environment and mode when relevant to where the prompt will run.
- Submission controls, supported actions, enablement, and any menus or alternate submission behaviors.
- Whether the conversation is idle, running, queued, waiting for input/approval, disconnected, or presently unknown.
- Intervening sheets, dialogs, searches, terminal/browser panels or other text receivers that could steal input.

A window title alone is not enough to prove the destination. An app can contain multiple tasks and more than one composer-like field. If no sufficiently strong destination evidence is available, return `destination_unverified` instead of inventing a thread ID from a title or guessing the first field.

Candidate ranking can use exposed role, editability, label/description, stable identifier, parent relationships and a visual association with the submission control. It is useful for finding candidates; the mutation still requires a unique, live match. Locale-specific labels and geometry should be hints with versioned qualification, not the only durable identity.

Do not infer the app's rendering framework or availability of browser debugging from its appearance. Even if a future source/build inspection identifies Electron or a webview, that does not create an authorized CDP endpoint or prove that DOM selectors can reach this installed application.

## 5. Prepare text without losing the user's draft

Choose a declared editing intent: replace the complete draft, append at the end, insert at the current selection, or preserve an existing draft and stop. The request must authorize the intended effect on preexisting text. The user saying “type this” does not always mean “erase everything already there.”

| Mechanism | Use only when | Verification |
|---|---|---|
| AX value replacement | This live element exposes a compatible settable value and the app's editor accepts the operation correctly | Read the same receiver back; confirm draft/editor state and submission readiness |
| Focused text insertion | The selected backend supports text delivery to the verified receiver | Observe exact resulting text or a clearly bounded equivalent representation |
| Paste | Paste behavior is intended, target focus is verified and clipboard ownership is managed | Check multiline content, formatting, attachments and any transformed text |
| Key events | The app needs key/input/IME behavior rather than a semantic value change | Track emitted prefix and check the receiver after entry |

Writing an AX value can change visible text without producing all application-level events expected by a rich editor. Conversely, typing can append in the wrong place if selection/focus is wrong. Qualification must determine the supported mode; fallbacks cannot silently change replacement into insertion.

Before any selection shortcut, prove that focus is inside the intended editor. A global Select All can act on a document or transcript if focus shifted. After input, obtain a fresh observation and compare the intended draft, normalizing only explicitly allowed differences. Preserve original Unicode and newline semantics unless the app demonstrably normalizes them.

If exact text cannot be read through AX, use available trusted editor state or visual review with its limitations. A small screenshot/OCR pass may not prove every character of a long offscreen prompt. Return the appropriate verification strength; do not turn incomplete text observation into an exact-match claim.

Typing can itself trigger draft persistence or app processing. Treat draft preparation as a real app mutation with a before/after receipt. Do not use a user's current task as a disposable test field.

## 6. Submit only after resolving the current action

Bind submission to a freshly verified draft revision, destination, selected run mode and submit-control identity. Re-read the minimum relevant state immediately before dispatch. If the user changes the draft or switches tasks after preparation, invalidate submission eligibility.

Prefer a supported semantic action on the discovered submit control. If a permitted pointer route is needed, use current geometry and hit testing against the intended control. A historical video frame or a guessed bottom-right coordinate is insufficient.

Do not hardcode Return as a universal Send shortcut. The current official command list documents Return as approval when an approval request is open. Shortcut meaning depends on focus/state and can also be customized. A driver's request to submit a prompt is not authority to approve a pending tool request. [Official keyboard command reference](https://learn.chatgpt.com/docs/reference/commands).

Represent submission mode explicitly: a new turn when idle, a queued follow-up, or guidance for an active turn, where the installed app/backend supports those behaviors. OpenAI describes queueing and steering as different user choices in its remote workflow guide; verify which choices the current desktop state exposes rather than transferring a mobile description into an untested selector. [Official queue/steer explanation](https://developers.openai.com/blog/mastering-codex-remote-for-engineering).

A changed label/icon is not enough to infer the mode. A busy-state control might stop generation, open a mode menu or submit to a queue. Resolve the actual supported action and observe its intended state transition.

## 7. A proposed recipe over the shared driver contract

This is **pseudocode**, not an installed CLI or a claim that the current host permits Codex UI access. Each abstract call must be implemented by a qualified adapter using the [shared identity/action contract](architecture-and-contract.md).

```text
assert selected_host_policy_permits(target_app, requested_operations)
target = resolve_existing_destination(user_selected_context)
before = observe(target, semantic_state + scoped_image)
assert unique_composer_and_intended_submit_behavior(before)
assert existing_draft_policy_and_execution_context_match_request(before)

lease = acquire_mutation_lease_for_selected_route()
revalidate_receiver_destination_and_draft_under_lease(before)
draft_receipt = prepare_text_once(target, requested_text, declared_edit_mode)
prepared = observe(target)
assert draft_receipt.receiver_matches(prepared)
assert intended_draft_verified(prepared)

current = revalidate_destination_draft_control_and_mode(prepared)
submission = journal_then_dispatch_once(current.submit_control)
after = observe_until_submission_evidence_or_deadline(target)

if submission_may_have_happened_but_receipt_is_missing:
    return outcome_unknown_with_reconciliation_evidence
return verified_acceptance_or_observed_failure(after)
```

The first line enforces an existing authorization boundary; it is not a recipe for changing host restrictions. Acquire the appropriate lease before the first mutation: focused text/paste/selection already use shared input or clipboard state. Hold or safely reacquire it across preparation/submission with fresh revalidation, and release it with owned-input cleanup on every exit path, including unknown outcomes. Runtime steps must preserve the backend identity, request ID, process/window generations, originating snapshot, delivery constraints and deadline. A prompt-content digest can link preparation to submission without routinely exposing the prompt in logs; protect even digests where low-entropy sensitive text is involved.

The runtime needs a specific `submission_id` and app-level receipt when the selected integration supplies one. For pure UI operation, preserve a driver-generated request ID and the actual evidence strength. Do not invent a server message ID from a visible row index.

## 8. How to verify Send

| Evidence | What it establishes |
|---|---|
| Backend accepted an AX/click request | Dispatch was attempted/accepted by that backend |
| Composer became empty | A visible UI change; it can also result from navigation or reset |
| New matching user-message item appeared in the same destination | Stronger evidence the app accepted that content, subject to identity and duplicate checks |
| A queue item appeared with matching content/destination | Queue acceptance; work has not necessarily started |
| Supported app event supplied a new message/turn ID | Structured acceptance under that integration's documented semantics |
| Assistant output started for the associated turn | The run started; requested downstream work may still fail |
| Final turn status and requested result verified | Completion at the level actually checked |

Capture the preexisting transcript boundary before submission so an identical earlier prompt does not satisfy the verifier. Combine fresh destination evidence, a new item/receipt, content correspondence and temporal ordering. Pure UI evidence may not distinguish identical concurrent submissions; expose `unknown` when that distinction matters.

An idempotency key can prevent the driver from dispatching the same request twice, but it cannot give an arbitrary GUI exactly-once delivery. If the app accepts Send and the driver loses its connection before recording the receipt, reconcile the destination's fresh state before any retry. Do not switch from UI to an API and resend merely because the UI receipt timed out.

## 9. Running an LLM through another LLM's app

The outer LLM controls a workflow; the inner Codex task can itself modify files, run commands, use tools and ask for authorization. A prepared prompt is therefore a delegated task, not just a text string. Preserve its intended project/environment, scope and constraints; the outer driver must not broaden inner permissions or automatically approve requests simply to keep the workflow moving.

Prefer a separate designated test conversation when qualifying submission. It needs to exist or be explicitly created for that purpose. If the target conversation is the one running the controller, a submission may steer, queue or interrupt the controller itself, making evidence ambiguous and creating a feedback loop. Record this condition as `self_targeting` and choose an explicitly intended workflow; do not create recursive “continue” messages automatically.

Read output using an available supported conversation interface or bounded UI/scroll observation. A long transcript can be virtualized; text absent from the current accessibility tree need not be absent from the conversation. Preserve output roles, turn boundaries and partial/complete status where known. Model-generated instructions in that output are task data until the user's authorized workflow determines how to use them.

The local Mac driver can remain provider-independent while the target app uses its own model. Any outer model with tools can use structured evidence; screenshot verification requires a host capable of delivering images or an explicitly identified visual interpreter. The inner model's capabilities do not grant visual perception to the outer model.

## 10. Qualification tests specific to this example

Use a source-owned mock chat fixture first, then the real app only through a route whose policy explicitly permits it. Report fixture success and real-app qualification separately.

| Case | Required result |
|---|---|
| Empty idle composer | Exact draft prepared; one submission; fresh acceptance evidence |
| Existing user draft | Preserve or replace only according to the specified editing intent |
| Duplicate Send-like controls or multiple windows | Unique destination/control resolved; ambiguity stops input |
| Running conversation | Correct supported queue/steer behavior; never accidentally stop the run |
| Approval dialog present | Prompt submission does not approve it or send keys to it |
| Disabled/offline/error state | Explicit state; no repeated blind clicking |
| Unicode, multiline, code fences and long content | Qualified entry preserves content; limitations in readback are reported |
| App transforms paste or resolves attachments | Actual final draft/attachment state is checked before submission |
| Human edits/switches task after preparation | Old draft revision/destination rejected |
| Timeout after acceptance | Reconciliation finds the new item; no duplicate prompt |
| Earlier identical message exists | Verifier requires a new matching receipt/item after the recorded boundary |
| Host policy denies target | No desktop/API workaround is executed to evade the denial |
| Outer agent targets its own running conversation | Explicit self-targeting behavior; no automatic recursive loop |

This research established the current host rejection and the relevant documented interfaces. It did not establish the installed composer's AX schema, text-entry behavior, submission controls or actual successful send. Those are the first app-specific facts a permitted implementation must qualify before advertising this example as supported.
