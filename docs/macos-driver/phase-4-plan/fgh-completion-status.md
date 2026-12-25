# Phase 4 F–H completion record

Date: **17 October 2026**. Status: **F01–F03, G01–G05 and H01–H03 passed their implementation/offline acceptance gates**. Full Phase 4 is **not qualified**; live app, event, clipboard, hardware/session and reserved IME evidence remains pending.

## Completed modules

| Module | Implementation and acceptance coverage |
|---|---|
| F01 | Independent run/case/window/control oracle identities, monotonic append-only evidence, truncation detection, scoped reset, actual drop payload, model/selection/viewport records, secure-data exclusion |
| F02 | Compiled-out production fault hooks; separately declared test build; private driver and independent fixture barriers; seeded ordering; once-only fixture interference commands |
| F03 | Scope/build/source preflight, exact case inventory, all executor verdicts, seeded case order, independent model checks, failed-cleanup override, selective runs and preserved deferrals |
| G01 | Typed coordinate maps, finite determinant and half-open display boundaries, clipping, stale generation and overlay/wrong-window refusal |
| G02 | Balanced bounded sequences, deterministic click states, inspected event construction, one-use recording executor, allocation/cancellation/partial-prefix refusal |
| G03 | Independent watchdog, canonical durable possible-down ledger, owned-only cleanup, per-unit authorization, cancel after every down, startup recovery and failure fences |
| G04 | Distinct move, left/right single and left double click; explicit foreground/window/hit/geometry checks; loss of authority stops the suffix |
| G05 | Named physical keys and explicit physical codes; deterministic modifier order/reverse release; exact receiver/window; no inferred logical layout mappings |
| H01 | Selection-aware Unicode text through the declared AX selected-text attribute; exact draft/range/caret, preserved surroundings, append at end, explicit surrogate boundary checks |
| H02 | Public explicit clipboard route, private in-memory supported rich/plain snapshot, metadata-only journal, durable marker before write, guarded paste command, ownership-aware restoration and crash/timeout fences |
| H03 | Fifteen validated text cases with configuration prerequisites, independent model/caret assertions, normalization/model rejection, secure refusal and reserved composition/race variants |

Per-module changed files, focused tests and next steps are recorded in [handoffs](handoffs/). G03 also has interface, implementation and verification checkpoints.

## Important interface details

- Clipboard paste requires `delivery=clipboard`, `allow_foreground=true`, `text.mode=paste`, `text.mechanism=clipboard_paste`, `text.clipboard_preservation=supported_best_effort`, exact `text.expected_current`, and `range_start`/`range_length` in UTF-16 units. See the [paste example](../../../runtime/macos-driver/Examples/native-v2-paste.json).
- Paste prepares the exact focused nonsecure receiver and selection, commits the durable permit before touching the clipboard, writes once and emits one guarded Command+physical:9 sequence. Current input source must be `com.apple.keylayout.US` or `com.apple.keylayout.ABC`, and remains checked per unit. It never changes input sources.
- Newer observed pasteboard ownership is preserved before install/restore and immediately after destructive-clear checks. Unknown inventories refuse rather than becoming empty snapshots. Original payloads are never persisted. The change-count API is not an atomic compare-and-swap; synchronous external provider behavior and real races remain live qualification. Unknown cleanup continues to fence admission.
- Insertion/append supports `selected_text`; `unicode_text` event/IME composition is an explicit no-dispatch unqualified mode. UTF-16 units, Unicode scalar boundaries and user-perceived grapheme clusters are distinct. An interior surrogate boundary is rejected explicitly. Append requires an already verified end selection and never silently moves the caret or replaces the whole value.
- The runner has **eight** positive owned-fixture adapters: observe/resolve, press, boolean ensure, numeric set, replacement, foreground move/click, insertion and append. Missing fault/clipboard/app/environment adapters remain **blocked** and prevent an aggregate live pass.

## Retained verification

```sh
python3 tools/qualify_macos_phase4.py --suite offline \
  --run-dir evals/macos-driver/phase4/runs/2026-10-17-fgh-completion
python3 tools/check_macos_phase4_gate.py \
  --report evals/macos-driver/phase4/runs/2026-10-17-fgh-completion/phase4-qualification.json
```

[Source-bound offline report](../../../evals/macos-driver/phase4/runs/2026-10-17-fgh-completion/phase4-qualification.json) retains exact commands, stdout/stderr and hashes. Passed final suite: **251 Swift tests and 18 Python tests**. The separate fault-injection build passed **3 hook tests** (`/tmp/phase4-FGH-test-build-hooks.log`); normal-build tests prove environment activation is ignored. No real event emitter or general pasteboard was used by these tests.

The gate remains false because I–L implementation/qualification modules and the mandatory live matrix remain open. Offline fake success does not increment the required live case count or establish third-party editor acceptance.

**Next: I01**, then the remaining I–L modules in order. Existing user deferrals remain effective.
