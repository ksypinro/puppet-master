# K08 available-display geometry contract

Status: implemented, live-unqualified. This source-bound contract covers only `A01-REAL-display_input_geometry_hardware`; permission/session transitions, IME/layout, performance comparisons and the release OS/device matrix remain separate required rows. It does not authorize live execution while the retained fence and offline-only instruction apply.

## Scope and supported coordinates

Run the dedicated owned calibration fixture on each available active display in its current scaling and orientation. Do not change resolution, scaling, rotation, mirroring, keyboard layout, TCC or session state. Require matching complete NSScreen and CG active-display identities, bounds, visible frames, backing scale, rotation and mode pixel dimensions. Missing inventory, mirroring, insufficient space for the owned window, changed topology or unsupported AX exposure blocks the campaign. Only the recorded current configuration is qualified; absent external/rotated displays and other OS/device builds remain unqualified.

The production pointer route accepts `desktop_points_top_left` and `accessibility_screen_points`. It does not have trusted public window/image transform provenance. The campaign must refuse `window_local_points`, `image_pixels` and `cocoa_screen_points` without dispatch. It must never manufacture a screenshot transform or relabel those coordinates as desktop points. Offline affine/window/image helper tests are mathematical safety evidence, not live support for these spaces. Image crop extents use half-open bounds and must lie inside the image.

## Fixture and adapter

`FixtureCalibrationView.swift` exposes a 3×3 grid and a deliberately clipped target in an owned AppKit window. Private fixture commands only position this owned window on the next available display, shift it by 12 points to invalidate geometry, or sample its state. They cannot synthesize a hit. Real mouse-down/up handlers independently log target, geometry epoch, CG desktop location and AppKit view-local coordinates. An app-local event ledger independently records balanced input; no global monitor or user app is inspected.

`tools/macos_phase4_geometry.py` requires six variants:

1. `available_display_grid`: all nine target centers on every display, once for each supported coordinate space. Public AX frames must agree with independent AppKit-to-desktop frames within one point. Each click must have a completed three-unit receipt, exactly one down/up pair and matching target/epoch. Both desktop and local coordinate errors must be at most one point. AppKit's bottom-up local Y is checked against top-down desktop Y.
2. `clipped_point_refused`: a point inside the full target rectangle but outside its actual visible clip must emit no events.
3. `stale_geometry_refused`: retain the old public ref/geometry, move only the owned window, prove a new independent epoch/frame, and require zero dispatch using the old authority.
4. `outside_displays_refused`: a point outside the union of all recorded display bounds must emit no events.
5. `unproven_spaces_refused`: require zero-dispatch refusal for each of the three unbound coordinate spaces.
6. `display_gap_policy`: partition the actual display envelope by rectangle edges to find an interior gap. If one exists, test its midpoint with zero dispatch. If none exists, record `gap=null` and prove that applicability from the topology. This does not claim a live gap test happened on gap-free hardware.

The gap/off-display checks establish conservative end-to-end refusal; the public receipt need not distinguish clipping from the display-union guard. No live hotplug, scaling-change race or unsupported coordinate-space success is claimed. Existing deterministic input/geometry tests cover synthetic geometry/topology invalidation separately.

## Evidence and cleanup

The gate reconstructs exact per-display/grid/space coverage, requires ordered before/shift/after snapshot epochs, binds them to original fixture oracle events, rejects missing/wrong-target/duplicate/nonfinite hits, checks all action intervals against the relevant geometry epochs and binds every receipt/geometry to raw driver request/response artifacts. Variant labels alone cannot pass. Source/build and independent-oracle integrity checks remain mandatory.

Any uncertain input result stops the campaign without replay. Existing owned-fixture cleanup preserves unresolved journals/app state and recovery fences. Otherwise it closes only the owned fixture/service and removes its scratch. Current available-display calibration does not complete all of K08 or waive reserved hardware/environment requirements.
