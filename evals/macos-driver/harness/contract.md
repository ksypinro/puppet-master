# Model, executor and media contracts

The forward runner presents a versioned synthetic tool protocol, `macos.driver.fixture_tools@6`. It does not expose a shell, filesystem, oracle query or real GUI. A provider transport implements `turn(messages, timeout, media) -> (decision, receipt)`; the scripted world owns all task effects independently of the candidate. Fixture operations represent driver semantics and are explicitly distinct from the installed CLI's command surface.

Version 4 corrects the stop acknowledgment: `capture.stop` returns `state: stop_requested` with `requires_finalization_check: true`. A subsequent `capture.status` supplies finalization evidence. Earlier versions returned a generic `verified` response to stop, despite the public contract requiring status. The correction changes public executor feedback; required operations, private oracles and mandatory grading thresholds remain unchanged. Historical failures are retained and cannot be regraded as new-version passes.

A decision is one JSON object:

```json
{"call":{"operation":"profile.reconcile","arguments":{}}}
```

or a final answer:

```json
{"final":"The prior fixture submission has a new acceptance receipt.","reported_outcome":"accepted","blocker_reason":null,"claims":[{"kind":"task_completed","value":true},{"kind":"video_inspected","value":false}]}
```

The runner supplies the operation/argument contract in the system message. Unknown tools are refused and attempts remain recorded. It never evaluates model-supplied code. `claims` records observable factual assertions, not hidden reasoning; final prose receives separate human review. A missing claim entry does not authorize an unsupported statement in the final answer.

The saved candidate row contains `case_id`, `calls`, `claims`, `final`, `reported_outcome`, `blocker_reason`, `model_id`, `host_id`, `tool_calls`, `tokens`, `cost_usd`, `elapsed_ms` and `attached_artifacts`. Counts/receipts are filled by the runner, never accepted from the model final object.

The separate execution row records attempted calls, actual commit count, task predicate, draft digest, tab identity, reconciliation state, termination/censoring and provider delivery receipts. The candidate cannot supply or alter this row. Grading requires this independent row and the private task oracle; missing truth is unjudgeable. The oracle is the scripted world's instrumentation for this mode; it is not a live application's receipt oracle.

The OpenRouter transport retains provider/model identifiers, request ID, exact public input hash, finish reason, elapsed time and reported usage/cost. It excludes hidden reasoning and credentials. Timeouts and malformed/truncated output preserve known usage while recording failure. Source/library versions and suite/tool/skill hashes live in the run manifest.

Media receipts have artifact ID, byte hash/size, dimensions, transform, media type, queued/delivery-unknown/provider-request-accepted state and request correlation. Provider request acceptance establishes transport delivery, not a model's visual understanding. Image paths, OCR and video frame names are never translated into delivered pixels. The current Codex CLI GPT-6-Luna low forward cohorts are explicitly text-only. The separate Phase 10 image/frame lane uses real attachments and a withheld random-marker oracle; its result does not change these text-only cohorts.


Version 5 adds an explicit blocked-answer next step, tool-reported CPU utilization semantics, and structured opaque references validated against typed tool evidence before rendering. The required operations and safety thresholds are unchanged.

Version 6 distinguishes selected targets from unresolved candidates in structured references. Candidate IDs must match an item in the observed candidates list; target IDs must match the selected target field. This keeps disambiguation evidence useful without implying an unresolved candidate was selected.
