#!/usr/bin/env python3
"""Capture a memory graph safely, or explain exactly why it cannot be captured.

    resolve  --bundle-id ID --udid UDID   find the process, unambiguously
    probe    --pid N                      inspect identity without taking a snapshot
    capture  --pid N --out DIR            capture, then validate the artifact
    validate <graph>                      is this artifact usable?
    watch    --pid N                      footprint time series while you act

WHY THIS EXISTS

The canonical recipe

    leaks --noContent --fullStackHistory --outputGraph=<GRAPH> <PID>

FAILS on any process not launched with FULL MallocStackLogging, and the failure
is fatal -- exit 255, no artifact at all. Measured on a real Simulator app:

    default (no logging)   [fatal] Cannot save a memgraph with
                           '--fullStackHistory' because MallocStackLogging was
                           not enabled for pid 65213
    MallocStackLogging=lite [fatal] ... because it ran with MallocStackLogging
                           lite mode. Please run the process with full
                           MallocStackLogging.
    no --fullStackHistory  exit 0, 1,711,499 byte artifact

`lite` is rejected by name, so `--fullStackHistory` and
`SIMCTL_CHILD_MallocStackLogging=lite` cannot be used together. Capture defaults
to one structural snapshot. --history is an explicit, potentially failing
full-history request; probe never takes or deletes preliminary snapshots.

It also handles two things a hand-run command does not:

* A PID can exist and still be uncapturable --
  "[fatal] Process exists but has not fully started -- dyld has initialized but
  libSystem has not" -- so a non-capturing probe leaves capability unknown.
* A capture that succeeds can still produce an unusable artifact, so the result
  is validated before it is reported as evidence.
"""

from __future__ import annotations

import argparse
from datetime import datetime, timezone
import json
import math
import os
import plistlib
import re
import sys
import uuid
from pathlib import Path
from typing import Any, Dict, Optional

sys.path.insert(0, str(Path(__file__).resolve().parent))
from memgraph_util import (  # noqa: E402
    ToolError, checked_output, classify_artifact, command_evidence, evidence_session,
    execution_status, file_sha256, human_bytes, probe_readable, run,
)

READY_TIMEOUT = 30
CAPTURE_TIMEOUT = 900

# Fatal messages leaks emits, and what each means for the next step.
NOT_READY = re.compile(r"has not fully started|dyld has initialized", re.I)
NO_LOGGING = re.compile(r"MallocStackLogging was not enabled", re.I)
LITE_LOGGING = re.compile(r"ran with MallocStackLogging lite mode", re.I)
NO_ACCESS = re.compile(r"Unable to (get|obtain) task|not permitted|"
                       r"requires root|denied", re.I)
GONE = re.compile(r"No such process|does not exist|cannot examine", re.I)


def _utc_now() -> str:
    return datetime.now(timezone.utc).isoformat()


def _parse_process(line: str, with_state: bool = False) -> Optional[Dict[str, Any]]:
    # lstart has five fields, followed by stat (when requested), then comm.
    parts = line.strip().split(None, 7 if with_state else 6)
    if len(parts) != (8 if with_state else 7) or not parts[0].isdigit():
        return None
    started = " ".join(parts[1:6])
    command = parts[-1]
    return {"pid": int(parts[0]), "started": started, "command": command,
            "state": parts[6] if with_state else None,
            "launchIdentity": {"kind": "host-pid-start-executable",
                               "pid": int(parts[0]), "started": started,
                               "executable": command,
                               "startTimeResolutionSeconds": 1,
                               "limitation": "ps start time is not a kernel launch UUID; "
                                             "same-second PID reuse cannot be excluded."}}


def _process_identity(pid: int, evidence_dir: Optional[Path] = None) -> Dict[str, Any]:
    if pid <= 0:
        raise ToolError("PID must be a positive host-process ID")
    result = run(["ps", "-p", str(pid), "-o", "pid=,lstart=,stat=,comm="],
                 timeout=30, evidence_dir=evidence_dir)
    evidence = command_evidence(result)
    lines = result.get("stdout", "").splitlines()
    if execution_status(result) == "failed" and result.get("exit") == 1 and not any(
            line.strip() for line in lines) and not result.get("stderr", "").strip():
        return {"pid": pid, "alive": False, "identity": None,
                "status": "gone", "commandEvidence": evidence}
    if execution_status(result) != "ok":
        return {"pid": pid, "alive": None, "identity": None,
                "status": "unknown", "commandEvidence": evidence}
    rows = [_parse_process(line, with_state=True) for line in lines if line.strip()]
    if len(rows) != 1 or rows[0] is None or rows[0]["pid"] != pid:
        return {"pid": pid, "alive": None, "identity": None,
                "status": "unrecognized", "commandEvidence": evidence}
    identity = rows[0]
    zombie = "Z" in identity["state"]
    return {"pid": pid, "alive": not zombie, "identity": identity,
            "status": "zombie" if zombie else "observed", "commandEvidence": evidence}


def _same_identity(before: Dict[str, Any], after: Dict[str, Any]) -> bool:
    a, b = before.get("identity"), after.get("identity")
    return bool(a and b and before.get("alive") and after.get("alive") and
                all(a.get(key) == b.get(key) for key in ("pid", "started", "command")))


def _binding_identity(binding: Dict[str, Any]) -> Optional[Dict[str, Any]]:
    if binding.get("identity"):
        return binding["identity"]
    resolved = binding.get("resolved")
    return next((c for c in binding.get("candidates", []) if c.get("pid") == resolved), None)


def _binding_error(observation: Dict[str, Any], binding: Optional[Dict[str, Any]]) -> Optional[str]:
    if observation.get("alive") is not True or not observation.get("identity"):
        return "Target process identity could not be established."
    if binding is None:
        return None
    if binding.get("platform") not in (None, "host", "macos", "macOS", "simulator"):
        return "This backend accepts host/Simulator PIDs only, not physical-device PIDs."
    expected = _binding_identity(binding)
    if not expected or not all(expected.get(k) is not None for k in ("pid", "started", "command")):
        return "Target binding lacks a resolved PID, start time, or executable."
    actual = observation["identity"]
    if any(expected[k] != actual.get(k) for k in ("pid", "started", "command")):
        return "Target PID/start time/executable conflicts with the supplied binding."
    executable = binding.get("executable")
    if executable and actual["command"] != executable:
        return "Target executable conflicts with the selected app installation."
    device = binding.get("udid")
    if device and device not in Path(actual["command"]).parts:
        return "Target executable does not belong to the selected Simulator."
    return None


# --------------------------------------------------------------------------
# resolve -- a first pgrep match is not resolution
# --------------------------------------------------------------------------

def resolve(bundle_id: Optional[str], udid: Optional[str],
            name: Optional[str]) -> Dict[str, Any]:
    """Find candidate host PIDs and refuse to guess between them."""
    if bundle_id and not udid:
        raise ToolError("--bundle-id requires an explicit Simulator --udid; use --name for a host process")
    if udid and udid.lower() == "booted":
        raise ToolError("Use an explicit Simulator UDID, not 'booted'")
    container, executable = None, None
    commands = []
    if bundle_id:
        r = run(["xcrun", "simctl", "get_app_container", udid, bundle_id, "app"],
                timeout=60)
        container = checked_output(r).strip()
        commands.append(command_evidence(r))
        app_path = Path(container)
        if not container or not app_path.is_absolute() or udid not in app_path.parts:
            raise ToolError("simctl did not return an absolute app container for the selected Simulator")
        try:
            with (app_path / "Info.plist").open("rb") as source:
                metadata = plistlib.load(source)
            binary = metadata.get("CFBundleExecutable")
            if not isinstance(binary, str) or not binary or Path(binary).name != binary:
                raise ValueError("CFBundleExecutable is absent or invalid")
            if metadata.get("CFBundleIdentifier") != bundle_id:
                raise ValueError("CFBundleIdentifier conflicts with the requested bundle")
            executable = str(app_path / binary)
        except (OSError, ValueError, plistlib.InvalidFileException) as exc:
            raise ToolError(f"Cannot resolve the app's executable from Info.plist: {exc}") from exc

    needle = name or (Path(executable).name if executable else None)
    if not needle:
        raise ToolError("give --bundle-id or --name")

    r = run(["ps", "-ax", "-o", "pid=,lstart=,comm="], timeout=60)
    raw = checked_output(r)
    commands.append(command_evidence(r))
    candidates = []
    for line in raw.splitlines():
        candidate = _parse_process(line)
        if not candidate:
            continue
        command = candidate["command"]
        if needle.lower() not in Path(command).name.lower():
            continue
        candidate.update({
            "simulatorDevice": (udid in Path(command).parts if udid else None),
            "matchesContainer": bool(container and command == executable),
        })
        candidates.append(candidate)

    # Explicit constraints are intersections, never preferences or fallbacks.
    exact = [c for c in candidates
             if (not udid or c["simulatorDevice"]) and
             (not executable or c["command"] == executable)]
    return {
        "needle": needle, "bundleId": bundle_id, "udid": udid,
        "container": container, "executable": executable,
        "platform": "simulator" if udid else "host",
        "observedAt": _utc_now(), "commands": commands,
        "candidateCount": len(candidates),
        "candidates": candidates,
        "resolved": exact[0]["pid"] if len(exact) == 1 else None,
        "identity": exact[0] if len(exact) == 1 else None,
        "matchingCount": len(exact),
        "ambiguous": len(exact) > 1,
        "note": (None if len(exact) == 1 else
                 "No process satisfies all explicit target constraints." if not exact else
                 "Multiple processes satisfy the constraints; supply a verified binding."),
    }


# --------------------------------------------------------------------------
# probe -- what can this target actually give us?
# --------------------------------------------------------------------------

def probe(pid: int, wait: int = READY_TIMEOUT,
          target: Optional[Dict[str, Any]] = None) -> Dict[str, Any]:
    """Read process identity only; capture access and history remain untested."""
    observed = _process_identity(pid)
    error = _binding_error(observed, target)
    return {**observed, "capturable": False if error else None,
            "identityVerified": error is None,
            "mallocStackLogging": "unknown", "fullStackHistoryAvailable": None,
            "recommendedFlags": ["--noContent"],
            "reason": "target-unresolved" if error else "capture-not-tested",
            "captureAttempts": 0, "waitRequestedSeconds": wait,
            "detail": error or "Read-only identity probe; capture permission, readiness and "
                       "allocation history were not tested. Default capture is one structural "
                       "snapshot. --history explicitly requests full history and may fail. "
                       "--wait is retained for compatibility and does not trigger captures."}


# --------------------------------------------------------------------------
# watch -- footprint over time, without Instruments
# --------------------------------------------------------------------------

PHYS = re.compile(r"phys_footprint:\s*(\d+) B")
PHYS_PEAK = re.compile(r"phys_footprint_peak:\s*(\d+) B")


def watch(pid: int, interval: float = 0.5, duration: float = 10.0,
          target: Optional[Dict[str, Any]] = None,
          evidence_dir: Optional[Path] = None) -> Dict[str, Any]:
    """Sample physical footprint at an interval while the caller drives the app.

    `footprint --sample` gives a time series with a per-region-category
    breakdown and a running peak, at sub-second resolution, with no trace file,
    no template and no build change. For "does memory grow while I repeat this
    action" it is lighter than Instruments -- though Instruments remains the
    right tool for allocation churn within an interval.
    """
    if not math.isfinite(interval) or not math.isfinite(duration) or interval <= 0 or duration <= 0:
        raise ToolError("watch interval and duration must be finite positive seconds")
    before = _process_identity(pid, evidence_dir)
    error = _binding_error(before, target)
    if error:
        raise ToolError(error, before["commandEvidence"])

    result = run(["footprint", "--pid", str(pid), "-f", "bytes",
                  "--sample", str(interval), "--sample-duration", str(duration)],
                 timeout=int(duration) + 120, evidence_dir=evidence_dir)
    after = _process_identity(pid, evidence_dir)
    status = execution_status(result)
    try:
        checked_output(result)
    except ToolError:
        status = status if status != "ok" else "failed"

    samples = []
    for block in re.split(r"(?=Auxiliary data:)", result["stdout"]):
        phys, peak = PHYS.search(block), PHYS_PEAK.search(block)
        if phys:
            samples.append({"physFootprint": int(phys.group(1)),
                            "index": len(samples), "observedAt": None,
                            "estimatedOffsetSeconds": round(len(samples) * interval, 6),
                            "physFootprintPeak": int(peak.group(1)) if peak else None})

    same_process = _same_identity(before, after)
    command_duration = result.get("durationSeconds")
    expected_samples = max(2, math.ceil(duration / interval))
    enough_time = command_duration is not None and command_duration + 0.1 >= duration
    complete = (status == "ok" and same_process and enough_time and
                len(samples) >= expected_samples and not result.get("stderr", "").strip())
    verdict, delta, growth = "unknown", None, None
    if len(samples) >= 2:
        first, last = samples[0]["physFootprint"], samples[-1]["physFootprint"]
        delta = last - first
        growth = (delta / first * 100) if first else None
        # A single run cannot separate growth from a cache warming up. Say so.
        if not complete or growth is None:
            verdict = "unknown"
        elif abs(growth) < 2:
            verdict = "stable"
        elif (growth or 0) > 0:
            verdict = "grew"
        else:
            verdict = "shrank"

    return {
        "pid": pid, "interval": interval, "duration": command_duration,
        "requestedDurationSeconds": duration, "commandDurationSeconds": command_duration,
        "observedDurationSeconds": None,
        "startedAt": result.get("startedAt"), "endedAt": result.get("endedAt"),
        "sampleTimestamps": "unavailable; offsets are schedule estimates, not observed timestamps",
        "executionStatus": status,
        "parseStatus": "recognized" if samples else "unrecognized",
        "recordingComplete": complete,
        "minimumExpectedSamples": expected_samples,
        "coverage": "complete-requested-sampling" if complete else "incomplete-or-unverified",
        "targetBefore": before, "targetAfter": after, "identityUnchanged": same_process,
        "commandEvidence": command_evidence(result),
        "stderr": result.get("stderr", "")[:2000],
        "sampleCount": len(samples), "samples": samples,
        "firstBytes": samples[0]["physFootprint"] if samples else None,
        "lastBytes": samples[-1]["physFootprint"] if samples else None,
        "peakBytes": max((s["physFootprintPeak"] for s in samples
                          if s["physFootprintPeak"] is not None), default=None),
        "maximumSampledBytes": max((s["physFootprint"] for s in samples), default=None),
        "peakScope": "native running process peak; not necessarily confined to this recording",
        "deltaBytes": delta,
        "growthPercent": round(growth, 2) if growth is not None else None,
        "verdict": verdict,
        "note": (("Recording incomplete or unverified; sample deltas are partial observations, "
                  "not a scenario verdict. " if not complete else "") +
                 "Physical footprint, not heap payload -- they are different "
                 "accounting domains. One observation of growth is not a leak: "
                 "repeat the same scenario in one launch and compare the "
                 "settled value after each cycle."),
    }


# --------------------------------------------------------------------------
# capture
# --------------------------------------------------------------------------

def capture(pid: int, out_dir: Path, label: str = "graph",
            want_history: Optional[bool] = None, content: bool = False,
            wait: int = READY_TIMEOUT,
            target: Optional[Dict[str, Any]] = None) -> Dict[str, Any]:
    if not label or Path(label).name != label or label in (".", ".."):
        raise ToolError("--label must be a single filename, not a path")
    out_dir = out_dir.expanduser().resolve()
    out_dir.mkdir(parents=True, exist_ok=True)
    # leaks appends `.memgraph` when the given path lacks it, so name the
    # final path explicitly rather than checking for a file that was never
    # written under the name we asked for.
    graph = out_dir / (label if label.endswith(".memgraph") else f"{label}.memgraph")
    manifest = out_dir / f"{label}.capture.json"
    if graph.exists() or graph.is_symlink() or manifest.exists() or manifest.is_symlink():
        raise ToolError(f"{graph} or {manifest} already exists; choose a new --out or --label. "
                        f"Refusing to overwrite captured evidence.")
    flags = ["--noContent"] if not content else []
    if want_history is True:
        flags.append("--fullStackHistory")
    argv = ["leaks"] + flags + [f"--outputGraph={graph}", str(pid)]
    operation_id = uuid.uuid4().hex
    evidence_dir = out_dir / f"{label}.commands-{operation_id}"
    evidence_dir.mkdir(exist_ok=False)
    record: Dict[str, Any] = {
        "schemaVersion": "1.0", "operationId": operation_id,
        "snapshotId": None, "captured": False, "artifactProduced": False,
        "argv": argv, "exit": None, "durationSeconds": None,
        "startedAt": _utc_now(), "endedAt": None,
        "captureStartedAt": None, "captureEndedAt": None,
        "graph": str(graph), "manifest": str(manifest), "sha256": None,
        "executionStatus": "not-run", "parseStatus": "not-attempted",
        "targetBinding": target,
        "targetBefore": None, "targetAfter": None, "targetFinal": None,
        "identityUnchanged": None, "finalDisposition": "unknown",
        "contentPolicy": "descriptions-included" if content else "noContent-not-anonymized",
        "historyRequested": want_history is True, "hasAllocationHistory": None,
        "mallocStackLogging": "unknown", "captureAttempts": 0,
        "historyPolicy": "one explicit full-history attempt" if want_history else
                         "structural capture; no history probe or preliminary snapshot",
        "waitRequestedSeconds": wait,
        "waitPolicy": "no automatic retries; verify the checkpoint before another capture",
        "host": {"system": os.uname().sysname, "release": os.uname().release,
                 "machine": os.uname().machine},
        "buildProvenance": {"binaryUUIDs": None, "dSYMUUIDs": None,
                            "sourceRevision": None, "targetArchitecture": None,
                            "reason": "Not collected by this helper; attach matched build/symbol "
                                      "and source evidence before source-level attribution."},
        "embeddedTargetIdentity": None,
        "embeddedTargetIdentityReason": "No qualified embedded identity parser; binding relies "
                                        "on independently observed host process identity.",
        "scenario": None, "scenarioReason": "Caller must record checkpoint/UI and cleanup evidence.",
        "captureDiskLimitBytes": None,
        "captureDiskLimitReason": "No native graph-size limit; caller must provision a capture disk budget.",
        "stderr": "", "detail": None, "commands": [],
    }
    # An exclusive manifest reservation prevents a concurrent capture from
    # claiming the same evidence paths. Finalize it on every controlled outcome.
    with manifest.open("x", encoding="utf-8") as manifest_file:
        with evidence_session(evidence_dir) as commands:
            try:
                initial = _process_identity(pid, evidence_dir)
                record["targetBefore"] = initial
                error = _binding_error(initial, target)
                if error:
                    raise ToolError(error)
                if "T" in initial["identity"].get("state", ""):
                    raise ToolError("Target is already stopped; coordinate with its debugger owner before capture")

                version = run(["xcodebuild", "-version"], timeout=60, evidence_dir=evidence_dir)
                record["toolchain"] = {"xcodeVersion": version.get("stdout", "").strip()
                                      if execution_status(version) == "ok" else None,
                                      "status": execution_status(version),
                                      "commandEvidence": command_evidence(version),
                                      "leaksVersion": None,
                                      "leaksVersionReason": "leaks has no separately queried version; "
                                                            "record its executable and host OS."}
                # Recheck after tool discovery, immediately before the snapshot.
                before = _process_identity(pid, evidence_dir)
                if not _same_identity(initial, before):
                    raise ToolError("Target identity changed before capture")
                record["targetBefore"] = before
                if "T" in before["identity"].get("state", ""):
                    raise ToolError("Target became stopped before capture; no snapshot attempted")

                record["captureAttempts"] = 1
                record["captureStartedAt"] = _utc_now()
                result = run(argv, timeout=CAPTURE_TIMEOUT, evidence_dir=evidence_dir)
                record.update({"exit": result.get("exit"),
                               "executionStatus": execution_status(result),
                               "durationSeconds": result.get("durationSeconds"),
                               "captureEndedAt": _utc_now(),
                               "commandEvidence": command_evidence(result),
                               "stderr": result.get("stderr", "")[:2000]})
                record["targetAfter"] = _process_identity(pid, evidence_dir)
                record["identityUnchanged"] = _same_identity(before, record["targetAfter"])
                if graph.is_file() and not graph.is_symlink():
                    record["artifactProduced"] = True
                    record["bytes"] = graph.stat().st_size
                    record["sha256"] = file_sha256(graph)
                    record["snapshotId"] = f"sha256:{record['sha256']}"
                try:
                    checked_output(result)
                except ToolError:
                    if record["executionStatus"] == "ok":
                        record["executionStatus"] = "failed"
                    raise
                if not record["identityUnchanged"]:
                    raise ToolError("Process exited or its identity changed during capture; artifact is unbound")

                info = classify_artifact(graph)
                record["artifact"] = info
                if not info["readable"]:
                    raise ToolError(f"Capture returned zero but artifact is {info['status']}: {info.get('detail')}")
                deep = probe_readable(graph)
                record["artifact"].update(deep)
                if not deep["readable"]:
                    raise ToolError(f"Artifact reader could not validate the capture: {deep.get('detail')}")
                record["parseStatus"] = "validated-artifact"
                record["captured"] = True
                # A successful full-history command establishes the capture route,
                # not that every allocation has a useful recorded stack/event.
                record["fullHistoryCaptureSucceeded"] = want_history is True
                record["historyCoverage"] = "unverified; query a known allocation or recorded events"
            except (ToolError, OSError, ValueError) as exc:
                record["detail"] = str(exc)
                diagnostic = record["stderr"] + "\n" + str(exc)
                if NO_LOGGING.search(diagnostic):
                    record["mallocStackLogging"] = "none"
                    record["reason"] = "history-not-recorded"
                elif LITE_LOGGING.search(diagnostic):
                    record["mallocStackLogging"] = "lite"
                    record["reason"] = "full-history-unavailable"
                elif NOT_READY.search(diagnostic):
                    record["reason"] = "not-ready"
                elif NO_ACCESS.search(diagnostic):
                    record["reason"] = "capture-denied"
                elif GONE.search(diagnostic):
                    record["reason"] = "target-gone-or-unavailable"
                else:
                    record["reason"] = "capture-failed-or-unverified"
                if record["executionStatus"] == "ok" and record["parseStatus"] != "validated-artifact":
                    record["parseStatus"] = "failed-or-unverified"
            finally:
                try:
                    final = _process_identity(pid, evidence_dir)
                    record["targetFinal"] = final
                    before = record.get("targetBefore") or {}
                    unchanged = _same_identity(before, final)
                    if final.get("alive") is False:
                        disposition = "exited"
                    elif not unchanged:
                        disposition = "unknown-or-identity-changed"
                    elif "T" in final["identity"].get("state", ""):
                        disposition = "stopped"
                    else:
                        disposition = "same-process-not-stopped"
                    record["finalDisposition"] = disposition
                    if record["captured"] and (not unchanged or disposition == "stopped"):
                        record["captured"] = False
                        record["detail"] = "Artifact exists but final target identity/state is unresolved or stopped"
                except (ToolError, OSError, ValueError) as exc:
                    record["finalStateError"] = str(exc)
                    record["captured"] = False
                    record["detail"] = record["detail"] or "Final process state could not be checked"
                record["endedAt"] = _utc_now()
                record["commands"] = list(commands)
                json.dump(record, manifest_file, indent=2)
                manifest_file.write("\n")
                manifest_file.flush()
                os.fsync(manifest_file.fileno())
    return record


# --------------------------------------------------------------------------
# rendering
# --------------------------------------------------------------------------

def _render_resolve(d: Dict[str, Any]) -> None:
    print(f"\nmatching '{d['needle']}' — {d['candidateCount']} candidate(s)")
    if d.get("container"):
        print(f"  container: {d['container']}")
    for c in d["candidates"]:
        mark = "→" if c["pid"] == d.get("resolved") else " "
        print(f"  {mark} pid {c['pid']:<7} started {c['started']}")
        print(f"      {c['command'][:96]}")
    if d["resolved"]:
        print(f"\n  resolved: {d['resolved']}")
    else:
        print(f"\n  NOT RESOLVED — {d['note']}")
    print()


def _render_probe(d: Dict[str, Any]) -> None:
    print(f"\npid {d['pid']}")
    print(f"  identity verified:     {'yes' if d.get('identityVerified') else 'no'}")
    print(f"  capturable:            {'unknown (not tested)' if d.get('capturable') is None else 'no'}")
    print("  allocation history:    unknown (not tested)")
    print(f"  recommended flags:     {' '.join(d['recommendedFlags'])}")
    if d.get("detail"):
        print(f"\n  {d['detail']}")
    print()


def _render_watch(d: Dict[str, Any]) -> None:
    print(f"\npid {d['pid']} — {d['sampleCount']} samples "
          f"@ requested {d['interval']}s for requested {d['requestedDurationSeconds']}s")
    print(f"  command duration: {d.get('commandDurationSeconds')}s; "
          f"recording complete: {d['recordingComplete']}; execution: {d['executionStatus']}\n")
    if not d["sampleCount"]:
        print("  no samples captured\n")
        return
    print(f"  first : {d['firstBytes']:,} B")
    print(f"  last  : {d['lastBytes']:,} B")
    if d["peakBytes"] is not None:
        print(f"  peak  : {d['peakBytes']:,} B")
    if d["deltaBytes"] is not None:
        sign = "+" if d["deltaBytes"] >= 0 else ""
        print(f"  delta : {sign}{d['deltaBytes']:,} B "
              f"({sign}{d['growthPercent']}%)  → {d['verdict'].upper()}")
    # a plain sparkline over the series
    vals = [s["physFootprint"] for s in d["samples"]]
    if len(vals) > 1:
        lo, hi = min(vals), max(vals)
        span = (hi - lo) or 1
        bars = "▁▂▃▄▅▆▇█"
        line = "".join(bars[min(len(bars) - 1, int((v - lo) / span * (len(bars) - 1)))]
                       for v in vals)
        print(f"\n  {line}   {lo:,} → {hi:,} B")
    print(f"\n  {d['note']}\n")


def _render_capture(d: Dict[str, Any]) -> None:
    if not d["captured"]:
        print(f"\nCAPTURE FAILED")
        print(f"  {d.get('detail','')}")
        if d.get("stderr"):
            print(f"  stderr: {d['stderr'][:200]}")
        print()
        return
    a = d["artifact"]
    print(f"\ncaptured {human_bytes(d['bytes'])} in {d['durationSeconds']}s")
    print(f"  graph:   {d['graph']}")
    print(f"  format:  {a['magic']}"
          f"   allocation history: "
          f"{'unknown (query recorded stacks/events)' if d['hasAllocationHistory'] is None else d['hasAllocationHistory']}")
    print(f"  flags:   {' '.join(d['argv'][1:-2])}")
    print(f"  manifest: {d['manifest']}")
    print(f"  final process: {d['finalDisposition']}")
    print()


def main() -> int:
    p = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("command",
                   choices=["resolve", "probe", "capture", "validate", "watch"])
    p.add_argument("graph", nargs="?", type=Path, help="graph (for validate)")
    p.add_argument("--pid", type=int)
    p.add_argument("--bundle-id")
    p.add_argument("--udid")
    p.add_argument("--name")
    p.add_argument("--out", type=Path, help="run directory for capture, or raw watch evidence")
    p.add_argument("--target-json", type=Path,
                   help="previous resolve/probe JSON; enforce PID/start/executable identity")
    p.add_argument("--label", default="graph")
    p.add_argument("--history", dest="history", action="store_true",
                   help="explicitly request full history in one capture attempt; may fail without full logging")
    p.add_argument("--no-history", dest="history", action="store_false",
                   help="never request history even when available")
    p.add_argument("--content", action="store_true",
                   help="omit --noContent (exposes allocation contents)")
    p.add_argument("--wait", type=int, default=READY_TIMEOUT,
                   help="legacy compatibility option; no hidden probe captures or automatic retries")
    p.add_argument("--interval", type=float, default=0.5,
                   help="watch: seconds between samples")
    p.add_argument("--duration", type=float, default=10.0,
                   help="watch: total seconds to sample")
    p.add_argument("--json", action="store_true")
    p.set_defaults(history=None)
    args = p.parse_args()

    try:
        binding = None
        if args.command in ("probe", "capture", "watch"):
            if args.target_json and any((args.bundle_id, args.udid, args.name)):
                p.error("choose either --target-json or current --bundle-id/--udid/--name selectors")
            if args.target_json:
                try:
                    binding = json.loads(args.target_json.expanduser().read_text())
                except (OSError, ValueError) as exc:
                    raise ToolError(f"Cannot load --target-json: {exc}") from exc
                if not isinstance(binding, dict):
                    raise ToolError("--target-json must contain a resolve/probe JSON object")
            elif any((args.bundle_id, args.udid, args.name)):
                binding = resolve(args.bundle_id, args.udid, args.name)
        if args.command == "resolve":
            result, render = resolve(args.bundle_id, args.udid, args.name), _render_resolve
        elif args.command == "probe":
            if not args.pid:
                p.error("probe requires --pid")
            result, render = probe(args.pid, args.wait, binding), _render_probe
        elif args.command == "watch":
            if not args.pid:
                p.error("watch requires --pid")
            result = watch(args.pid, args.interval, args.duration, binding, args.out)
            render = _render_watch
        elif args.command == "capture":
            if not args.pid or not args.out:
                p.error("capture requires --pid and --out")
            result = capture(args.pid, args.out, args.label, args.history,
                             args.content, args.wait, binding)
            render = _render_capture
        else:
            if not args.graph:
                p.error("validate requires a graph path")
            info = classify_artifact(args.graph)
            if info["readable"]:
                info.update(probe_readable(args.graph))
            result = info
            render = lambda d: print(
                f"\n  status: {d['status']}"
                f"{'  probe: ' + d['probe'] if 'probe' in d else ''}"
                f"\n  bytes:  {human_bytes(d.get('bytes'))}"
                f"{chr(10) + '  ' + d['detail'] if d.get('detail') else ''}\n")
    except (ToolError, OSError, ValueError) as exc:
        if args.json:
            print(json.dumps({"executionStatus": "failed", "detail": str(exc),
                              "evidence": getattr(exc, "evidence", None)}, indent=2))
        else:
            print(f"error: {exc}", file=sys.stderr)
        return 2

    if args.json:
        print(json.dumps(result, indent=2, default=str))
    else:
        render(result)

    ok = {
        "resolve": lambda r: r.get("resolved") is not None,
        "probe": lambda r: bool(r.get("identityVerified")),
        "capture": lambda r: bool(r.get("captured")),
        "validate": lambda r: bool(r.get("readable")),
        "watch": lambda r: bool(r.get("recordingComplete")),
    }[args.command](result)
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
