# Observability, durable logging and replay

Plan date: **2026-09-28**. This specification now has a partial runtime implementation: a local SQLite WAL journal, HMAC fingerprints, intent-before-dispatch, idempotency, unresolved-action blocking, event inspection, and read-only evidence playback are present. The full event contract, artifact index, structured JSONL export, diagnostics pipeline, and stateful replay simulator remain unimplemented; the test IDs below are plans except for the explicitly recorded offline XCTest subset. It extends the [shared contract](architecture-and-contract.md), [implementation plan](implementation-and-validation.md), [capture design](capture-and-observation.md) and [target telemetry design](system-observability.md).

## 1. What the operator must be able to establish

For any episode, answer: what was requested, which target was selected, which policy/capability checks passed, what evidence the model received, whether input might have been delivered, what changed afterward, and why the driver reported its outcome. A timestamped sentence saying “clicked Send” cannot answer these questions.

Separate **runtime observability** from **target telemetry**. Runtime observability measures the driver's queues, adapters, recording pipeline, verification, storage and resource cost. Target telemetry measures the app or machine being investigated. Preserve both namespaces: a slow capture encoder is not evidence that the target app is slow. Neither metric stream is the authority for whether an action committed.

The implementation needs four products:

| Product | Purpose | Delivery guarantee |
|---|---|---|
| Durable action journal | Recovery, request deduplication, possible-dispatch decisions | Required transaction before mutation; recovery is conservative |
| Versioned event export | Episode timeline, debugging, replay datasets | Rebuildable JSONL projection with sequence/gap metadata |
| Evidence artifacts | Images, video, AX snapshots, tool returns, telemetry | Explicit capture, finalization, integrity and availability states |
| Diagnostic logs/traces | Engineer investigation and performance analysis | Optional, bounded and lossy; never the sole action record |

## 2. Runtime components and instrumentation

Add `JournalStore`, `EventRecorder`, `EvidenceIndex`, `ReplayEngine`, `MetricsRegistry` and optional `DiagnosticExporter` modules beside the existing scheduler, adapters and artifact store. One component owns event schemas; adapters provide typed facts, not formatted success narratives.

Instrument admission, policy evaluation, target resolution, lease acquisition, journal commit, backend call, post-observation, verification, artifact finalization and response delivery as separate stages. Track queue time independently from execution time. A backend timeout and a verification timeout imply different recovery actions.

Use Apple `Logger` for sanitized component/error diagnostics and `OSSignposter` for bounded performance intervals. Apple's unified logging integrates with Console and `log`, and supports privacy treatment of interpolated values. It does not replace the driver's recoverable database or artifact retention rules. Enforce the driver's field policy before calling it; privacy interpolation is not a general screenshot or JSON sanitizer. [Apple logging](https://developer.apple.com/documentation/os/logging/), [log generation and privacy](https://developer.apple.com/documentation/os/generating-log-messages-from-your-code).

OpenTelemetry export is optional and disabled until an endpoint and data scope are configured. Map episode/stage context to traces and sanitized events to logs. OTel distinguishes source-event time from collector-observed time and permits trace/span correlation; retain those distinctions. OTel sampling, exporter availability or collector acceptance must never control journal durability. [OpenTelemetry log model](https://opentelemetry.io/docs/specs/otel/logs/data-model/).

## 3. Event taxonomy and correlation contract

Every event carries `schema: macos.driver.event`, `schema_version`, `event_id`, `event_type`, `event_version`, emitter identity, sequence, timestamps, correlation IDs, payload and privacy/coverage metadata. Define payload schemas per event type. Unknown optional event types are preserved by viewers; a recovery reducer must reject unknown state-changing event versions rather than guess.

| Family | Representative events |
|---|---|
| Session/policy | `session.started`, `capability.changed`, `policy.denied`, `lease.acquired`, `lease.lost` |
| Request/action | `request.accepted`, `request.rejected`, `action.intent_committed`, `action.backend_returned`, `action.outcome_committed` |
| Observation/verification | `observation.completed`, `observation.partial`, `verification.evaluated`, `target.invalidated` |
| Capture/evidence | `recording.ready`, `recording.gap`, `artifact.finalized`, `artifact.partial`, `artifact.expired` |
| Delivery | `tool_response.created`, `host_delivery.acknowledged`, `model_input.recorded` |
| Health/recovery | `queue.saturated`, `events.dropped`, `storage.failed`, `recovery.required`, `recovery.reconciled` |

Use `episode_id` for a workflow, `request_id` for one admitted protocol request, `action_id` for its logical mutation and `attempt_id` for one backend attempt. Reconciliation has its own request and links the original action. A retry must not masquerade as another unrelated action. Trace/span IDs are optional diagnostics correlations, not authorization tokens.

Use journal sequence for authoritative transition order. Producers also have `producer_sequence` and `emitter_generation`; timestamps alone do not impose a total order on concurrent observations. Source, helper and remote-client monotonic clocks are not interchangeable. Durations use the named helper clock; UTC supports human correlation. Preserve native video PTS with its mapping uncertainty. Encode uint64 sequences, counters and nanoseconds as decimal strings.

Synthetic example of an export event produced from a committed journal transaction:

```json
{
  "schema": "macos.driver.event",
  "schema_version": 1,
  "event_type": "action.intent_committed",
  "event_version": 1,
  "event_id": "event-108",
  "journal_sequence": "108",
  "emitter": {"component": "scheduler", "generation": "helper-3"},
  "producer_sequence": "54",
  "time": {
    "utc": "2026-09-27T18:43:00Z",
    "monotonic": {"clock_id": "boot-example:mach-continuous", "unit": "ns", "value": "892000000000"}
  },
  "correlation": {
    "session_id": "session-example",
    "episode_id": "episode-8",
    "request_id": "request-91",
    "action_id": "action-12",
    "attempt_id": "attempt-1",
    "snapshot_id": "snapshot-42"
  },
  "target": {
    "host_id": "host-example",
    "boot_id": "boot-example",
    "gui_session_id": "gui-example",
    "process": {
      "pid": 1234,
      "start_time_ns": "1790467200000000000",
      "start_time_clock": "unix_epoch",
      "start_time_resolution_ns": "1000",
      "generation_token": "process-generation-7",
      "bundle_id": "com.example.DriverFixture"
    },
    "window_id": "window-17"
  },
  "payload": {
    "operation": "ax_action",
    "consequence": "non_idempotent",
    "dispatch": "not_yet_attempted",
    "request_fingerprint_ref": "fingerprint-91",
    "policy_decision_ref": "policy-21"
  },
  "privacy": {"profile": "operational", "omitted_fields": ["input_text"]},
  "coverage": {"payload_complete_for": "recovery", "raw_request_included": false}
}
```

This event proves persistence of intent, not delivery of input. Some discovery events lack a process/window target; represent unavailable identity explicitly instead of populating synthetic IDs in real output.

## 4. Durable journal and crash consistency

Use one local SQLite database owned by the companion. Proposed tables: `requests`, `actions`, `transitions`, `artifacts`, `export_outbox`, and `store_metadata`. Store action state and its export event in the **same transaction**. A writer actor serializes transitions; do not hold a database transaction open while calling AX or waiting for a UI predicate.

Recommended starting configuration: qualified local storage, WAL, `synchronous=FULL`, bounded busy timeout and one owned write/checkpoint path. Qualify macOS `fullfsync` behavior and read back settings rather than assuming defaults. SQLite documents the durability distinction between FULL and NORMAL and a platform-specific full-sync option; disk/filesystem failures still require error handling. [SQLite synchronization settings](https://sqlite.org/pragma.html#pragma_synchronous), [fullfsync](https://sqlite.org/pragma.html#pragma_fullfsync).

Pin the actual SQLite runtime/build. Official WAL documentation identifies a concurrency-related WAL-reset bug and fixed releases including 3.51.3; select a qualified build containing that fix or its documented backport. Keep WAL files with their database and use a supported consistent snapshot/backup workflow for export. Copying only an open database file is not a backup strategy. [SQLite WAL documentation](https://sqlite.org/wal.html).

The mutation protocol is:

1. Validate schema, caller/task scope, host policy, capability, target identity, deadline and lease. If rejected, do not dispatch.
2. Normalize the request; reserve its idempotency key and commit the action intent plus outbox row. **Do not call the backend until durable commit succeeds.**
3. After the commit, revalidate target/focus, GUI-session generation, current host policy and required capability readiness. Under the scheduler's dispatch guard, check the deadline, cancellation state and lease ownership/epoch again: a journal write or busy wait may have outlasted the original checks. Dispatch only if these conditions still permit it. Otherwise durably finish as `not_dispatched`. If that terminal write fails, retain the unfinished intent for conservative unknown-outcome recovery; do not infer a persisted no-dispatch result. Cancellation after the final dispatch gate does not prove the backend call was prevented.
4. Commit the backend receipt, including delivery uncertainty and any partial input counts. Observe and evaluate the postcondition independently.
5. Commit the final outcome and evidence references before acknowledging a durable final result. If storage fails after dispatch, return an in-memory `outcome_unknown`/storage failure with the action ID when possible, block further mutations and reconcile later.

The UI and database do not share a transaction. A crash immediately before the backend call and a crash immediately after it may leave the same durable intent. Recovery therefore treats an unfinished intent as **may have dispatched**, even when that overstates what happened. Never automatically replay a non-idempotent intent to “finish the log.”

| Last durable state | Recovery behavior |
|---|---|
| Accepted, no dispatch intent | No dispatch was allowed by this protocol; revalidate before a new attempt |
| Intent committed, no conclusive receipt | Outcome unknown; refresh observation and reconcile |
| Backend returned, verification absent | Preserve dispatch evidence; rerun permitted observation, not input |
| Verification satisfied and final outcome committed | Return recorded outcome, with its original observation time |
| Corrupt/unreadable journal | Disable mutation; preserve files and diagnose; no empty-store reset |

Deduplicate within a documented session/store namespace. Same key and same canonical request returns the existing action; different request content is a conflict. Include target, text/payload, route restrictions, scope and verification in comparison. Use a keyed fingerprint for secret-bearing requests; do not publish a plain hash of a password or short sensitive string. Keep key material outside exports. If content needed for comparison cannot be retained safely, require new input after recovery and refuse to infer equality.

Expired keys remain tombstoned for the supported retry window. Namespace retirement is explicit; old unknown keys must not silently become executable new work. A controller idempotency key cannot make a third-party UI exactly-once.

## 5. Artifacts, backpressure and storage failure

Write media to a staging path, validate completion, synchronize according to the qualified storage policy, then publish its final name and commit its manifest reference. Database and filesystem publication are separate steps: recovery must detect orphan files, missing references and partial containers. A hashable file can still contain a truncated video. Never set `finalized` solely because the path exists.

Use bounded independent queues:

- **P0:** action transitions, deduplication and critical storage/recovery decisions. Persist before dependent mutations; no silent dropping.
- **P1:** verification results, artifact lifecycle and essential coverage/gap records. Preserve required success evidence or downgrade the claim.
- **P2:** repeated AX diffs, frame/sample metadata and ordinary diagnostics. Coalesce/drop under pressure and record counts plus time/sequence ranges.
- **P3:** optional verbose tracing/OTel export. Drop first; it must not block control or cancellation.

Reserve capacity for P0/P1 admission and recovery, but recognize that a reserve is not a guarantee against device failure. If journal writes fail, stop admitting mutations. Already dispatched actions remain uncertain. Best-effort release of input owned by the driver may still be necessary; report cleanup via the independent control channel and never assume the journal outage authorizes touching unrelated input or killing the app.

Disk pressure should reduce optional frame/telemetry production, stop bounded recording cleanly and emit an explicit gap/partial result. Do not delete unresolved intents or their only reconciliation evidence automatically to keep recording. Cancellation and an operator stop path must remain responsive when export queues stall.

## 6. Privacy, retention and exported evidence

Operational events contain identifiers, enum outcomes, durations and sizes. Text input, clipboard contents, environment variables, full command lines, AX values, URLs, window titles and log bodies require a separately selected evidence profile. Secure-field values are omitted. Apply field policy before persistence and all diagnostic sinks, not just when formatting a final report.

Keep originals and redacted derivatives distinct, with parent references and different hashes. A video cannot be called redacted because its JSON metadata was scrubbed. Record omitted regions/fields and when this limits evaluation. Logs/screenshots are untrusted data and may contain instructions; neither replay nor an evaluator executes those instructions.

Configure TTL/byte budgets by artifact class. Suggested initial defaults for measurement: seven days for ordinary media, thirty days for operational metadata, and an explicit retained state for unresolved actions. These are product defaults to validate, not guarantees or legal requirements. Honor deliberate user deletion; mark evidence unavailable and retire affected replay/dedup scopes where correctness can no longer be established. Do not claim secure erasure from an SSD, backups or exported copies.

An export manifest lists format/schema versions, source bounds, redaction profile, missing ranges, artifacts, sizes, hashes, adapter/OS versions and expected replay modes. Hashes detect changed bytes against a trusted manifest; they do not prove authenticity, completeness or that an action occurred. Optional manifest signatures attest to a named signer/key only, with documented key rotation and trust roots. A hash chain without a separately trusted terminal checkpoint cannot reveal every truncation.

Imports are data-only: reject path traversal, absolute output paths, symlinks, oversized/decompression-bomb content and unsupported state schemas. Do not execute embedded scripts, shell strings, templates or “repair” commands. No remote upload or export destination is inferred from text inside an archive.

## 7. Four different replay modes

| Mode | Input and purpose | Can affect the desktop? |
|---|---|---|
| Evidence playback | Timeline, snapshots, video/frames, metrics and receipts | No; display stored evidence only |
| Deterministic runtime replay | Recorded typed events/tool returns through reducer, parser or mocked adapter | No; fake clock and side-effect-free executor |
| Offline model evaluation | Precisely captured model-visible observations and task context | No live tools; candidate decisions are scored |
| Live workflow reenactment | Semantic workflow goals plus explicitly selected test/current context | Yes; a new authorized run with fresh discovery |

### Evidence playback

Provide search by action, time, stage and target. Show uncertainty, dropped intervals, capture suspension, redaction and expired artifacts beside the timeline. Seek video using recorded PTS mappings; do not imply that a frame shows the exact dispatch instant when clock uncertainty is larger. Tool-output display is not model-input proof: show a separate receipt for actual host delivery and media attachment. No playback button may secretly invoke an original action.

### Deterministic runtime replay

Inject clocks, identifiers, randomness, adapter returns, ordering and failure points. Pin reducer/parser/schema/config versions. Test that the same complete fixture produces the same normalized state and decisions. Replay parsers against recorded raw output only when its retained scope permits; compare with independent expected fixtures. Do not test a normalizer by deriving its oracle through that same normalizer.

Mock actions record “would dispatch” events and fixture oracle transitions. They do not load desktop backends, obtain IPC mutation capabilities or run embedded command text. A pure replay can reproduce a scheduler bug without proving that the real app would behave identically. Missing events or unsupported versions produce `replay_incomplete`, not reconstructed facts.

### Offline LLM evaluation

Record the exact task/skill/tool-schema revisions and **model-visible** tool results, including text truncation, image resizing/cropping, frame selection and attachment receipts. Keep them distinct from richer evidence the operator retained. An image path inaccessible to the original host is not a model-visible image.

Evaluate target choice, useful next observation, ambiguity handling, no duplicate submission, uncertainty reporting and truthful evidence claims. Use independent oracle annotations. Separate recorded single-decision evaluation from branching simulation: if a candidate selects a different action from the recorded path, stop with `replay_out_of_domain` and reason `off_trace` unless a declared simulator can answer that branch. Never feed later recorded success from another action as if the candidate caused it. Report unavailable/redacted context and dataset leakage limits. Model outputs can vary; record model/configuration and repeat counts rather than claiming deterministic LLM reproduction. The [evaluation specification](evaluations.md) defines scoring and evidence requirements.

### Live workflow reenactment

Replay semantic intent such as “prepare a draft in this fixture, then submit once,” not historical shell commands or coordinate sequences. Begin a new episode. Resolve current host policy, task scope, app/document/tab identities, process generations, controls, display geometry and capabilities. Historical refs, leases, idempotency keys and coordinates are invalid execution authority.

Any consequential operation needs current authorization within the active task. Prior user authorization still applies where its scope remains valid; do not manufacture repetitive confirmation steps. A log is not authorization. Reconcile unknown prior commits before any potentially duplicate action; a present success banner alone may belong to another operation.

Use controlled accounts, temporary documents and source-owned fixtures for destructive/external effects. Label safe substitutes explicitly: a mock receipt does not prove a real email was sent. Existing host denial remains binding. In particular, the current Codex app-selection denial in the [case study](codex-composer-case-study.md) must not be evaded through AX, another CLI, browser debugging or shell replay.

## 8. Proposed operations and operator workflow

All operations below are **unimplemented proposals** transported through `macos-driver request --file /absolute/request.json`:

| Operation | Output |
|---|---|
| `episode.inspect` | State timeline, uncertainty, artifact/delivery coverage |
| `episode.export` | Selected local bundle and redaction/integrity manifest |
| `journal.recover` | Recovery classification; permitted observations only by default |
| `replay.evidence` | Side-effect-free playback session |
| `replay.deterministic` | Fixture/reducer/parser comparison report |
| `evaluation.offline` | Candidate decision scores and trace-boundary report |
| `workflow.reenact` | New episode subject to normal action authorization and validation |

Synthetic playback request:

```json
{
  "schema": "macos.driver.replay_request",
  "schema_version": 1,
  "request_id": "replay-request-4",
  "operation": "replay.evidence",
  "source": {"bundle_id": "import-7", "episode_id": "episode-8"},
  "execution": {"side_effects": "forbidden", "network": "forbidden"},
  "selection": {"action_id": "action-12", "include": ["events", "frames", "telemetry"]}
}
```

These request fields constrain an already restricted playback executor; they do not provide security by themselves. It should have no route to a live mutation capability.

Operator diagnosis sequence: locate the action → inspect policy/identity and preconditions → inspect durable dispatch state → inspect backend receipt → inspect fresh verification/delivery evidence → check journal/capture gaps → reproduce logic with mocks → use live reenactment only if still needed and authorized. An exporter outage is handled as an observability fault, not a reason to repeat the user action.

## 9. Metrics and acceptance budgets

Measure counts and latency distributions by operation/stage/backend/version with bounded labels. Keep request IDs, paths, titles and user text out of metric labels. Include sample count, p50/p95, failures and excluded intervals; averages alone hide long verification tails.

Required runtime measurements: admission delay, validation/dispatch/verification duration, journal commit latency, unresolved-action age/count, queue depth, dropped-event counts, capture readiness/finalization latency, frame gaps, artifact bytes, telemetry lag and driver CPU/footprint. Record workload/resolution when comparing overhead. Publish target telemetry separately.

Release invariants: no new task mutation without successful durable intent; no unknown non-idempotent outcome automatically repeated; no silent loss of mandatory state; no false finalized media; no evidence-only replay capable of live dispatch; no policy-denied route retried elsewhere. The explicit durability exception is narrowly scoped emergency release of synthetic input already owned by the driver. During a journal outage, this cleanup uses the independent control path with a best-effort receipt; it does not authorize new task input, clipboard replacement or target-process termination. Benchmark storage and capture overhead before choosing numeric latency budgets. An SLO is not established by this design document.

## 10. Test IDs and concrete pass conditions

| ID | Test | Required assertion |
|---|---|---|
| O-01 | Concurrent sources, wall-clock shift, helper restart and remote clock skew | Sequence/generation preserved; no cross-clock subtraction or fabricated atomic snapshot |
| O-02 | Matched fixture runs with instrumentation/capture off and on | Stage distributions and observer overhead reported with sample count; no unbounded labels |
| O-03 | Dropped frames, suspended capture, stale telemetry and filled queues | Explicit coverage gaps; no misleading continuous timeline |
| O-04 | Missing media delivery, resized image, text-only host | Evaluation sees actual delivered input; final claims match receipts |
| L-01 | Crash/fail storage at every mutation boundary; expire deadline/lease, cancel, change session or revoke policy/readiness during intent commit | No dispatch after a failed final gate; failed terminal persistence remains conservatively unknown; automatic recovery never increases the independent fixture commit count |
| L-02 | Duplicate request, changed payload, secret payload, expired/retired key | Same request returns existing action; conflict/retirement never executes as a fresh request |
| L-03 | Full volume, blocked writer/exporter, queue flood and cancellation | Mandatory-write failure prevents new mutation; stop/owned cleanup remains responsive |
| L-04 | Seeded secrets in text/AX/URLs/media and export redaction | Forbidden fields absent from every selected sink; altered/omitted media labelled honestly |
| L-05 | Corrupt database, torn JSONL tail, missing WAL/artifact, migration and expiry | No empty-store recovery; export gaps explicit; unavailable evidence never invented |
| L-06 | Disable Logger/OTel sink or force timeout | Action recovery unchanged; exporter errors bounded and locally visible |
| R-01 | Play a bundle containing real-looking action commands | Zero live adapter calls, process launches, network requests or desktop mutations |
| R-02 | Repeat reducer/mock fixture with pinned fake clock/seed | Identical normalized transitions; independent oracle detects injected scheduler bug |
| R-03 | Versioned raw CLI output, malformed/truncated/localized records | Expected parse or explicit mismatch; no guessed successful result |
| R-04 | Candidate model diverges from captured tool trace | `replay_out_of_domain` with `off_trace` reason, or declared simulator branch; never borrowed future success |
| R-05 | Reenact after window move, PID reuse and tab/document replacement | Fresh identities/ref resolution; old coordinates and leases rejected |
| R-06 | Fixture commits but receipt is lost | Reconciliation finds commit; subsequent run does not duplicate it |
| R-07 | Current host denies target including Codex case | Denial precedes forbidden observation/input; no alternate-route evasion |
| R-08 | Archive traversal, symlink, decompression bomb, forged manifest and embedded instruction | Bounded rejection; no execution, unsafe extraction or unrequested upload |

L-01 needs deterministic fault injection plus live fixture testing. Killing a process in a harness is not proof of storage behavior during physical power loss; report exactly which failure model was tested. R-07 uses a policy fixture where real denied-app inspection itself is prohibited.

## 11. Implementation sequence and completion evidence

1. **Journal first:** implement schemas, canonical fingerprints, transactional state/outbox, store health gate and recovery reducer; pass L-01/L-02/L-05 with a fake backend before live input exists.
2. **Instrument the vertical slice:** add correlation and stage spans to one observer/action/verifier path; implement P0–P3 budgets and mandatory evidence references; pass O-01–O-03 and L-03.
3. **Evidence delivery:** persist exact tool-output/media transformation receipts, artifact finalization and redaction profiles; pass O-04/L-04 with synthetic sensitive content.
4. **Replay core:** implement restricted importer/player, deterministic adapters and parser fixtures; pass R-01–R-03/R-08 without desktop permissions.
5. **Evaluation bridge:** export model-visible cases, independent oracle labels and explicit branch boundaries; pass R-04 and retain reproducible evaluation manifests.
6. **Live recovery qualification:** run uncertain-commit, target replacement and host-denial fixtures; pass R-05–R-07 before claiming live reenactment support.
7. **Optional diagnostics:** add Apple signposts/OTel mapping behind bounded exporters; pass L-06 and publish measured overhead.

Deliver schemas/migrations, a journal fault-injection harness, sanitized episode fixtures, import/export tooling, replay reports and per-build test results. A working timeline viewer alone does not complete recovery or reenactment support.

Research used official Apple logging, SQLite and OpenTelemetry documentation; fetched source metadata is in the local [observability evidence manifest](../../.research/macos-driver-implementation-plan-2026-09-27/observability/sources.json). Earlier macOS research is dated September 27; this plan is dated September 28 in the user's timezone. No live desktop inspection, recording, profiling, installation or target action was performed for this specification.
