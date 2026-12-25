# K08 IME/layout/composition qualification

Status: adapter implemented, live-unqualified. This contract qualifies **manual IME lifecycle evidence plus the driver's unsupported `unicode_text` refusal boundary**. It does not implement or qualify automatic IME candidate navigation, commit/cancel, or semantic writes into marked text. A product requiring automatic composition still needs a new supported route and positive dispatch qualification. The frozen matrix is unchanged.

## Reserved scope and recipes

Real input-source changes remain deferred. Use an explicitly authorized disposable account/VM, the normal private environment scope, `reserved_session` with the actual UID/environment identity, and reopen `A01-DEFER-ime_layout_composition`. Declare every allowed **selected input-source ID** in `input_source_ids`. Under `ime_recipes`, provide all six keys below. Each recipe must contain `source`, `final_source`, `expected_text`, `expected_selection` (`location` and `length` in UTF-16 units), and nonempty `operator_steps` describing the exact installed source, input sequence and intended candidate. Determine expectations before collection; do not derive them from the final output.

| Variant | Required independent evidence |
|---|---|
| `ime_commit` | Actual marked-text callback; active marked range; real insert/commit callback; exact final text/selection with no remaining marked range. |
| `ime_cancel` | Actual marked text, cancellation callback and exact restoration of the original text. A mere disappearance of marked text does not prove cancellation. |
| `candidate_commit` | At least two distinct marked-text values followed by the declared candidate's committed text. This verifies candidate revision in the editor, not a screenshot or guessed candidate-panel selection. |
| `dead_key_commit` | Declared dead-key layout/recipe, actual marked-text callback, followed by committed expected text. Layouts that expose no verifiable marked range remain unqualified. |
| `unicode_selection` | Supplementary Unicode scalar and nonempty UTF-16 selection with valid surrogate boundaries; exact declared final text/selection. |
| `input_source_changed` | Different selected source between baseline and active checkpoint, followed by explicit unsupported-route refusal. This is refusal under the changed source, not proof of mid-emission switch detection. Existing prepared-paste tests separately cover the latter boundary. |

The production input-source query now uses `TISCopyCurrentKeyboardInputSource`, not the underlying layout-source query. An IME backed by a US layout therefore does not satisfy the existing US/ABC-only paste guard. Unknown sources continue to refuse that route. The public semantic insertion contract remains unchanged.

## Collector procedure

`tools/qualify_macos_ime.py` builds the pinned package and collects **one** stage using `--campaign`, `--scope-file`, `--driver-binary`, `--fixture-binary`, `--variant` and `--phase`. The collector never selects an input source or synthesizes IME interaction. Do not run it in the daily session under the current offline-only instruction.

1. `before`: launch an owned fixture, observe its text view, and record the initial clear composition state. Focus is not required at this initial checkpoint. Preserve the private campaign and scratch directories.
2. Operator: focus only that owned text view, select the declared source, and perform the specified sequence. For marked variants, pause while genuine composition is active. For Unicode selection, prepare/select the declared supplementary-scalar text. For source-change, change the selected source. Do not touch existing user documents.
3. `active`: invoke from a separate control channel that leaves fixture focus intact. Capture the actual source, text, marked and selected ranges; issue one public `insert` request with `mechanism=unicode_text`; require `not_dispatched / refused / INVALID_REQUEST`, zero emitted units and unchanged independent editor state. No selected-text or clipboard fallback is allowed. Keep hands off during this refusal window; any input/model/selection/composition event between snapshots fails validation.
4. Operator: commit the declared candidate/dead-key result, cancel as specified, or finish selection/source work. Leave the owned editor focused and its source as declared by `final_source`.
5. `finished`: require exact declared final text and UTF-16 selection, no marked text, then retain the oracle and confirm owned service/app cleanup. Unknown action outcomes preserve the existing recovery fence and block cleanup/continuation.

Every stage writes an exclusive intent file before work. Interrupted/failed stages cannot be silently replayed. A new campaign is required after changing the source tree, binaries, host, scope or recipe. A failed campaign retains evidence and owned resources for explicit inspection; this tool does not abandon actions or automate recovery.

## Independent oracle and gate

The existing non-secure AppKit fixture records actual `NSTextInputClient` callbacks, selected-source IDs, model strings, marked ranges and UTF-16 selections under a case-specific guard. `ime_snapshot` is a read-only fixture observation command, never a production driver command. Secure controls are excluded. SwiftUI updates do not overwrite an active marked range. This oracle is not injected into the driver.

The reducer binds snapshots to contiguous fixture records, exact receiver/reference and raw public requests/results, verifies ordering and source/recipe identity, and rejects effects, truncated evidence, missing callbacks, invalid UTF-16 boundaries and incomplete cleanup. All imported files are hash-bound to the normal qualification report. Import using the environment runner with `--cases A01-DEFER-ime_layout_composition --ime-campaign <root>` and the same scope/pinned binaries. Import launches no fixture or changes any layout. All six variants are required; a checkbox or manually written summary is insufficient.

Passing this adapter reports `composition_automation_supported=false`. It qualifies only the named host/source/recipe and refusal boundary. Real source behavior, candidate UI interoperability, cancellation callback behavior, permissions and reserved device compatibility remain unqualified until the actual campaign passes. Offline synthetic tests are reducer/guard proof, not live IME evidence.
