# K08 observer overhead / latency benchmark (O03)

Status: adapter implemented for the named **CLI AX polling + scoped recording** route; live measurement remains unqualified. It measures repeated matched capture/AX-off and on trials, not a single smoke-run duration. No benchmark has been run in the daily session under this continuation. The retained fence remains unchanged.

## Exact measurement scope

Resource comparisons cover public `observe` CLI AX polling and app/window-scoped `record` CLI capture. These use separate command processes. They do **not** measure the persistent `native.observe` notification worker's resource overhead. A native observer is used only for a separately timed post-window `native.action` press probe; its service is explicitly closed before each resource window. Native press latency is reported as **post-window latency**, not action latency while recording is active. Persistent-observer resource cost and under-recording action latency need additional benchmark routes before either may be claimed qualified.

Costs remain separate:

- Target CPU is the delta of identity-checked cumulative user/system nanoseconds; one CPU core is 100%. Target RSS is the maximum of the two bracket samples, not an asserted continuous peak.
- Observer CPU and peak RSS are Darwin waited-command accounting for the five AX polling invocations.
- Capture CPU and peak RSS are accounting for the recording command, including encoder work in that process. OS encoder services, hardware encoding and WindowServer work are **unattributed**, not assigned to the target and not reported as zero.
- Sampler/wrapper CPU includes the host/target telemetry commands and isolated accounting wrapper processes. Collector CPU is separately measured over the pretrial noise check and measurement window.
- Command peak RSS is the maximum single observed command high-water mark, not simultaneous aggregate memory. Collector/OS-wide memory attribution is not inferred.
- Storage is retained MP4 bytes, not physical disk I/O or write amplification. Observation latency includes CLI startup and response handling. Recording finalization is measured from the stop/remove request through recording completion and stream stop, excluding subsequent decoding/hash validation.

These limits are included in the summary and prevent interpreting component measurements as complete host attribution.

## Predeclared reserved scope

Use the private normal `macos.driver.phase4_scope`, authorize `environment`, reopen `A01-DEFER-observer_overhead_latency`, and supply a disposable `reserved_session` with the collector UID and environment identifier. Add `observer_benchmark` with exactly:

- `route`: `cli_ax_polling_scoped_recording`.
- `repetitions`: integer 3–5.
- `limits`: all keys below, with positive finite numbers chosen **before** collection. No implicit release thresholds or post-run calibration is allowed.

| Limit | Unit / rule |
|---|---|
| `host_busy_percent` | Maximum whole-window host CPU utilization percent, maximum 100; includes observer/encoder load |
| `host_quiet_percent` | Pretrial host CPU utilization percent, maximum 100 |
| `noise_drift_percent` | Maximum absolute baseline/on pretrial noise difference, percentage points, maximum 100 |
| `target_cpu_delta_pp` | Maximum on-minus-matched-off target CPU increase, core-percentage points |
| `target_rss_delta_bytes` | Maximum on-minus-matched-off bracket RSS increase, bytes |
| `observer_cpu_seconds` | Maximum summed AX polling child CPU per trial |
| `capture_cpu_seconds` | Maximum recording child CPU per trial |
| `sampler_cpu_seconds` | Maximum sampler plus accounting-wrapper CPU per trial |
| `collector_cpu_seconds` | Maximum collector CPU over the defined interval |
| `command_peak_rss_bytes` | Maximum AX/recording command high-water RSS |
| `storage_bytes` | Maximum retained MP4 bytes per trial |
| `observation_p95_ms` | Nearest-rank p95 of all polling call durations |
| `action_p95_ms` | Nearest-rank p95 of post-window native press durations |
| `finalization_p95_ms` | Nearest-rank p95 of actual recording finalization intervals |

Scope validity/hash is rechecked before each trial. Changing limits, scope, build or source tree requires a new campaign; all failed/incomplete trials remain retained. A scope that expires midway stops further trials. The collector does not abandon actions or bypass recovery admission.

## Collection procedure

Run `python3 tools/qualify_macos_overhead.py --campaign <new-private-directory> --scope-file <scope> --driver-binary <built-driver> --fixture-binary <built-fixture>` only in an explicitly authorized reserved environment. The CLI checks/builds pinned current sources before collecting. Real AX and Screen Recording permissions, an idle desktop, `ffprobe`, and `ffmpeg` must be available. It never grants permissions or changes power settings.

For each idle and one-CPU-thread workload, perform 3–5 repetitions of all four assigned modes: `off`, `ax`, `capture`, `ax_capture`. The deterministic order rotates each repetition to reduce a fixed order effect. Every trial uses a new identical owned fixture process; process identity is checked within each trial. Three repetitions produce 24 trials, about 12 minutes of bounded workload time plus setup/decoding. Do not select only favorable trials or relabel failed trials as warmups.

Each trial:

1. Write an exclusive intent, launch only the owned fixture, establish its identity and close the setup native observer service.
2. Capture one second of host CPU noise. Refuse if it exceeds the predeclared limit. Begin the independent 30-second fixture workload and wait two seconds.
3. Bracket a ten-second resource window with process counters and cumulative host CPU ticks. Reject whole-window host load above the declared limit; host counters must not reset. Off runs no polling or recording. AX modes perform five observations at two-second offsets; capture modes record six seconds of the owned window. Combined mode runs the two command types concurrently.
4. Require each counter call to finish within 500 ms, total bracket midpoint interval 9–13 seconds, observation start jitter at most 500 ms, all observer/capture commands completed by the window end, and a 10–11 second actual resource window. A missed deadline is a retained failure, not omitted from distributions.
5. After the window, make a fresh native observation and one Apply press. Require the immutable receipt to say completed/dispatched, one emitted unit and exactly one independently recorded Apply effect within its measured call window.
6. Wait for independent workload completion, preserve oracle/receipts, confirm owned service/fixture cleanup, then independently decode each entire MP4. Decoder work is outside the resource, action and workload measurement windows.

Fixture events bind mode, command, PID, worker identity/count, progress and monotonic times. Require a 29–35 second workload, nominal thermal state and Low Power Mode off at its start/end. Hardware model, memory, CPU count and OS build must remain identical; recording topology and dimensions must match across capture trials. No thermal change between sampled boundaries is claimed detectable. Window-scoped capture never widens to the desktop or enables audio.

## Evidence reduction and release gate

Every trial retains raw isolated command outputs/accounting, exact CLI arguments, native action requests/results, workload and Apply events, timing boundaries, cleanup and media/decoder artifacts. Recording receipts now include optional `recording_ready_uptime_ns`, `finalization_started_uptime_ns` and `finalization_finished_uptime_ns`; unavailable timestamps are omitted, never fabricated as zero.

The reducer requires the entire ordered matrix, exact mode-specific sample counts and capture presence, stable target identity, monotonically valid counters, complete AX results, recording target/hash/readiness/finalization, complete oracle events, exactly one native mutation and successful cleanup. It recomputes group min/median/p95/max, signed per-repetition baseline deltas and latency distributions. Negative overhead deltas are retained, not clamped into invented savings. It rejects noisy pairs and every violated predeclared resource or latency limit. No statistical confidence or universal performance promise is inferred from this small qualification sample.

Import with the normal environment runner and `--cases A01-DEFER-observer_overhead_latency --overhead-campaign <root>`, using the same scope and pinned binaries. Import requires the same hardware fingerprint, sources/build/scope, all hash-bound artifacts and an exactly recomputed summary. It starts no workload or capture. The six gate variants are matched idle, matched active, role costs, latency distributions, noise/identity, and capture finalization.

Live release limits, actual capture/AX interoperability and measured performance remain unqualified until a reserved campaign passes. OS/device coverage remains separate. Additional persistent-native-observer and under-capture action benchmarks are future work, not implied by this route's result.
