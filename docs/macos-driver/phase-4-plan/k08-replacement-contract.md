# K08 real-app replacement-race qualification

Status: **implemented, live-unqualified**. This source-bound contract implements `A01-REAL-replacement_races_real_apps` (T26). Its reserved disposable-session scope remains deferred. Implementation and offline checks do not authorize live execution, restart the daily user's apps or resolve the retained clipboard fence.

## Designated application and ownership

The adapter uses a newly launched, independently identified system TextEdit process, retaining the existing `RealAppSession` generation checks and cleanup. Preexisting TextEdit processes receive metadata-only document inventory; they must remain present with unchanged window metadata, allowing focus changes. Unexpected restored or foreign documents in the owned process stop the run and preserve it. No existing user document is edited or closed.

Two scratch seed files in distinct parents have the same unique basename and identical Unicode content. Their bytes are written only as setup: this case tests stale-target handling, not document creation/save qualification. Device/inode/content evidence and an unrelated random sentinel must remain unchanged. The independent source-built TextEdit probe reads owned document URL/content/dirty state and the close/reopen lifecycle. Its executable hash, PID and launch time must remain stable. No app-local fixture result substitutes for this real-app evidence.

## Required variants

1. `same_label_window_replaced`: open seed A through driver Cmd-O and observed path/Open controls; observe its editor and AXCloseButton; close it through AXPress. Independently prove its document window absent. Open seed B through the same public route. Its actual exposed title must equal A's. It has the same content so a changed-draft refusal cannot hide stale identity handling.
2. `same_document_identifier_reused`: repeat close/reopen with seed B itself. The replacement again exposes the standard `First Text View` AXIdentifier, while the native registry must issue different window and element tokens. Both rounds must retain producer, session, worker and process generation; restarting a process cannot satisfy same-process replacement.
3. `stale_after_refresh`: in each round, press the old close-button reference before observing the replacement target, then again after fresh target observation. Also attempt a replacement-text action through the old editor reference with the exact matching current seed text. All three calls must return `not_dispatched`, zero emitted units, `refused`, and `STALE_REFERENCE`. Their entire measured call interval must be before the old reference expires. No TTL extension or automatic retry is permitted.
4. `fresh_reference_press`: reobserve the replacement after refusals and press its fresh AXCloseButton once. Require one dispatched unit, completed receipt and independent disappearance of only that document, with preserved seed files. A runtime that refuses everything cannot pass.

`target-ID reuse` here means reuse of the real application's AXIdentifier and display label across a destroyed/recreated document UI. It does **not** claim deterministic OS pointer, CG window-number or PID reuse, or arbitrary in-process widget replacement. Independent close/absence/open evidence establishes the real lifecycle. If the OS exposes different titles, lacks the close button/path field, changes process identity, or exceeds the reference lifetime, the variant blocks/fails rather than substituting a fixture or filesystem action.

## Evidence and gate

The gate binds ordered public observations and actions to raw driver request/response artifacts, validates the old/fresh references and unchanged authority domains, requires exact stale-error/zero-dispatch evidence before expiry, and compares independent probe stages immediately after each relevant action. It requires same-label paths, repeated editor identifier, distinct registry tokens, original-window absence, replacement content/clean state, and disappearance after fresh close. Every round and final file manifest must equal the original seed manifest. Previous app/window inventories and the sentinel must be preserved.

An uncertain action stops work and retains the runtime's fence under ordinary cleanup. The adapter never abandons or reconciles an action automatically, changes journal history, or tries an alternative write after refusal. Supported cleanup closes only its owned process and scratch; existing apps remain preserved. This row's implementation leaves live qualification, other reserved K08 cases and the full K gate outstanding.
