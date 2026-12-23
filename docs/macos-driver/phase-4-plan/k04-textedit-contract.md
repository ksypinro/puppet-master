# K04 TextEdit implementation and evidence contract

Status: implemented; live qualification deferred. The retained clipboard fence is
unchanged. This contract grants no permission to run a live campaign or recover it.

## Runtime capability

Only `com.apple.TextEdit` at `/System/Applications/TextEdit.app`, bound to the
worker's current process generation, may use the document-editor exception.
The element must have role `AXTextArea` and identifier `First Text View`.
`AXValue`, `AXSelectedText`, and `AXSelectedTextRange` must all be affirmatively
settable. Unsupported enabled/editable/protected/subrole attributes are accepted
only as the explicit AX `attributeUnsupported` result for this scoped editor.
Explicit false enabled/editable, true protected content, secure subrole, read-only
setters, no-value results, timeout and other failures refuse. Other applications,
paths, roles and identifiers keep the existing guards.

The TextEdit-specific `AXDescription` diagnostic is explicitly reported `omitted`
for the qualified capability shape. It is never converted from failed to available.
All other observation failures still make coverage incomplete. TextEdit windows
include `AXDocument` and `AXEdited`; CFURL document metadata is represented as a
bounded string. No synthetic enabled/nonsecure attributes are published.

Each action and input guard rechecks the capability and retained identity. After a
keyboard shortcut's main key-down is authorized, a remaining suffix consisting
**only of key-ups** may finish despite its intentional window/focus transition.
This cannot authorize another down, skip an ordinal or replay a gesture. Before
main-key dispatch, focus loss still refuses and owned cleanup remains responsible
for releasing modifiers. The physical emitter, ledger and cancellation rules are
unchanged.

## Owned live recipe

`tools/macos_phase4_textedit.py` uses a new independently identified TextEdit
process with state restoration disabled. Existing processes/windows are inventoried
and compared afterward using metadata-only probes; existing document bodies are
never read or retained. Initial restored-document detection uses URL/character-count
metadata before any content read. Unexpected restored documents preserve the new process
and scratch state instead of terminating it.

1. Keep an empty owned anchor window. Create the target via a driver Cmd-N or an
   observed unique New Document button. Discover the new window and editor afresh.
2. Inspect the public Format menu. Use Cmd-Shift-T only when Make Plain Text is
   uniquely advertised; confirm Make Rich Text afterward. Already plain documents
   are not toggled. The current recipe requires these English labels.
3. Replace the empty editor with Unicode/multiline text through the native setter.
   Confirm text and dirty state. Submit a stale expected-current request and require
   zero-dispatch refusal with unchanged content.
4. Save using driver Cmd-S, the standard Go to Folder panel, observed filename
   field and Save button. Every control requires a complete unique native snapshot;
   unsupported dialog controls block instead of falling back to shell/AppleScript.
5. Compare exact UTF-8 bytes (no BOM, LF), inode/device, document URL, clean state,
   and independent read-only AX content. Close through Cmd-W, reopen through Cmd-O
   and the file panel, and confirm unchanged bytes and identity.
6. Create a second UI-written document of the same basename in a different owned
   directory. Require actual duplicate exposed titles and native observation's
   `AMBIGUOUS_TARGET` refusal. OS title disambiguation leaves this variant blocked;
   synthetic duplicate observations cannot qualify it.
7. Preserve the unrelated scratch sentinel and all prior TextEdit windows. Retain
   copies of actual saved bytes and the complete action/oracle trace before cleanup.

Only directories and an unrelated sentinel are shell-created. No target document
is created, modified, saved, renamed or opened by a filesystem or AppleEvent fallback.
The source-built `macos-driver-textedit-probe` only reads AX from a verified system
TextEdit PID, with traversal/deadline bounds. It neither prompts for permissions
nor sends input. GUI tests have not been executed in this continuation.

## Gate and offline proof

The frozen row requires three variants: `create_plain_save_reopen`,
`changed_draft_refused`, and `duplicate_title_refused`. The gate checks bound file
artifacts, hashes, exact encoding/content, distinct file identities, independent
saved → closed → reopened observations, actual duplicate-title observations, and
absence of unknown/incomplete actions. A summary flag alone is insufficient.

Offline tests cover scoped capability acceptance, app/path/identifier/role spoofing,
secure/disabled/protected/read-only/error refusals, stale text, explicit diagnostic
omission, shortcut release-only tails, file/URL/dirty-state checks and malformed
qualification evidence. These tests establish implementation behavior only.

K04 remains unchecked until the complete live recipe passes against current
sources/builds in explicitly reopened scope after the retained fence is resolved
through its existing authorized contract. Other locale/dialog/OS versions remain
unsupported until exercised; no TextEdit qualification is inherited from fixtures.
