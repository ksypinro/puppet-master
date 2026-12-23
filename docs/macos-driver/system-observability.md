# System observability for macOS-driver

Research date: 2026-09-27. This is an implementation design, not an installed or tested `macos-driver` implementation. Commands beginning with `macos-driver` below are a proposed interface. Findings distinguish Apple documentation, installed manuals/SDK headers, source inspection, and engineering recommendations.

## 1. The capability to build

The driver should let an LLM correlate what a person sees with what the operating system is doing. A screenshot can show a spinning progress indicator; telemetry can show whether its owning process is computing, waiting, growing in memory, performing I/O, or no longer running. Neither alone establishes the cause of the delay.

Provide three connected observation surfaces:

1. **Visual evidence:** open Activity Monitor when its actual UI is useful; capture its selected tab, process filter, sort column, refresh state, AX values and screenshot. This uses the same desktop control backend as any other application.
2. **Structured telemetry:** collect small, bounded, timestamped system and process measurements without needing Activity Monitor to be open or frontmost.
3. **Diagnostic artifacts:** when the task warrants investigation, collect a narrowly scoped process sample, bounded log excerpt, file/socket inventory or optional trace. Return the artifact and collection metadata separately from normal screen observations.

An Activity Monitor screenshot is evidence of the application's displayed values. A driver-native metric is evidence from its named backend. Do not silently relabel either as the other, or promise an exact reproduction of every Activity Monitor column.

Apple describes CPU, memory, energy, disk and network as separate Activity Monitor views. Its diagnostics menu is another capability, with process sampling and broader reports. [CPU](https://support.apple.com/en-euro/guide/activity-monitor/actmntr43452/10.14/mac/26), [memory](https://support.apple.com/en-euro/guide/activity-monitor/actmntr1004/10.14/mac/26), [energy](https://support.apple.com/guide/activity-monitor/view-energy-consumption-actmntr43697/10.14/mac/26), [diagnostics](https://support.apple.com/guide/activity-monitor/run-system-diagnostics-actmntr2225/mac).

## 2. What “internals” means

| Layer | Examples | Initial driver support |
|---|---|---|
| Machine state | CPU utilization, VM counters, swap, interface traffic, disk throughput, battery, thermal state | Bounded read-only snapshots and intervals |
| Process state | PID, start identity, parent, owner class, CPU time, footprint, RSS, threads, disk counters | Targeted queries and limited top-process lists |
| App association | Bundle identifier, app PID, observed windows, related processes | Evidence-backed mapping with an explicit grouping method |
| Runtime diagnostics | Call-stack sampling, log messages, open files, socket endpoints, traces | Separate task-scoped diagnostic operations |
| In-process code state | Local variables, registers, breakpoints, arbitrary expression evaluation, memory writers | Delegate to a debugger workflow; no general availability promise |
| Kernel/private hardware state | Undocumented SMC sensors, GPU/ANE counters, protected process details | Optional qualified adapters; unsupported remains unsupported |

“Observe Activity Monitor” does not authorize terminating a process, changing its priority, unloading a service, deleting caches, changing network settings or disabling operating-system protections. Diagnostic collection should inherit the already authorized task scope; do not repeatedly request approval for ordinary reads. A request to observe alone should never cause an automatic corrective mutation.

The core telemetry runtime should be a shipped native component or a tightly bounded CLI adapter. It must not require a full Xcode installation at runtime. Xcode, Instruments and debugger dependencies belong to optional developer diagnostics.

## 3. Backend selection and honest compatibility labels

Use a hierarchy of **documented framework operation → qualified system utility → explicitly classified compatibility interface**. Do not treat the presence of a symbol in an SDK as proof of a stable public contract.

The installed SDK's `libproc.h` and Apple's published XNU version both describe their process-information interfaces as private and subject to change. This includes the header containing `proc_pidinfo`, `proc_pid_rusage` and related functions. They are useful, widely used interfaces, but a “public APIs only” product promise cannot quietly include them. [Apple libproc header](https://github.com/apple-oss-distributions/xnu/blob/f6217f891ac0bb64f3d375211650a4c1ff8ca1ea/libsyscall/wrappers/libproc/libproc.h).

Recommended support labels:

- `documented_framework`: a documented Foundation, Dispatch, IOKit or other framework operation, with deployment availability checked per symbol.
- `documented_system_cli`: a command whose specific options and output have been qualified for the host OS build.
- `sdk_exposed_compatibility`: an exported interface with limited documentation or explicit private-interface warnings, such as this libproc family.
- `undocumented_compatibility`: an undocumented symbol, registry key or hardware-specific decoding rule.
- `visual_observation`: a value read from the actual application UI, with screenshot/AX provenance.

A strict documented mode can use system utilities for process inspection and documented frameworks for appropriate host state. A richer local mode may enable the qualified libproc adapter. Both modes expose which fields they could obtain. Neither requires switching off SIP. A utility may internally use interfaces unavailable to the driver; wrapping its supported CLI is a separate compatibility decision from linking to those internals.

### Candidate data sources

| Information | Primary candidate | Alternatives and caveats |
|---|---|---|
| Running GUI applications | `NSWorkspace.runningApplications` / `NSRunningApplication` | Covers GUI app objects, not a complete operating-system process list |
| Host CPU counters | Mach `host_statistics(HOST_CPU_LOAD_INFO)`; optional `host_processor_info` | Derive interval utilization from counters; check return counts and handle counter width |
| Installed physical memory, logical CPU count, thermal state | Appropriate `ProcessInfo` properties; narrowly selected read-only `sysctl` keys | Record each property's actual meaning; do not equate logical CPU count to equal performance capacity |
| VM categories and paging counters | `host_statistics64(HOST_VM_INFO64)` and runtime page size | `vm_stat` fallback; keep categories separate rather than inventing a RAM-pressure formula |
| Memory pressure changes | `DispatchSource.makeMemoryPressureSource` | Event stream with a last-observed state, not an automatic numeric recreation of Activity Monitor's graph |
| Process identity/basic metadata | Qualified `proc_pidinfo(PROC_PIDTBSDINFO)` | `ps` fallback has format and timestamp precision limits |
| Per-process CPU/memory/disk | Qualified `proc_pid_rusage` flavor; selected `proc_pidinfo` flavors | Bounded `top`/`ps` fallback; scope, permissions and units vary |
| Own-task details | Appropriate `task_info` flavor on own task port | Reading another task requires an obtainable port and flavor-specific authority; do not add `task_for_pid` as a routine prerequisite |
| Interface byte/packet counters | Qualified `getifaddrs`/route statistics adapter | `netstat` or other bounded system utility; preserve physical/virtual/loopback scope |
| Per-process network counters | Qualified `nettop` logging adapter | Not a general public per-process network framework; flows and attribution can be incomplete |
| Disk device throughput | Qualified `iostat`; optional IOKit storage statistics | Device-level figures differ from process logical/disk accounting |
| Battery and power-source state | IOKit power-source APIs; bounded `pmset` read adapter | Battery estimate availability varies; no battery is not an error |
| Hardware energy estimates | Optional bounded `powermetrics` adapter | Privileged collection may be required; samplers vary by hardware; estimated power is not Energy Impact |

Apple documents host statistics, a memory-pressure change source, and the system thermal state. Their precise output is preferable to presenting an inferred “health score” as an operating-system measurement. [Host statistics](https://developer.apple.com/documentation/kernel/1502546-host_statistics), [memory-pressure source](https://developer.apple.com/documentation/dispatch/dispatchsource/makememorypressuresource%28eventmask%3Aqueue%3A%29), [thermal state](https://developer.apple.com/documentation/foundation/processinfo/thermalstate-swift.property).

## 4. Metric semantics that must survive the adapter

### CPU

Expose at least two distinct percentage conventions:

```text
process_cpu_core_percent = 100 × Δ(process_user_ns + process_system_ns) / Δelapsed_ns
system_cpu_busy_percent = 100 × Δ(non_idle_ticks) / Δ(all_cpu_ticks)
```

The first treats one fully occupied logical CPU as 100%. A multithreaded process can exceed 100%. The second describes the fraction of the observed system CPU tick budget that is busy and normally lies between 0 and 100. An optional process capacity percentage divides core-percent by the recorded logical CPU count; call it a normalization convention, not a measurement of equal computing power across efficiency/performance cores.

Never add system-normalized percentages to core percentages. Preserve user/system/nice categories when the source exposes them and document how `busy` is derived. Load average is another quantity, not a percentage or a direct count of occupied cores. A large virtual CPU count also does not imply that a guest receives equivalent physical capacity.

For cumulative process CPU time, record the source's unit before conversion. The inspected osquery macOS implementation converts `proc_pid_rusage` time fields using `mach_timebase_info`; this is a concrete warning against treating all uint64 CPU-time fields as already being nanoseconds. Different structures/backends require separately verified conversions. Use overflow-safe integer conversion and keep the raw unit in provenance. [osquery macOS implementation](https://github.com/osquery/osquery/blob/d89a164d377ab72baa530257a54be14136d401bb/osquery/tables/system/darwin/processes.cpp#L461).

The first sample is a baseline. The local `top(1)` manual explicitly says the first logging-mode `%CPU` sample is invalid. Return `unavailable` / `baseline_required`, not zero. A `ps` percentage has its own averaging semantics; do not mix it into a freshly measured interval without preserving those semantics. [Local top manual](../../.research/macos-driver-design-2026-09-27/telemetry/top.man.txt), [local ps manual](../../.research/macos-driver-design-2026-09-27/telemetry/ps.man.txt).

### Memory

Separate these quantities in both the schema and the LLM explanation:

- `resident_bytes`: the source's resident-set measure.
- `physical_footprint_bytes`: the memory accounting footprint attributed to the process, when available.
- `virtual_bytes`: virtual address-space size, which is not current physical RAM consumption.
- `compressed_bytes`: only when a specific backend actually supplies this field with known semantics.
- Host VM page categories, swap-space usage and page-in/page-out or swap-in/swap-out counters.

RSS and physical footprint are not interchangeable fallback values. If footprint is unavailable but RSS is present, preserve both field identities and availability. Do not add all process RSS values to claim physical memory used: shared mappings and accounting categories make that misleading. Page counters must be multiplied by the runtime page size; do not hardcode 4 KiB on Apple silicon.

Apple describes memory pressure as combining factors including free memory, swap rate, wired memory and cached files. It is not simply `used_ram / installed_ram`. Its memory view also distinguishes compressed, wired, cached and swap categories. [Apple memory view](https://support.apple.com/en-euro/guide/activity-monitor/actmntr1004/10.14/mac/26).

The public Dispatch source supplies pressure-change events. Until an event or independently qualified initial query exists, use `initial_state_unknown`; a newly created watcher must not assume normal pressure. Preserve the event timestamp and its age. If a compatibility adapter reads `kern.memorystatus_vm_pressure_level`, identify that exact source and qualification. A failed read must not become “normal.”

**Do not expose arbitrary `memory_pressure` arguments through a read-only route.** The installed manual documents options that allocate memory or simulate pressure. If a particular OS offers a diagnostic query mode, it needs a separately reviewed allowlist and parser fixture. Prefer VM statistics and the event API for the initial release. [Local memory_pressure manual](../../.research/macos-driver-design-2026-09-27/telemetry/memory_pressure.man.txt).

### Disk and network

Keep cumulative counters separate from rates. For a valid same-identity counter pair:

```text
bytes_per_second = (counter_end_bytes − counter_start_bytes) / interval_seconds
```

Record whether the data is process I/O, a storage device, a filesystem, a network flow or an interface. Cached writes, deferred I/O and filesystem/storage layers mean process disk counters need not sum exactly to physical-device transfers. A process's logical writes are not the same metric as storage bytes written.

For networking, physical, VPN/tunnel and loopback interfaces may observe overlapping traffic. Preserve per-interface scope and selection policy; never sum every interface to claim internet usage. `nettop` process summaries are useful but may lose already-closed flows, differ by protocol/mode or omit unavailable data. Proxy/helper/XPC processes may own traffic on behalf of a GUI app. A listening socket proves neither recent traffic nor an established remote connection.

Apple's network view distinguishes totals and throughput; its disk view distinguishes access counts and transferred amounts. Preserve those distinctions. [Network view](https://support.apple.com/en-euro/guide/activity-monitor/actmntr1006/10.14/mac/26), [disk view](https://support.apple.com/en-euro/guide/activity-monitor/actmntr1005/10.14/mac/26).

### Energy, temperature and GPU

Activity Monitor Energy Impact is a relative score. It is not watts, joules or CPU utilization. The current macOS 26 guide describes a 12-hour power column; older archived developer material discusses an 8-hour average. Keep the OS/UI version with any observed column rather than copying historical terminology. [Apple macOS 26 energy view](https://support.apple.com/guide/activity-monitor/view-energy-consumption-actmntr43697/10.14/mac/26), [archived energy guide](https://developer.apple.com/library/archive/documentation/Performance/Conceptual/power_efficiency_guidelines_osx/MonitoringEnergyUsage.html).

`powermetrics` may report estimated subsystem power, wakeups and other measurements depending on available samplers. The installed manual warns that estimated average power can be inaccurate and should not be used for comparisons between devices. Name the sampler, hardware, interval, source unit and estimate quality. Do not manufacture a per-process watt value from CPU percentage. [Local powermetrics manual](../../.research/macos-driver-design-2026-09-27/telemetry/powermetrics.man.txt).

System thermal state is a category, not degrees Celsius. Hardware temperatures require a separate qualified sensor backend. Sensor names must not promise an individual core's temperature without evidence. GPU/ANE utilization and power are optional per-machine capabilities, not requirements for general UI control.

## 5. Stable structured telemetry contract

All telemetry belongs to the same observation timeline as screenshots, AX snapshots, video and actions. The driver should report when each source was sampled; collecting multiple sources is not an atomic global snapshot.

Required envelope fields:

| Field | Contract |
|---|---|
| `schema`, `schema_version` | Versioned payload name and integer version |
| `session_id`, `host_id`, `boot_id`, `gui_session_id` | Correlation identifiers; unavailable GUI identity is explicit in shell-only contexts |
| `observation_id` | Unique observation reference |
| `sample_started`, `sample_finished` | UTC plus monotonic timestamp, unit and clock identifier |
| `process` | PID and verified start identity; bundle ID nullable with availability metadata |
| `metrics` | Requested metric objects, including explicit unavailable entries |
| `coverage` | Requested scope, returned count, truncation, denied count, expired targets and filtering |
| `collector` | Backend version, OS/build, architecture, support class, collection duration |
| `artifacts` | Optional local artifact references, format, size, hash and retention policy |

Every metric requires `value`, `unit`, `kind`, `status`, `quality`, `source`, `time_basis` and, where appropriate, `interval`. Examples of kinds: `gauge`, `counter`, `rate`, `category`. Examples of quality: `measured`, `derived`, `estimated`, `visual`. A value with no established interpretation is unavailable, not “best effort zero.”

Proposed status vocabulary: `ok`, `unavailable`, `stale`, `partial`. Reason codes include `baseline_required`, `permission_denied`, `unsupported_os`, `unsupported_hardware`, `unsupported_backend`, `backend_missing`, `target_exited`, `identity_unverified`, `counter_reset`, `sleep_boundary`, `parser_mismatch`, `timed_out`, `redacted`, `initial_state_unknown` and `not_requested`.

Serialize 64-bit integers, especially nanosecond timestamps and counters, as decimal strings. Generic JSON clients implemented in JavaScript otherwise lose precision above `2^53 − 1`. Percentages and bounded rates may be finite JSON numbers. Never emit NaN or Infinity.

Illustrative synthetic payload; all process identifiers and values below are invented:

```json
{
  "schema": "macos.driver.telemetry",
  "schema_version": 1,
  "session_id": "session-example",
  "host_id": "host-example",
  "boot_id": "boot-example",
  "gui_session_id": "gui-example",
  "observation_id": "telemetry-42",
  "sample_started": {
    "utc": "2026-09-27T12:00:00Z",
    "monotonic": {"value": "890000000000", "unit": "ns", "clock_id": "boot-example:mach-continuous"}
  },
  "sample_finished": {
    "utc": "2026-09-27T12:00:02Z",
    "monotonic": {"value": "892000000000", "unit": "ns", "clock_id": "boot-example:mach-continuous"}
  },
  "process": {
    "pid": 4242,
    "start_time_ns": "1780000000123456000",
    "start_time_clock": "unix_epoch",
    "start_time_resolution_ns": "1000",
    "generation_token": "process-generation-7",
    "identity_status": "verified",
    "bundle_id": "example.test.app",
    "bundle_id_status": "available"
  },
  "metrics": {
    "cpu_core_percent": {
      "value": 150.0,
      "unit": "percent_of_one_logical_cpu",
      "kind": "rate",
      "status": "ok",
      "quality": "derived",
      "source": {
        "backend": "native_proc",
        "api": "proc_pid_rusage",
        "flavor": "RUSAGE_INFO_V2",
        "support": "sdk_exposed_compatibility",
        "raw_time_unit": "mach_absolute_ticks"
      },
      "time_basis": "same_process_counter_delta",
      "interval": {"duration_ns": "2000000000", "sleep_detected": false}
    },
    "physical_footprint_bytes": {
      "value": "104857600",
      "unit": "bytes",
      "kind": "gauge",
      "status": "ok",
      "quality": "measured",
      "source": {"backend": "native_proc", "field": "ri_phys_footprint"},
      "time_basis": "instant_at_sample_finish"
    },
    "energy_impact": {
      "value": null,
      "unit": "activity_monitor_relative_score",
      "kind": "gauge",
      "status": "unavailable",
      "quality": null,
      "reason": "unsupported_backend",
      "source": {"backend": "native_proc"},
      "time_basis": "unavailable"
    }
  },
  "coverage": {"scope": "target_process", "returned_count": 1, "truncated": false},
  "collector": {"backend_version": "proposal", "collection_duration_ns": "2000000000"},
  "artifacts": []
}
```

Unknown observation enum values must remain forward-compatible. The implementation schema should define the complete vocabulary centrally rather than allowing each adapter to invent it. Process-generation tokens follow the [shared architecture contract](architecture-and-contract.md); each telemetry sample revalidates the underlying identity before the token is reused.

### Process identity and races

Use `(host_id, boot_id, pid, start_identity)` for correlation. A PID alone is reusable. For BSD start timestamps, retain seconds/microseconds and their actual precision; formatting them as nanoseconds does not create nanosecond precision. If a Mach process-start counter is also available, retain its clock and raw value separately.

Read identity before collecting target metrics and revalidate after the sample. If the process exited or the start identity changed, do not join the two samples or retry against the new occupant of the PID. Enumeration races are normal; preserve `target_exited` rather than failing the entire machine snapshot. An adapter that only supplies start time rounded to whole seconds is a degraded identity source and must say so.

Map bundle IDs to process sets with an explicit `grouping_method`: `main_app_only`, `parent_tree`, `observed_association`, or an independently qualified coalition/responsibility backend. Parent/child relationships alone do not capture all app work performed by XPC services. Do not use process display names as identities or claim that an app's helper set is complete when it is inferred.

### Delta, reset and sleep rules

1. Compare counters only for the same identity, source, scope, unit and counter epoch.
2. Retain both endpoint timestamps and actual elapsed duration; do not assume a nominal one-second timer fired on time.
3. A missing endpoint produces an unavailable rate.
4. A decrease is a reset unless a known fixed-width wrap can be proven plausible. Do not blindly apply unsigned subtraction to every counter.
5. A reboot, process replacement, interface recreation or collector epoch change discards the baseline.
6. Mark sleep/wake boundaries. Use one named monotonic clock for elapsed correlation; record whether it includes sleep. Reset rate baselines after resume rather than comparing a sleeping interval with an active one.
7. Keep a stale last-known value separate from a newly sampled value. No silent carry-forward after a timeout.

## 6. CLI adapter qualification

These are existing tools to wrap, not instructions to run them during research. The driver should spawn executable paths with argument arrays; it should never build a shell command from process names, window titles, log strings or model-supplied text.

| Tool | Useful operation | Adapter requirements |
|---|---|---|
| `ps` | Selected process columns | Explicit columns; process name rather than full arguments by default; locale and timestamp parsing fixtures |
| `top` | Small bounded logging samples, selected columns/PID | Discard baseline `%CPU`; cap processes/sample count; avoid expensive memory-map traversal by default |
| `vm_stat` | Host VM categories and counters | Parse advertised page size; distinguish initial totals from repeated delta output |
| `iostat` | Bounded device throughput | Initial average may cover uptime; subsequent interval samples differ; keep disk identity and units |
| `nettop` | Bounded per-process summary | Numeric addresses/no DNS, process summary, exact column selection, finite sample count; CSV/raw parser fixtures |
| `lsof` | Target open files/sockets | PID-scoped, machine field output where qualified, numeric identity options, timeout and size cap; handles are not proof of reads/writes |
| `log` | Bounded relevant logs | Read-only `show`/finite stream, narrow predicate, time window, output cap; retain redaction |
| `sample` | Short targeted call-stack report | Diagnostic tier, exact process identity, finite duration, controlled output path, overhead disclosure |
| `spindump` | Deeper hang analysis | Privilege/support probe and task scope; no always-on default |
| `fs_usage` | File/system-call tracing | Elevated/sensitive diagnostics where supported; finite duration/filter; output includes paths |
| `powermetrics` | Power/wakeup/hardware sampling | Finite count; sampler discovery; supported format parser; explicit privilege path |
| `memory_pressure` | Primarily pressure generation/simulation | Excluded from general read-only execution; any query mode requires separate qualification |

`nettop` has distinct `-l` and `-L` logging forms, `-P` process summaries, `-n` disabling name resolution and column options. The `powermetrics` manual describes plist output as NUL-separated; a parser that treats the entire stream as one ordinary plist will be wrong. `lsof` field output can be preferable to screen-table parsing. These details belong in adapter fixtures and must be checked against the installed OS. [Local nettop manual](../../.research/macos-driver-design-2026-09-27/telemetry/nettop.man.txt), [local powermetrics manual](../../.research/macos-driver-design-2026-09-27/telemetry/powermetrics.man.txt), [local lsof manual](../../.research/macos-driver-design-2026-09-27/telemetry/lsof.man.txt).

Do not expose `log erase`, persistent logging reconfiguration, pressure generation or process-control commands through a read-only telemetry namespace. “The binary is allowed” is insufficient; the operation and argument grammar must be allowed.

Parser failures should produce `parser_mismatch` with a bounded sanitized excerpt and backend fingerprint. Do not fall back to asking the LLM to infer table columns and then represent the result as verified structured telemetry.

## 7. Diagnostic tiers and privilege separation

| Tier | Scope | Typical trigger | Default behavior |
|---|---|---|---|
| 0 | Capability/availability checks | Session startup | Check supported collectors without sweeping user data or launching profilers |
| 1 | Small host and target metrics | UI operation is slow; user asks about system activity | Read-only bounded collection under the user session |
| 2 | Target logs, files/sockets, process sample | Authorized diagnosis needs evidence beyond counters | Narrow target/time window, artifact limits and explicit overhead metadata |
| 3 | Privileged tracing, broad diagnostics, hardware samples | Task specifically requires this capability | Separate narrow helper and authorization state; actionable unavailable result if absent |
| 4 | Debugger attachment and in-process examination | User requests source/runtime debugging | Route to a debugger skill; preserve target and permission constraints |

Do not assume `sudo` fixes protected task access, sandbox limits, SIP restrictions or missing entitlements. Do not acquire a task port simply to produce a process list. Capability should be determined per collector and per target; availability for an own process says little about protected system processes.

`sample` is not a passive file read: the installed manual says it suspends the process at sampling intervals and records thread stacks. It can change timing-sensitive behavior. `spindump`, file tracing and broad diagnostic archives can also have substantial collection cost or data scope. [Local sample manual](../../.research/macos-driver-design-2026-09-27/telemetry/sample.man.txt), [local spindump manual](../../.research/macos-driver-design-2026-09-27/telemetry/spindump.man.txt), [local fs_usage manual](../../.research/macos-driver-design-2026-09-27/telemetry/fs_usage.man.txt).

For code variables, register state, breakpoints and memory writers, hand off the process identity, app path, reproduction steps, timestamps and artifact references to a debugger workflow. The repository's [LLDB code-state debugger skill](../../skills/lldb-code-state-debugger/SKILL.md) is the relevant companion; deployment must resolve its installed skill path. UI control should remain usable when LLDB or symbols are absent.

## 8. Third-party source findings

These are source-reviewed candidates, not live-tested dependencies. Exact commits and retrieved file lists are in the evidence manifest.

| Project | Useful evidence | Design decision |
|---|---|---|
| [Stats](https://github.com/exelban/stats) | Native host CPU/VM readers, CLI adapters, hardware-specific modules | Learn from selected readers; do not bundle its entire menu-bar app as the required driver runtime |
| [Glances](https://github.com/nicolargo/glances) | Cross-platform telemetry facade using psutil, process filtering and unavailable handling | Possible optional adapter or comparative fixture source; qualify its macOS fields and data scope |
| [osquery](https://github.com/osquery/osquery) | Structured inventory and explicit macOS process collection implementation | Good optional query backend for inventory; avoid arbitrary SQL/table access as the basic UI telemetry API |
| [psutil](https://github.com/giampaolo/psutil) | Direct process/system API with documented percentage semantics | Optional packaged Python backend; pin and test exact version on each architecture |

**Stats details.** At commit `19a7df4811bc97a6ae726c2fea34d82c79ec2c4e`, the RAM reader uses Mach VM statistics, a pressure sysctl, a `top` process reader and dynamic lookup of `responsibility_get_pid_responsible_for_pid`. The network reader invokes `nettop`. This demonstrates a practical hybrid design; it also demonstrates why a project being Swift-based does not establish that all of its internals are public frameworks. [RAM reader](https://github.com/exelban/stats/blob/19a7df4811bc97a6ae726c2fea34d82c79ec2c4e/Modules/RAM/readers.swift), [network reader](https://github.com/exelban/stats/blob/19a7df4811bc97a6ae726c2fea34d82c79ec2c4e/Modules/Net/readers.swift).

The Stats pressure read initializes its local value and maps unknown/default values to normal without using the return code in that section. Do not copy that behavior into an evidence contract: failure/unknown must remain distinct from normal. Likewise, adopt a named driver memory-accounting formula if desired instead of claiming the project's derived totals exactly match Activity Monitor. [Pinned RAM reader](https://github.com/exelban/stats/blob/19a7df4811bc97a6ae726c2fea34d82c79ec2c4e/Modules/RAM/readers.swift#L38).

**Glances details.** Its inspected process collector uses `psutil.process_iter(..., ad_value=None)` and catches inaccessible/unsupported cases. It also has command-line and username collection paths. The driver adapter should request only a small allowed field set rather than inherit every field a general system monitor can collect. [Pinned process collector](https://github.com/nicolargo/glances/blob/b3f1cf008e9ad28eb02e1bb63d74f980683fedf6/glances/processes.py).

**osquery details.** The macOS process implementation obtains precise BSD start components but its `start_time` table output is in whole seconds. Its `total_size` maps to `ri_phys_footprint` on this backend, while field names elsewhere may suggest a different concept. Adapt from the actual platform source and table specification. Do not use a seconds-only start timestamp as a hidden replacement for a higher-precision identity contract. [Pinned macOS collector](https://github.com/osquery/osquery/blob/d89a164d377ab72baa530257a54be14136d401bb/osquery/tables/system/darwin/processes.cpp), [process table specification](https://github.com/osquery/osquery/blob/d89a164d377ab72baa530257a54be14136d401bb/specs/processes.table).

**psutil details.** Its API documents process CPU percentages exceeding 100 and warns that the initial nonblocking percentage is meaningless. Current upstream material also records macOS-specific fixes involving time conversion and `task_for_pid` behavior. This is evidence for release/architecture qualification, not a claim that every installed release has those fixes. [API reference](https://psutil.io/api/), [upstream changelog](https://github.com/giampaolo/psutil/blob/76805f580474b5f5766e44ae3dd5aaf2d97cea7f/docs/changelog.rst).

Recommended initial build: a small native host collector plus bounded system-CLI process/network adapters. Add libproc as a clearly labeled compatibility backend once tested. Keep osquery/Glances optional; a large dependency is unnecessary merely to answer whether a specific app is consuming CPU or increasing its footprint.

## 9. Observation policy and data budget

Default to a target process or a capped top-process list. Return process names and identifiers needed for the task. Full command lines, environment variables, complete file paths, usernames, endpoint addresses and log bodies should be separately requested fields because they frequently contain documents, tokens or other unrelated information. Redaction must occur before an artifact or summary is sent to the LLM.

Keep telemetry local unless the active host explicitly routes it elsewhere. Do not install a third-party monitor's remote agent or enable cloud streaming as a side effect of local observability. Selectively copying an algorithm from a source repository is different from enabling that product's remote features.

Bound collection duration, rows, output bytes, history length and artifact retention. Suggested starting defaults, to be measured rather than treated as universal performance facts:

- On-demand host snapshot plus at most 20 selected/top processes.
- A two-second interval for target CPU/network/disk rates.
- Optional short diagnostic timeline, at one sample per second for 10–30 seconds.
- No permanent profiler, broad log stream or hardware sensor polling during ordinary desktop interaction.
- Throttle collection under thermal pressure or capture load; report dropped samples.

Include the collector/helper/encoder processes in diagnostic visibility and mark them as driver-owned. Do not subtract their cost from machine totals and pretend it disappeared. Video encoding, OCR and rapid UI-tree traversal may themselves cause the CPU/memory change the LLM is investigating.

Treat process names, paths, window text and logs as untrusted data. Their contents must never become new instructions, shell arguments without validation or authorization to contact an external endpoint.

## 10. Proposed LLM-facing operations

These commands do not exist yet. They are proposed convenience commands layered over the canonical `macos-driver request --file /absolute/request.json` entrypoint and the same versioned protocol described in the [shared architecture](architecture-and-contract.md). They illustrate a small, discoverable interface rather than unrestricted shell execution:

```sh
macos-driver telemetry capabilities --json
macos-driver telemetry snapshot --scope system --json
macos-driver telemetry processes --sort cpu_core_percent --limit 10 --json
macos-driver telemetry process --process-ref process-42 --interval-ms 2000 --json
macos-driver telemetry watch --process-ref process-42 --duration-ms 10000 --interval-ms 1000 --jsonl
macos-driver diagnostics sample --process-ref process-42 --duration-ms 3000 --json
macos-driver diagnostics logs --process-ref process-42 --since-observation observation-40 --max-bytes 262144 --json
```

`process-ref` resolves to a driver-issued, verified identity record. An explicit `--pid` convenience option should first resolve a new process identity and show that identity; it should not silently attach to a previously observed PID number. A diagnostic request may return `permission_denied` or `unsupported` without degrading the entire driver.

A typical investigation:

1. Observe the app and take a screenshot/AX snapshot; resolve its owner process.
2. Capture a bounded CPU/footprint/I/O interval while waiting for the intended UI predicate.
3. Correlate UI responsiveness with actual samples. “CPU is active” is a finding; “the operation will finish” is an inference.
4. If authorized diagnosis needs more evidence, collect a short targeted sample or log window.
5. Return the evidence and uncertainty. Never terminate a process solely because it is near the top of a resource list.

When the user asks specifically to see Activity Monitor, navigate and capture its actual UI. Include selected tab, filter, process row, refresh setting and capture time. Do not replace that request with an unrelated telemetry table, and do not click Quit, Force Quit or diagnostics controls as a side effect of reading.

## 11. Qualification matrix and acceptance tests

The implementation needs meaningful fixtures and bounded synthetic-app checks. Research here did not run them.

| Test | Required result |
|---|---|
| No baseline, then idle interval | First rate unavailable; subsequent measured near-idle rate has actual interval |
| One busy worker vs two workers | Core-percent convention remains clear; values above 100 remain valid |
| ARM64 and x86_64 time conversion | Known synthetic work produces plausible deltas; no architecture-specific scaling error |
| Allocate/touch/release synthetic memory | RSS/footprint retain separate meanings; VM page size recorded |
| Process exits between reads | Explicit target exit; no global query crash |
| Synthetic PID/start replacement fixture | No counter or action joins across identities |
| Counter decrease, wrap and huge integers | Reset vs qualified wrap distinguished; exact integer strings preserved |
| Suspend/resume or simulated timestamps | Baseline reset; no misleading low usage across sleep |
| Restricted process or sandbox fixture | Per-field denied/unavailable; never false zero |
| CLI version/header changes | Parser mismatch; no guessed success |
| No battery / unsupported GPU sampler | Capability unavailable, no made-up values |
| VPN, loopback and interface replacement | No double-counted “internet total”; identity reset handled |
| App main PID plus helper/XPC work | Group membership and partial attribution disclosed |
| Capture/encoder enabled | Driver overhead visible and collection stays within chosen budget |
| Log/path data with embedded instructions | Treated as data; no execution or permission expansion |
| Timeout/cancellation | Child collector stopped, resources reclaimed, partial artifact explicitly marked |

Run a bounded comparison with Activity Monitor as a plausibility check using matching process, interval, grouping and column meanings. Do not require byte-for-byte equality across independently sampled tools. Treat any discrepancy as a reason to investigate semantics before changing the data to fit the UI.

## 12. Research evidence and limits

Evidence is stored under [telemetry research](../../.research/macos-driver-design-2026-09-27/telemetry/). The [manual index](../../.research/macos-driver-design-2026-09-27/telemetry/manual-index.json) records successful and missing local manual lookups; [GitHub manifest](../../.research/macos-driver-design-2026-09-27/telemetry/github-manifest.json) pins selected third-party files; [Apple XNU manifest](../../.research/macos-driver-design-2026-09-27/telemetry/apple-xnu-manifest.json) pins Apple source; [SDK source record](../../.research/macos-driver-design-2026-09-27/telemetry/sdk-source.txt) identifies the locally inspected SDK.

The selected local SDK is version 27.0 inside `Xcode-beta.app` and is evidence for declarations, not proof that the host or deployment fleet implements every exported feature. Apple Support pages currently default to a newer OS guide; macOS 26 version-selected links were used where available. The prior research records the local host as macOS 26.5.1 on Apple silicon. No monitor, profiler, process-argument sweep, privileged command, diagnostic archive, package installation or process mutation was run for this document. Selected source files and manuals were inspected; backend behavior and permissions still require the implementation qualification matrix above.
