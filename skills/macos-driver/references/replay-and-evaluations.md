# Offline replay and evaluation status

Use the runtime's `export --output-dir /absolute/new-bundle` and `replay --bundle-dir /absolute/bundle` commands for evidence review. Import accepts bounded evidence directories, verifies manifest versions and every size/hash, rejects unsafe paths/symlinks and never dispatches actions. ZIP/TAR inputs are unsupported and are not extracted. `outcome_unknown` remains visible uncertainty; replay completeness is not application task completion.

In a full source checkout, optional Python investigation tools are available under `evals/macos-driver/harness/`:

- `timeline.py --input /absolute/replay.json --out /absolute/new-timeline.html --html` creates an escaped offline report linking requests to events and artifact metadata. It does not load the artifact contents or contact services.
- `replay.py parser` validates pinned recorded response envelopes and retains original text; unsupported versions yield explicit mismatch results.
- `replay.py branches` serves only exact captured operation/argument branches. Divergence returns `replay_out_of_domain` without fabricating a result.
- `replay.py plan --current-scope ...` creates a review-only checklist. It does not copy old references/coordinates/credentials into executable requests. Unknown prior submissions require reconciliation before any possible retry.

These are repository investigation tools, not installed-runtime capabilities. Live reenactment remains unsupported. See `evals/macos-driver/README.md` in the source checkout for complete commands and bounds.

Phase 9 implements a synthetic forward runner with private suites, independent graders, Codex CLI/OpenRouter adapters, receipts and review. The requested model is GPT-6-Luna low. The current skill 1.6.8 candidate remains unqualified: a nine-case development smoke recorded seven passes, one exact-text/false-completion failure and one infrastructure failure. No full current-version cohort has passed. Earlier complete and interrupted runs remain preserved; human review is outstanding. CLI dollar cost is unknown. See `docs/macos-driver/phase-9-evaluation-results.md` and `docs/macos-driver/phase-9-exact-payload-plan.md` for evidence and next work. Text-only fixtures do not qualify real-app or visual behavior.
