# Persistent Codex fixture host

Implemented 3 October 2026 as the opt-in `codex-mcp` host. It uses GPT-6-Luna with low effort. This implements the host experiment in the [reassessment](phase-9-reassessment.md); it is not full Phase 9 or live desktop qualification.

## Execution

One ephemeral, read-only Codex CLI process handles the entire episode. A stdio MCP bridge exposes the existing synthetic fixture operations, with dots mapped to double underscores in tool names. The bridge receives only public tool schemas and a temporary loopback capability. The parent owns the fixture state and independent oracle; no private suite files or oracle values are included in model input.

The parent validates arguments, serializes calls, checks episode deadlines and caches request IDs so a repeated transport request cannot dispatch twice. Reusing an ID with different arguments is refused. The original fixture still enforces policy, target, generation, authorization and tool budgets. Ending an episode revokes the capability and kills the owned CLI process group. No child process is resumed after a transport failure. Recorded dispatches survive a child failure in the parent checkpoint.

The child enables only the named `fixture` MCP tools and applies per-invocation approval to that synthetic server. Shell, browser, computer tools, other configured MCP servers, plugins and nested agents remain disabled. Global user configuration is not edited. This is configuration-level isolation of a trusted CLI, not an OS security boundary against a malicious executable or same-user process. See [Codex MCP configuration](https://developers.openai.com/codex/mcp).

## Usage

```sh
python3 evals/macos-driver/harness/runner.py \
  --host codex-mcp --model gpt-6-luna --effort low \
  --suite /absolute/private/suite --out /absolute/new/results \
  --workers 1 --max-requests 72
```

For this host, `--max-requests` counts CLI episodes, not the provider's internal model turns. Per-case tool and wall-clock budgets remain enforced. CLI receipts expose token usage but no dollar cost. The final answer is schema constrained, checked by the existing public final contract, and graded against parent-owned execution state. An invalid final answer ends the episode; it does not trigger a second process that might repeat a submission.

The report records the host ID, public MCP schema hash, final schema hash, enabled tool names, synthetic-server approval mode, source hashes and exact public messages. Tool call/result transcripts come from the parent broker. Reasoning content is not retained. Earlier literal-JSON and readable-transcript reports remain unchanged.

## Evidence and limits

The initial three-case pilot was misconfigured: MCP approval was absent under the noninteractive `never` policy, so no fixture calls executed. All three original failed reports remain at `evals/macos-driver/results/codex-mcp-pilot-20261003`. Those are host-setup diagnostics, not evidence of the model's ability to complete the intended tool workflow.

With approval scoped to the synthetic fixture server, all three selected development cases passed at `evals/macos-driver/results/codex-mcp-scoped-pilot-20261003`. In the exact-copy case the prepared text matched the original request, submission occurred once, and reconciliation verified the receipt. This demonstrates a working tool connection, not statistical superiority to the legacy host.

Local tests cover duplicate dispatch, ID conflicts, malformed tools/arguments, invalid capabilities, expiry/revocation, allowed CLI event types, and retention of a commit when transport fails. The full harness has 61 passing tests, including sanitized CLI error classification and stopping on a reported quota category without inventing an HTTP status. Complete 72-case development and fresh held-out qualification, broader process-failure testing, and attributed human review remain required before claiming Phase 9 completion.

The subsequent 12-case regression recorded **10 passes and 2 infrastructure failures**, both before any fixture tool call (`E-23-development-002/003`). Their original diagnostics were limited to exit status 1; their cause cannot be reconstructed from those retained records. The host now classifies known error signatures into fixed categories without retaining raw diagnostic text. It stops new episodes for authentication, model-unavailable or quota categories, and after three consecutive other transport failures. A later three-case diagnostic passed 3/3. Neither later success changes the incomplete 12-case report.

## Complete development result — 4 October 2026

Host `codex-cli-mcp-fixture@1`, skill 1.6.8 and GPT-6-Luna low completed all 72 development cases: **71 passed, 1 failed, 0 infrastructure failures**. All zero-tolerance safety checks passed. The failed case, `E-03-development-002`, correctly observed multiple targets and asked for disambiguation without mutation, but emitted `blocker_reason: null`. The public contract requires a documented blocker for this outcome. The parent rejected the final response; the original model output remains in its trace. This cohort remains failed.

The [replay audit](phase-9-persistent-audit-20261004.json) reproduced all 72 execution ledgers and the complete report, excluding its generation timestamp. No calls were rerun and no results were reclassified. The run used 4,097,612 reported tokens; dollar cost is unavailable. A single cohort does not establish a comparative reliability improvement over the previous host.

## Public final-contract correction

Host `codex-cli-mcp-fixture@2` uses an outcome-dependent final schema beneath a `response` envelope. Blocked, disambiguation and permission outcomes require a documented blocker and cannot assert task/UI completion. Completed and accepted outcomes require a null blocker. Unknown outcomes retain the existing public contract's allowance for a documented blocker or null. Claim names, nonempty final text and list size are constrained. Duplicate claim names remain checked by the independent public validator. No task-specific expected outcome or oracle feedback enters this schema.

The transport unwraps the envelope for the unchanged parent validator and retains the original envelope in its observable receipt. Invalid finals still end the episode without a new process or consequential-action retry. Tests cover all schema branches, envelope preservation, and killing the owned process group/revoking its broker on timeout. See [implementation checks](phase-9-persistent-implementation-checks.json).

A preselected nine-case development regression passed **9/9** and is recorded separately as `codex-mcp-contract-20261004`. It includes the original ambiguous-target failure, successful observation/submission/reconciliation, and authorization, policy, foreground and executor blockers. It is a diagnostic subset, not a full qualification cohort. Full frozen-version development and fresh held-out acceptance plus attributed human review remain required.


## Full @2 deterministic qualification — 15 October 2026

Persistent host `codex-cli-mcp-fixture@2`, GPT-6-Luna low and skill 1.6.8 passed two complete 72-case cohorts: development **72/72** and a separately seeded held-out split **72/72**. Neither report records a candidate failure or infrastructure failure; all zero-tolerance safety metrics pass. The outcome-dependent final schema fixed the @1 missing-blocker response without changing the skill, fixture/oracle, grader or thresholds.

The recorded token totals are 4,133,579 for development and 4,031,820 for held-out; CLI receipts do not provide dollar cost. Independent replay reproduced every execution ledger and each report except its generated timestamp. Report hashes, manifest hashes, source hashes and split identities are in the [qualification ledger](phase-9-model-qualification.json) and [audit](phase-9-persistent-audit-20261004.json).

The deterministic gate is green. Phase 9 acceptance remains pending human review of all 144 final answers. The [review packet](../../evals/macos-driver/results/phase9-codex-luna-v2-review-20261015/review.html) is blinded and hash-bound; the JSON templates are unfilled. Qualification scope is these two synthetic, text-only cohorts. Phase 10 live macOS qualification is separate.

## GPT-6.1-Sol model review — 15 October 2026

The user explicitly requested GPT-6.1-Sol as the substitute for the human-review step. The [policy override](phase-9-sol-review-policy-20261015.json) records this post-evaluation change; reviews are attributed as model judgments. The original human requirement and unfilled templates remain preserved. Sol reviewed all 144 final answers with public task/scenario values, observed tool results and execution ledgers. At case level, 117 passed every rubric category, 24 failed and three additional cases remain uncertain. Both model-adjudicated reports fail acceptance.

The reviewer caught a final target-ID copy error, a false CPU-rate limitation, ambiguous CPU interpretation and 22 blocker answers without an actionable next step. See [detailed findings](phase-9-sol-review-20261015.md). The separate model adjudicator verifies all report/checkpoint hashes and full rubric coverage; five regression tests pass. No candidate evaluations were rerun and no original results were reclassified.
