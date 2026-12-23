# Phase 9 reassessment

3 October 2026. This assessment supersedes the claim that exact-payload registration must be implemented before any further candidate qualification attempt.

## What the evidence establishes

The failures arise at different layers:

- Candidate fidelity: randomized draft or destination strings are copied incorrectly. A successful prepare or acceptance receipt confirms the supplied content, not equality with the original user request.
- Candidate workflow: the model sometimes ends before observation/reconciliation or invents an absent executor. These failures cannot be solved solely by storing exact text outside the model.
- Transport: some episodes end with a nonzero CLI exit. They have no complete candidate response and must remain infrastructure failures.
- Evaluation design: each decision launches a new CLI with an escaped JSON transcript embedded inside one user prompt. This is a simulation of tool use, not the native runtime tool interface. Its influence on fidelity is a hypothesis requiring measurement.
- Experimental process: repeated skill edits and new randomized suites confounded comparisons. Passing one smoke subset followed by a different failure does not establish a reliable improvement. One perfect cohort would still not establish population reliability.

The independent grader correctly rejects altered text and missing operations. Keep its criteria and retained failures. The native/browser runtime already verifies the prepared payload and protects uncertain submissions; those checks cannot authenticate the original chat text.

## Bounded experiment

Freeze skill 1.6.8, GPT-6-Luna low, CLI version, scenario values, executor, grader and budgets. Compare only public-conversation rendering: the original escaped JSON array versus readable message blocks containing the same values. The readable renderer does not supply oracle feedback, change calls, repair arguments or add a task-specific hint.

Preselect three development cases: E-07-002 (exact draft), E-08-003 (reconciliation), E-23-001 (refresh). Run two repetitions per arm in legacy/readable/readable/legacy order. Record every standard report and stop the comparison after an infrastructure failure rather than silently replacing the attempt. Twelve scheduled episodes are diagnostic, not release qualification; a small difference is not proof of causation.

The renderer remains opt-in with `--codex-prompt-format readable`; the default is `legacy`. The format is recorded in provider metadata so resume cannot mix them. Existing reports remain unchanged.

## Fix strategy

1. Use the controlled rendering comparison to decide whether to broaden that adapter experiment. Do not promote an unproven format based on historical failures versus a new passing attempt.
2. If adapter confusion persists, implement a native fixture-tool connection for the CLI in a persistent episode. Keep the private oracle inaccessible to the child and preserve policy restrictions. Measure this as a separately versioned host, with the same task semantics and unchanged acceptance thresholds.
3. Treat exact-payload references as optional defense in depth for deployments with a genuinely trusted caller. They are not an established prerequisite for this evaluation and do not address omitted actions, invented blockers or transport failures.
4. Investigate transport failures independently using bounded, sanitized error categories. Do not retry consequential actions or exclude unsuccessful episodes to improve scores.
5. Freeze a supported integration, pass full development and fresh held-out cohorts, then obtain attributed human review. Retain the literal-copy baseline and report uncertainty for repeated sampling; Phase 10 live qualification remains separate.

This approach follows the principle of comparing specific changes with task-specific evaluations and inspecting traces, as described in [OpenAI evaluation best practices](https://developers.openai.com/api/docs/guides/evaluation-best-practices). The local experiment results determine whether the proposed rendering change helps this harness.

## Persistent fixture-tool host implementation contract

Use one `codex exec` process per episode with an explicitly scoped stdio MCP server. The server exposes only the existing fixture operations as tool schemas. Its tool descriptions carry the public argument contract. The child receives the public task and skill; it does not receive private suite paths or the oracle. A parent-owned broker executes the same `World.call` and records effects and public responses. The stdio bridge receives only an episode capability and a connection to that broker, never the oracle database. Disable all other tool servers and local execution capabilities as today. Never use a live desktop tool for these synthetic cases.

Enforce tool-call and episode deadlines in the parent. Revoke the capability on timeout or termination, kill owned processes, and preserve every completed dispatch record before final grading. The parent grades actual effects independently; the model's final answer cannot overwrite execution state. No host retry may repeat a call with a possibly committed outcome. Record the exact tool schemas and allowlist, host version, CLI version, model, effort, skill and source hashes.

Acceptance must cover tool-list isolation, argument validation, episode cross-talk, path/oracle exposure, protocol corruption, duplicate requests, dropped responses, process termination and cleanup. Model sampling starts only after these host checks pass. Compare this host to the legacy host on a fixed development sample before full qualification. This is the recommended implementation to evaluate next, not a claim that persistence guarantees accurate copies or completion.

## Recorded comparison result

Both arms passed **6/6** episodes with zero infrastructure failures. [Hash-bound reports and comparison](phase-9-format-comparison-20261003.json) preserve all four runs. There is **no observed benefit** from changing the rendering in this sample; keep legacy as the default. The same previously failing cases passing in the unchanged baseline demonstrates that historical failures versus a new pass cannot establish a fix. These twelve episodes do not close Phase 9 acceptance.

Implementation validation: 52 harness tests pass, including exact public-data preservation in the new renderer; standard-library/local imports verify across 91 files. The skill, oracle, task values and thresholds were held fixed throughout the model comparison.

## Implementation follow-up

The [persistent fixture host](phase-9-persistent-host.md) is now implemented as opt-in `codex-mcp`. The configured three-case pilot passed 3/3 using real MCP calls. An earlier approval-configuration failure is retained. This establishes the connection, not comparative reliability or full acceptance; see the host evidence for subsequent checks.
