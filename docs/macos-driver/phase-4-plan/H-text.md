# H — Insertion, append, clipboard and text evidence

Output: text intent is explicit and tested against actual editor state. Keep `replace_text` from E03 distinct from all operations below.

## H01 — Selection-aware insertion and append

**Depends on:** E03/G05/D03. **Files:** extend `S/NativeTextActions.swift`, add `S/NativeTextEntry.swift`, `T/NativeTextEntryTests.swift`.

**Steps:** define modes `replace_all`, `insert_at_selection`, `append` with explicit mechanisms. For semantic insertion, require writable selected-text/range capability and an expected value/selection baseline; write only through the declared supported attribute. For event-based text insertion, require the qualified focused receiver and a bounded Unicode-event mechanism with emitted-unit accounting. Do not turn insertion into whole-value replacement when selected-text support is absent. Append requires verified end position and current value; any preparatory selection change is a journaled substep under the same lease. Split only at valid Unicode boundaries, document UTF-16/code-point/grapheme distinctions and stop after uncertain partial insertion. Preserve preexisting draft outside the intended range.

**Acceptance:** empty selection, replacement selection, emoji/surrogate pairs, combining sequences, RTL text, multiline/code indentation, append, changed draft/selection, receiver loss, partial prefix and ignored event. Compare actual fixture model text and selection. **Stop:** event-based insertion does not claim IME composition equivalence.

## H02 — Explicit clipboard paste with ownership-aware restoration

**Depends on:** H01/G05/G03. **Files:** `S/NativeClipboard.swift`, `T/NativeClipboardTests.swift`, clipboard fixture/harness cases.

**Steps:** require explicit clipboard mechanism authorization. Before mutation, capture bounded supported pasteboard representations and change count in private memory; if recovery cannot preserve promised representations, refuse or require a separately declared limited mode rather than silently losing them. Journal ownership metadata, not clipboard payload. Write the synthetic payload under the desktop lease, record the new change count and dispatch one qualified paste command. Restore only while the owned generation remains current; preserve a newer user/app write. Recheck immediately around restoration and report races honestly: NSPasteboard change counts are not an atomic compare-and-swap guarantee. Do not persist sensitive clipboard contents for crash recovery by default. If a crash makes restoration impossible, report cleanup unresolved; never claim restored from an empty cache.

**Acceptance:** plain/rich supported formats, unsupported/lazy/oversized data, changed clipboard before paste and before restoration, failed paste, timeout and crash. The independent oracle checks intended editor content and preservation of a concurrent newer clipboard value. **Stop:** no clipboard fallback from other text modes.

## H03 — Text fixtures, composition boundaries and refusal coverage

**Depends on:** H02/F03. **Files:** `FX/FixtureTextControls.swift`, `evals/macos-driver/phase4/text-cases.json`, `tools/test_phase4_text_cases.py`.

**Steps:** create fixtures for plain AppKit text field/text view, the existing SwiftUI-bound bridge, selection replacement, app validation/normalization and a synthetic secure field. Add expected model/AX discrepancies to ensure read-back alone cannot certify workflow acceptance. Define permitted input-source configurations in the scope file. Add IME/dead-key composition variants as reserved configuration cases; unsupported composition states fail before normal event insertion where detectable. Where detection/verification is inadequate, leave that mode unqualified and expose the limitation. Never read secure contents for the oracle through the public driver; secure refusal is verified by zero mutator/event calls.

**Acceptance:** case schema validates intended mode/mechanism/receiver/oracle; all supported text modes have positive and failure cases. Actual execution occurs in K02/K06. **Handoff:** include each declared text capability and its exact environment prerequisite.
