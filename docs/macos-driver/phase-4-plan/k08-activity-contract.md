# K08 Activity Monitor comparison (T36)

Status: adapter implemented; live comparison remains unqualified. This is an actual Activity Monitor UI / owned-process counter plausibility comparison. Synthetic reducer tests do not replace the reserved desktop campaign. This contract does not authorize execution in the daily session or release the retained recovery fence.

## Scope and supported configuration

Use the normal private `macos.driver.phase4_scope`, explicitly allow `environment`, reopen `A01-DEFER-activity_monitor_comparison`, and declare `reserved_session` with `disposable=true`, the collector's UID and a named environment. Add:

```json
"activity_monitor": {
  "locale": "en_US",
  "refresh_label": "Very Often (1 sec)",
  "filter": "Phase4Fixture"
}
```

This is a narrow, fail-closed English UI adapter. It requires the actual selected CPU/Memory control, selected one-second refresh menu item, search filter, ordered column headers, and unique PID/name row in the independent AX capture. The standard system Activity Monitor bundle/path is checked by the probe. Other locales, UI structures, hidden/unavailable refresh state, ambiguous cells, incomplete trees or missing permissions block qualification. No UI compatibility is inferred from compilation.

The caller must leave the selected Update Frequency menu entry accessible to the probe (open that submenu if necessary), while the process table remains accessible. If the OS cannot expose both, retain a blocked result; do not substitute a scope declaration for UI evidence. The collector never changes Activity Monitor settings, opens/closes its windows, or sends it any action.

## Checkpoint procedure

Use `python3 tools/qualify_macos_activity.py` with `--campaign <new-private-directory>`, `--scope-file`, `--driver-binary`, `--fixture-binary` and one `--phase` below. Binaries must match the current default Swift build. Each checkpoint builds/verifies that source-bound package; source, binary, host and scope changes require a new campaign.

1. **before:** create/launch an owned `Phase4Fixture`, observe it, retain bundle/PID/kernel start-time/generation identity, and return its PID. No other app is launched.
2. **Operator setup:** in the reserved environment, open Activity Monitor, filter `Phase4Fixture`, show PID and Process Name columns, select CPU, show `% CPU`, and choose `Very Often (1 sec)`. Leave unrelated processes/windows unchanged. Use a separate control channel to invoke checkpoints.
3. **idle:** collect three bracketed UI/counter samples during the owned 20-second idle workload.
4. **cpu_one:** repeat during one bounded CPU worker thread in the same fixture process.
5. **cpu_two:** repeat during two bounded CPU worker threads in that process. CPU percentages use one-core = 100%; they are never divided by host core count.
6. **Operator setup:** select Memory, retain PID and Process Name, and show the `Memory` column. Preserve the same filter and refresh settings.
7. **memory:** repeat during a touched 32 MiB allocation retained through the measurement interval.
8. **finished:** request structured process metrics with the original PID/bundle but deliberately wrong start identity. Require `TARGET_LOST`, retain the complete independent workload ledger, and confirm owned fixture/service cleanup. Activity Monitor remains untouched.

Checkpoint order is fixed. Exclusive intent files are written before resource creation and prohibit silently replaying an interrupted/failed stage. The owned journal is checked before any phase. Unknown outcomes preserve resources/fences; no automatic abandonment or state-directory bypass is provided. Workload threads finish after 20 seconds even if the collector exits. An incomplete campaign remains unqualified and requires explicit inspection of retained owned resources.

## Measurement and evidence rules

The fixture's separate phase ledger records mode, command, PID, worker index/count, allocation bytes, actual progress and monotonic start/end events. The main UI thread remains responsive. Each sample must fall after a two-second warmup and before every worker finishes. Require all worker events and a 19–25 second common workload interval; no mixed phases, missing workers or inferred completion.

The collector brackets each independent Activity Monitor capture and public `native.observe` with two `process` CLI samples. Each counter call must complete within 500 ms; sample midpoints must be 1–8 seconds apart. The UI witness must lie inside those calls. Process PID/bundle/start-time/generation is checked before/after the phase, and both Activity Monitor process generation and probe launch identity must remain stable. The public native observation must independently expose exactly one matching PID/name row.

CPU rate is `100 × Δ(user_ns + system_ns) / Δmonotonic_ns`. Counters must be cumulative nanoseconds since process start and may not reset. Three windows are required per workload. The predeclared plausibility tolerance is the greater of 30 percentage points or 50% of the larger independently timed CPU reading. Idle must remain at or below 30% in both sources; CPU workloads must reach at least 10% in both. A busy host, uncertain timestamps or an incompatible refresh cadence can block the campaign. These thresholds are qualification rules, not a claim of identical sampling windows or benchmark accuracy.

Memory reporting retains **driver RSS bytes** and **Activity Monitor's raw Memory value/unit** separately. The displayed Memory metric is not asserted to be RSS. No conversion from ambiguous UI MB/GB labels is invented. Resident, virtual, compressed and swap measurements are not substituted for each other. This adapter reports I/O, Energy Impact, compressed memory and swap as unavailable with explicit reasons; unavailable never means zero. Local I/O/network telemetry and matched observer-overhead measurements remain separate qualification work.

The read-only `macos-driver-activity-monitor-probe` bounds AX traversal to 4,000 nodes, depth 24 and five seconds with per-call messaging limits; oversized/incomplete output cannot pass. It calls no AX action/setter, event-posting, sampling, Quit or Force Quit operation. The driver public observation uses its normal 1,500-node/depth-24 bounds. Only owned synthetic fixture data is targeted; the reserved app filter is required to avoid unrelated rows.

## Import and release gate

Import a finished campaign with the normal environment runner, `--cases A01-DEFER-activity_monitor_comparison --activity-campaign <directory>`, and the same explicit scope and pinned binary arguments. Import performs validation/copying only. It does not launch workloads or operate Activity Monitor.

The reducer requires six variants: idle, one CPU worker, two CPU workers, touched memory, wrong-generation refusal, and honest unavailable/different metric semantics. It binds raw CLI arguments/results, public observation requests/results, independent UI records, workload events, cleanup and source/build/scope/host identity. Every consumed artifact must be hash-bound to the final report; the derived summary is recomputed by the gate. Missing evidence cannot be replaced by a manual pass statement.

Live table/menu compatibility, actual metric agreement, permitted AX access and reserved OS/device behavior remain unqualified until the complete campaign passes. This implementation does not complete K08, the overhead benchmark or the OS/device matrix.
