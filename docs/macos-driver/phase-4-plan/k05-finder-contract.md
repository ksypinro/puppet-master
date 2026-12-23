# K05 — Finder shared-window qualification contract

Status: **implemented, live-unqualified**. This contract is source-bound by the Phase 4 gate. Offline implementation does not pass K05 or authorize live execution while the retained clipboard fence and offline-only instruction remain in effect.

## Scope and ownership

`tools/macos_phase4_finder.py` implements `A01-REAL-finder_create_rename_open` with required variants `create_rename_open`, `duplicate_names_scoped`, and `rename_conflict_cancelled`. Finder remains a shared system process. The adapter never launches a replacement instance, sends process signals, quits Finder, closes preexisting windows, or changes view preferences.

Setup creates a unique private scratch root with left/right parents, occupied conflict destinations and unrelated random sentinel files. One AppleScript **make new Finder window** command opens the left scratch parent and activates Finder. This is explicit window setup, not evidence for target folder creation or opening. Its returned window ID must match a unique new window in an independent AX/CG inventory. A setup timeout or identity mismatch preserves resources and blocks. Generic `open`/`reveal` is not used to acquire ownership because it may reuse a user window/tab.

The source-built `macos-driver-finder-probe` validates the system Finder bundle path and process, and correlates AX window bounds with unique layer-zero CG window IDs. Ambiguous or unavailable mapping refuses. Preexisting windows receive only title, document URL, bounds and identity inventory; only the explicitly owned window gets a bounded read-only AX tree. The probe performs no setters, event posting, AppleEvents or filesystem writes. Limits: 64 windows, 1500 nodes, depth 24, four seconds, 250 ms per AX call. Existing-window focus is allowed to change; other recorded metadata must remain identical. Concurrent user changes conservatively block the run.

Every driver observation requires the owned ID still present, its URL within scratch, its exact title unique across Finder, and its window focused. Process generation and independent launch time must remain unchanged. All mutating actions use issued native references, unique observed receivers, existing runtime guards and authoritative terminal receipts. No Finder-specific weakening of secure/disabled/incomplete observation guards is introduced.

## Workflow

Run both parents in one owned window:

1. Capture bounded filesystem and independent UI baseline. Cmd-Shift-N must create exactly one empty directory in the selected scratch parent, with all prior entries unchanged. Discover its actual name from the filesystem; the focused inline editor must contain that exact name.
2. Replace the inline draft with `created` using the accessibility-value text action with exact expected-current evidence. Return commits. Preserve device/inode identity across this naming transition.
3. Return enters rename on the selected item. The focused draft must be exactly `created`; replace with `renamed` and commit once. Require the same device/inode and no unrelated change.
4. Rename that selection to the setup `occupied` directory. Require independent English conflict text naming `occupied`, a unique observed OK button, and no filesystem mutation. Acknowledge once and Escape the pending draft. Never accept replacement/merge, retry or use shell rename.
5. Cmd-Down opens the selected folder. Independently require the owned window's document URL to identify that parent's `renamed` directory, with unchanged filesystem state.
6. Use driver Cmd-Shift-G and its uniquely observed plain text field to navigate to the right parent. Repeat. Identical display names must identify distinct directory inodes; mutations in one parent must preserve all entries in the other.

Unsupported localization, combo-only path editor, modal exposure, AX document URLs, focus, window ID mapping or runtime route is blocked. Do not infer support from offline tests. No shell `mkdir`, `mv`, `open`, AppleScript task operation or alternate input route substitutes for a failed driver operation. Filesystem setup cannot create the target `created`/`renamed` folders.

## Evidence and cleanup

The filesystem oracle records relative paths, kind, device/inode and file size/hash, refusing symlinks/special files and bounding the inventory to 128 entries/1 MiB. `.DS_Store` is explicitly excluded as Finder-generated view metadata. It does not excuse changes to any sentinel or target. The gate reconstructs ordered create/rename/conflict/open transitions, verifies duplicate identities and window paths, requires independent probe artifacts and binds every workflow/cleanup trace entry to saved native request and response artifacts. Required variants cannot be omitted.

Before teardown, read the owned journal without mutation. Any uncertain dispatch or unresolved cleanup retains the scratch and owned window for recovery; no fence disposition occurs. With clean receipts, Cmd-W closes only the uniquely identified, focused owned window. Independently prove its absence and preservation of the baseline. Then the base session may close only its own driver service and remove its owned scratch. The shared Finder process object is detached before base cleanup and has no termination methods. A failure during teardown retains resources and fails qualification.

The full live row requires all three variants, exact source/build evidence, clean journal/cleanup and independently preserved user windows. Offline tests validate orchestration, failure guards and the evidence reducer; they cannot establish real Finder AX exposure, routing, dialog timing or window preservation.
