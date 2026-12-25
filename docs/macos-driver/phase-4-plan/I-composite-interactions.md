# I — Container scrolling, menus/modals and standard drag

Output: bounded multi-step behaviors composed from existing primitives. Each step has its own request/dispatch identity under one parent workflow and lease context; a partial workflow is never retried from the beginning automatically.

## I01 — Container scroll and bounded reveal search

**Depends on:** E04/G02/G03/G01/F03. **Files:** `S/NativeScrollActions.swift`, `S/NativeRevealSearch.swift`, `T/NativeScrollTests.swift`.

**Steps:**
1. Resolve an exact scroll container with ancestor chain, axis, supported actions/writable scrollbar state and visible content. Declare mechanism-specific units: numeric value, page/line action or pixel/line wheel. Never promise equivalent physical distance across mechanisms.
2. Implement one bounded step followed by fresh container observation. Wheel delivery requires foreground geometry/hit guards and a recorded pointer move if needed. Never change mechanism after possibly delivered work without returning control and re-observing.
3. Implement `find/reveal` as bounded search over visible content keys plus neighborhood and viewport state. Set explicit maximum steps, total deadline and no-progress/repetition threshold in the request contract. Invalidate reusable row refs after each step.
4. Stop on unique target visibility, proven edge, no progress, ambiguity, identity loss, cancellation or budget expiry. An unmaterialized row is not proof of absence from the complete data set.

**Acceptance:** nested inner/outer and horizontal/vertical lists, row 173, repeated labels, reused row objects, no-progress, edge, partial wheel sequence and changed container. Oracle checks the correct viewport and target, with no full-distance replay. **Stop:** no trackpad momentum/multi-touch promise.

## I02 — Menu paths, modal actions and owned window lifecycle

**Depends on:** E02/E03/G04/G05/F03. **Files:** `S/NativeMenuWorkflow.swift`, `S/NativeWindowWorkflow.swift`, `T/NativeMenuWorkflowTests.swift`.

**Steps:** represent a menu path as bounded individually resolved steps, each scoped to the current app/menu chain and expected enabled command. Open menus semantically when supported; explicit context-menu pointer route is separately chosen. Observe each resulting menu/sheet before the next action. A modal callback can outlive AX acknowledgment; retain possible dispatch and observe public state rather than pressing again. Implement owned-window launch/wait/select/close helpers needed for acceptance; launch return is not readiness, and unsaved sheets must not be dismissed without the scoped workflow's instruction. Track window ownership separately from app ownership and never blanket-quit Finder/TextEdit.

**Acceptance:** nested menu, duplicate command labels in different scopes, disabled menu item, context menu, delayed sheet, cancel, stale window and unknown modal callback. Oracle validates exact command and no duplicate. **Stop:** no arbitrary menu-title heuristics or synthetic Escape cleanup for unrelated dialogs.

## I03 — Standard drag and observed drop

**Depends on:** G04/G03/G01/E01/F03. **Files:** `S/NativeDragActions.swift`, `T/NativeDragTests.swift`.

**Steps:** define source/destination refs, current geometry, bounded path/duration and explicit foreground route. Validate source hit and destination container before starting; record down, bounded move units and up through G02/G03. Revalidate supported geometry/focus checkpoints without assuming a dragged overlay is the original hit target. On interruption, stop movement and attempt only owned release, recording whether a partial drop may have occurred. Verify application drop state independently; emitted motion/up does not prove successful transfer. Semantic range/item selection remains E03, not a drag imitation. Optional relative/sustained/multi-touch gestures remain unsupported.

**Acceptance:** move card A→B, rejected destination, moved/occluded source, changed geometry, target exit and cancellation after every prefix; fixture records exact source/destination/effect count and release state. **Stop:** no retry after an uncertain drop.

**Target-exit qualification boundary:** I03 uses K's [paired expected-unknown contract](k-expected-unknown-contract.md): real exit after input preparation with zero emission, plus mandatory deterministic post-down loss/release/fence/no-replay evidence. This preserves the target-exit variant without deliberately creating a permanently unknowable live action. It does not claim live post-down process-loss timing or replace the held-input/recovery rows.
