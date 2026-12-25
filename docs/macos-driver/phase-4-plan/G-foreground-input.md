# G — Geometry, synthetic input ownership, pointer and keys

Output: explicitly authorized foreground input with a cleanup owner independent of AX. These modules are necessary for the original first-release native route. No semantic action automatically falls back to them.

## G01 — Coordinate contract and fresh hit validation

**Depends on:** C04/C05/B02/A02. **Files:** `S/NativeGeometry.swift`, `S/NativeHitValidator.swift`, `T/NativeGeometryTests.swift`, `T/NativeHitValidatorTests.swift`; inspect `Capture.swift` metadata without rewriting capture.

**Steps:** define `desktop_points_top_left`, window-local points and image-pixel coordinates as distinct types. Image points require a capture-derived mapping, valid-content region and geometry generation; reject ambiguous/missing transforms. Implement affine/piecewise conversions only for supported layouts, with finite-number checks. Bind window/frame/display generations and re-read current geometry before input. Compute an interior point from visible clipped bounds, then perform fresh AX hit-testing and owner/window ancestry validation; block overlays, sheets and mismatched targets. Do not treat title/bounds correlation as exact AX-to-CG window identity. If exact capture mapping is unavailable, permit only the independently qualified AX-coordinate route, not guessed image coordinates.

**Acceptance:** synthetic unit cases for scaling, negative origins, crop/resize/letterboxing, display gaps, stale generation and clipping; fake hit tests for wrong owner/window and overlay. Real hardware calibration stays a K06 gate. **Stop:** no events are emitted by this module.

## G02 — Deterministic event sequences and emission receipts

**Depends on:** G01/A03/D03. **Files:** `S/NativeEventSequence.swift`, `S/CGEventEmitter.swift`, `T/NativeEventSequenceTests.swift`.

**Steps:** turn action specs into bounded event units: pointer move/down/up, key down/up and wheel delta. Every unit has action ID, ordinal, mechanism, target constraints and planned state change. Use public CoreGraphics APIs; check local creation failures, but represent successful posting as emission only because the application may not consume it. Implement a fake recording emitter before the real emitter. Use one serialized supervisor-owned emission lane and the D03 permit boundary; never run event emission concurrently with AX mutation. Limit count, delay and total duration. Do not add global key monitoring.

**Acceptance:** exact sequence fixtures, failed event allocation, cancellation between units, timeout, partial prefix and wrong epoch. No emitted suffix after cancel. No application-success flag is set by the emitter. **Stop:** real held-input sequences remain disabled until G03 passes.

## G03 — Held-input ledger and independent cleanup watchdog

**Depends on:** G02/D04. **Files:** `S/NativeHeldInput.swift`, `S/NativeInputWatchdog.swift`, `T/NativeHeldInputTests.swift`.

**Steps:** first implement an internal `native-input-watchdog` process with bounded private IPC, supervisor identity/epoch and parent-channel liveness detection. It is the sole real synthetic-event emitter and owns an in-memory held-state ledger plus durable recovery data; the supervisor grants one-use sequence permits. Persist possible-down ownership before emitting each key/button down; clear ownership only after corresponding release evidence. Cleanup runs independently of both the AX worker and supervisor, so a hung AX call, supervisor death or journal failure does not disable narrowly scoped emergency release. The watchdog must stop new sequence units and attempt owned releases on supervisor-channel loss without waiting for a fresh client. On restart, fence/check the prior watchdog's process generation before starting a new emitter; do not target a recycled PID. Refuse new gestures when relevant physical keys/buttons are already held or ownership cannot be established. Do not synthesize releases for arbitrary user-held inputs. Concurrent human input cannot be perfectly distinguished in every case; record that limitation and stop further gesture units on detected interference. Unresolved cleanup remains a fence requiring explicit resolution. If the watchdog itself is killed or the OS session disappears, immediate release cannot be guaranteed; preserve that distinct recovery limitation rather than claiming crash-proof cleanup.

**Acceptance:** cancel after every down, mid-hotkey, mid-drag, target exit, worker death, supervisor failure and journal-write failure. The independent fixture event ledger sees only the emitted prefix plus owned releases; no orphan owned held state in qualified cases. Test startup recovery separately from normal defer cleanup. **Stop:** never report cleanup success merely because the process exited.

## G04 — Foreground move and pointer click

**Depends on:** G03/G01/E03. **Files:** `S/NativePointerActions.swift`, `T/NativePointerActionTests.swift`, pointer fixture cases.

**Steps:** require explicit foreground delivery and authorization; acquire lease before activation/focus; bind the selected window, wait for actual focus and revalidate hit point immediately before down. Implement move, left single/double and right click as separate variants with exact click-state sequencing and bounded timing. A pre-action focus change is a recorded side effect. Refuse unsupported counts/buttons/modifiers/long press until separately implemented and qualified. A right click opening a context menu requires postcondition evidence. On geometry/focus loss between units, stop and perform owned cleanup, preserving partial dispatch. Pointer posting never substitutes for a rejected semantic-only request.

**Acceptance:** each supported variant's exact event/effect counts; occluded, disabled, moved and wrong-window refusal; focus switch between preparation/down/up; context menu appearance; no click when only move requested. **Stop:** background process/PID posting is not an exact-window implementation.

## G05 — Foreground keys and hotkeys

**Depends on:** G03/E03. **Files:** `S/NativeKeyActions.swift`, `T/NativeKeyActionTests.swift`.

**Steps:** define a documented small key vocabulary (Return, Escape, Tab, arrows, Delete/Backspace and explicit physical key codes where needed) plus Command/Shift/Option/Control modifier combinations. Distinguish physical keys from logical text. Require the exact focused receiver/window when editing, and the exact window/menu context for commands. Press modifiers in deterministic order, release in reverse, and check deadline/cancel/focus before each bounded unit. Keyboard layout provenance is required for mappings that depend on layout; never change layout as a hidden setup step. A hotkey action never also activates a button to achieve the same command.

**Acceptance:** simple key, Command shortcut, unsupported key, wrong receiver, missing focus, layout mismatch, interference after modifier down, lost response and cancellation. Oracle checks one command and complete owned release. **Handoff:** basic input is implemented; live positive qualification belongs to K02/K03.
