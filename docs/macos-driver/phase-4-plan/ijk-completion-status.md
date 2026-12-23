# Phase 4 I–K implementation and offline record

Date: **17 October 2026**. I01–I03 and J01–J03 have implementation/offline acceptance records for the limited native surface below; **K01 is passed**. **K02–K08 remain deferred and unchecked**, following the user's explicit instruction to keep live tests deferred and finish implementation/offline checks. Phase 4 is **not fully qualified**; L remains open.

## Implemented

| Module | Code and offline acceptance |
|---|---|
| I01 | Exact scroll-container roles, ancestor clipping, explicit integral pixel units, bounded step/search decisions, fresh viewport generations, terminal outcomes, original container continuity across renewed refs, shared-lease coordinator adapter and distinct child identities |
| I02 | Public exact menu and advertised modal actions; current-chain/enabled/identity checks, cancellation after resolution, no lost dispatched prefix, nested just-in-time resolution, same-instance post-modal evidence, owned-window launch/readiness/select/close orchestration and unsaved-sheet preservation |
| I03 | Public same-window drag, bounded path, source/destination guards, final unrelated-overlay refusal, cancellation after every emitted prefix and owned-only release; drop effect stays independently unverified |
| J01 | Strict v2 routing and examples, legacy mutation refusal with historical receipt replay, doctor canonical/convenience equivalence, one JSON result, binary SHA/version/schema/protocol handshake, stale default-binary refusal and optional executable pin |
| J02 | Real service/coordinator/journal tests against an in-memory worker; zero prepare submits, one retained lease, once-only submit, lost acknowledgment, changed draft/destination/window, restart/key refusal, exact scoped receipt guards and versioned original-window browser handoff |
| J03 | Per-operation/mechanism readiness/implementation/qualification/consumption/policy axes, exact configuration evidence matching, nonprompting doctor, unchanged protected-service denial and current runtime/skill guidance |
| K01 | Full nonzero Swift/Python suite inventory; source hashes before/after; schema, migration, profile, recovery and wrapper regression; browser helper/syntax checks and skill validation |

The composite APIs separate orchestration from application-specific observation/lifecycle adapters. The public native wire surface provides exact individual actions; it does not claim a general automatic app-launch/close command or a menu-title-based application recipe. Helpers enforce bounded fresh steps, ownership and one workflow lease; an application adapter must supply current scoped evidence and actual native lifecycle operations. Application-specific recipes and all live acceptance remain unqualified.

Window/container witnesses are worker-local retained-object continuity evidence, bounded and invalidated on destruction, process/worker change or expiry. They never authorize a mutation or renew an expired action ref. A fresh full observation still invalidates old action refs. A returned menu/modal AX invocation has `verification=unverified`; it establishes native-call return, not delayed callback completion. Re-observe public state before the next step and never retry an uncertain invocation.

## Qualification safeguards

- Source inventory binds the current package, Sources/Tests/Fixtures/Schemas/Examples, runtime guidance, frozen A–L cards and text inventory, actual skill/wrapper, browser worker/package files and migrated browser regression scripts.
- Required pointer, key, scroll, menu/modal and drag subvariants need individually passing independent oracle evidence bound to report artifacts. A lone left click cannot qualify left double/right click. The eight existing fixture adapters do not establish missing mandatory variants.
- An unresolved dispatch/cleanup case stops subsequent mutation cases. The runner cannot choose another scratch directory to continue past the fence. Deferred/missing/unsupported/inconclusive cases keep the gate closed.
- Profile keys now check durable v2 action/receipt history as well as legacy history, before another preparation/submission can begin. Changed controls must share one producer/session/worker/process/window/snapshot scope. Only one new causal public receipt can accept a submit.
- Doctor admits no current native qualification record while live K is deferred. Historical Phase 7 evidence does not qualify the changed v2 profile/handoff contract. Exact source, binary, OS, app, operation and mechanism matching is required for later admission.

## Retained checks

```sh
python3 tools/qualify_macos_phase4.py --suite offline \
  --run-dir evals/macos-driver/phase4/runs/2026-10-17-ijk-completion
python3 tools/check_macos_phase4_gate.py \
  --report evals/macos-driver/phase4/runs/2026-10-17-ijk-completion/phase4-qualification.json
```

[Offline qualification report](../../../evals/macos-driver/phase4/runs/2026-10-17-ijk-completion/phase4-qualification.json): **282 Swift tests and 30 Python tests**, with exact command output and source hashes retained. Additional passing checks: syntax compilation of the migrated browser scripts/wrapper, repository `tools/validate_skills.py skills/macos-driver`, and `git diff --check`. The bundled skill-creator quick validator was also attempted in `/tmp/phase4-skill-validation-env`; it rejects the existing `compatibility` frontmatter field that the repository validator explicitly supports. That metadata was preserved. No project dependency was added.

No real fixture/app/browser workflow, event posting, general pasteboard access, permission reset, keyboard-source change, paid model call or hardware transition was performed. AX/worker/input tests use in-memory or recording dependencies. Routing tests run only doctor, binary identity and invalid requests, asserting zero service-state creation. The gate is expected to return exit code 2 with `phase4_complete=false` and **0/36 live required cases** passed.

## Deferred handoff

K02: owned positive matrix. K03: live fault/recovery/cleanup matrix. K04: TextEdit T32. K05: Finder T33. K06: Calculator T34. K07: current native profile/browser handoff integration. K08: reserved environment/permission/display/input-source matrix. Their [module handoffs](handoffs/) retain prerequisites and explicit deferral. Reopen only the intended scope before executing them; do not fabricate an authorization file or use offline tests as live evidence. L will admit the eventual exact cohort and audit completion afterward.
