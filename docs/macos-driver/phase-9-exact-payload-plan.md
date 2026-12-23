# Phase 9 next implementation stage: exact authorized payloads

Recorded 3 October 2026. Status: optional design only; not implemented or qualified. The [reassessment](phase-9-reassessment.md) supersedes the earlier recommendation to make this integration a prerequisite for Phase 9. It addresses exact payload custody only; it cannot solve omitted workflow steps, unsupported blockers or CLI transport failures. Keep GPT-6-Luna at low effort as requested.

## Evidence and scope

Skill revisions 1.6.7 and 1.6.8 both transposed characters in the same development draft, submitted it, then claimed completion. The [audit](phase-9-candidate-audit-20261003.json) reproduced the fixture responses and grades. A valid acceptance receipt does not prove correspondence to the original request.

The browser worker already checks the filled draft against the supplied payload and binds its digest and destination into a preparation token. Native profiles similarly bind prepared content. These checks protect that supplied content. The missing boundary is between the original user instruction and the model-generated preparation payload. Another digest computed from that same model-generated payload would not close it.

## Implementation sequence

1. Define a versioned host integration that registers exact user-selected text and destination before model execution. Registration belongs to the trusted caller, using bytes from the user message or a user-selected document range. The model must not mint or overwrite this binding. Keep ordinary free-form composition a separately declared capability.
2. Return an opaque reference bound to the session, authorized operation, target, destination, content digest and expiry. Preserve Unicode, whitespace and punctuation byte for byte. Store text privately and exclude raw content from routine logs. References convey no additional policy permission.
3. Add preparation by reference to native and browser adapters. Resolve the reference in trusted code, feed the original bytes to the existing preparation path, and bind the reference identity into the resulting preparation token. Reject references from another session, expired or revoked references, and any request that supplies conflicting literal content or destination.
4. At submission, enforce the original binding as well as current target generation, policy, send authorization, live draft digest and destination. Reconciliation must identify the accepted payload binding. Existing uncertain-dispatch and idempotency rules continue to apply; an expired reference never authorizes resending an uncertain action.
5. Update the skill only after the API exists. Explain when exact payload references are available, how to use them, and how to report unsupported exact-copy requests when the host cannot register the original bytes. Do not advertise the stronger guarantee for model-created files or references.
6. Add a separately versioned fixture/tool contract modeling this actual public integration. The fixture may expose the public payload reference; private oracle values must never repair model output, generate calls on its behalf, or silently replace a wrong submission. Keep the original literal-string cohorts and their failures unchanged.

## Validation and exit conditions

Exercise corrupted bytes, transposed identifiers, whitespace, Unicode, changed destinations, cross-session references, revocation, expiry, changed live drafts, lost receipts and duplicate attempts. Confirm failures occur before consequential input and that reconciliation cannot claim the wrong payload completed the task.

Run matching owned native/browser integration cases. Record public API, host, model, skill and source hashes. Freeze the revised integration before a complete development cohort and provision a fresh private held-out suite after development changes are final. Preserve all scheduled failures and transport gaps. A smoke subset or a lucky rerun cannot erase earlier results or establish broad reliability.

Pass the declared deterministic gates, then obtain attributed human final-answer review for those exact reports. Qualification applies only to the declared host integration; original free-form literal-copy performance remains unqualified unless it independently passes its gates. Phase 10 still needs its remaining live environment and recovery evidence.

## Unresolved integration dependency

The repository CLI receives model-created JSON requests and cannot authenticate an original chat message. It needs a caller that can register user-authorized bytes independently. A local file written by the model, or an expected hash supplied in the same model call, is insufficient. The implementation must define and exercise this trusted caller boundary before claiming that exact text copying is enforced.

No model change, higher effort, new provider, secret, human approval per send, or lowered evaluation threshold is implied by this plan.
