#!/usr/bin/env python3
"""Shared helpers for memory-graph capture and query.

Not a command. Imported by memory_capture.py and memgraph_query.py.

Two things live here because getting them wrong is how a memory investigation
reports something false:

1. `classify_artifact` inspects a file BEFORE any Apple reader touches it.
   Measured on this toolchain, the readers fail in ways that are hard to tell
   apart afterwards:

       empty file      exit 255  "data couldn't be read ... isn't in the correct format"
       non-memgraph    exit 255  "data couldn't be read ... isn't in the correct format"   <- identical
       truncated       exit 134  uncaught NSRangeException -- a SIGABRT, not an error
       no permission   exit 255  "couldn't be opened because you don't have permission"
       missing         exit 255  "couldn't be opened because there is no such file"
       directory       exit 255  "couldn't be opened."

   Empty and malformed are indistinguishable from the reader alone, and
   truncation crashes rather than erroring. A stat first makes all six distinct.

2. `LEAK_FINDING_MODES` records which `leaks` invocations put the finding in the
   exit status. Measured on one graph with four leaks:

       leaks / --fullStacks / --groupByType      exit 1
       --referenceTree / --autoreleasePools      exit 0
       --debug=...                               exit 0

   Inferring "exit 0 means clean" is right for three modes and wrong for three
   others, on identical evidence.
"""

from __future__ import annotations

import os
import hashlib
import re
import shutil
import subprocess
import tempfile
import time
import uuid
from contextlib import contextmanager
from contextvars import ContextVar
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

DEFAULT_TIMEOUT = 300
MAX_OUTPUT_BYTES = 64 * 1024 * 1024
_SESSION = ContextVar("memory_command_evidence", default=None)

# Both are valid graphs produced by `leaks --outputGraph` on this toolchain.
# `MEMGRAPH` appears when --fullStackHistory was used; a capture without it
# writes a bare binary plist. A validator that demands the documented
# `MEMGRAPH` magic rejects every ordinary Simulator capture.
GRAPH_MAGICS = (b"MEMGRAPH", b"bplist00")

# Smallest artifact worth handing to a reader. A truncated graph aborts the
# reader with SIGABRT, so the cheap size floor is a real guard, not a nicety.
MIN_GRAPH_BYTES = 4096

# leaks invocations whose exit status encodes "leaks were found".
LEAK_FINDING_MODES = {
    "": True,                  # plain `leaks <graph>`
    "--fullStacks": True,
    "--groupByType": True,
    "--referenceTree": False,
    "--autoreleasePools": False,
    "--debug": False,
    "--trace": False,
    "--traceTree": False,
    "--diffFrom": True,
    "--dominatorTree": False,
}

# The shell reports a signal death as 128+signum (SIGABRT -> 134), but Python's
# subprocess reports it as a NEGATIVE return code (-6). Both must be recognised
# or a truncated graph is misfiled as an ordinary rejection.
SIGABRT_EXIT = 134
SIGABRT_NEGATIVE = -6


def died_on_signal(status: Optional[int]) -> bool:
    """True when the child was killed by a signal rather than exiting.

    Python's subprocess reports a signal death as a negative return code, which
    is unambiguous. The shell's 128+signum convention is also accepted, but only
    within the real signal range (1-31 -> 129-159): `leaks` uses 255 for an
    ordinary read failure, and treating that as a crash would misfile every
    missing or malformed graph as corruption.
    """
    if status is None:
        return False
    if status < 0:
        return True
    return 128 < status <= 128 + 31


class ToolError(RuntimeError):
    def __init__(self, message: str, evidence=None):
        super().__init__(message)
        self.evidence = evidence


def utc_now() -> str:
    return datetime.now(timezone.utc).isoformat()


def file_sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with Path(path).open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def snapshot_identity(path: Path) -> Dict[str, Any]:
    p = Path(path).expanduser().resolve()
    digest = file_sha256(p)
    return {"path": str(p), "sha256": digest, "snapshotId": f"sha256:{digest}",
            "bytes": p.stat().st_size}


@contextmanager
def evidence_session(directory: Optional[Path] = None):
    """Collect command provenance; optionally retain full, bounded raw streams."""
    session = {"directory": directory, "commands": []}
    token = _SESSION.set(session)
    try:
        yield session["commands"]
    finally:
        _SESSION.reset(token)


def execution_status(result: Dict[str, Any], accepted=(0,)) -> str:
    if result.get("timedOut"):
        return "timed-out"
    if result.get("outputLimitExceeded") or result.get("outputTruncated"):
        return "failed"
    if died_on_signal(result.get("exit")):
        return "crashed"
    return "ok" if result.get("exit") in accepted else "failed"


def command_evidence(result: Dict[str, Any]) -> Dict[str, Any]:
    keys = ("operationId", "argv", "executable", "startedAt", "endedAt",
            "durationSeconds", "exit", "timedOut", "outputLimitExceeded",
            "outputTruncated", "stdoutBytes", "stderrBytes", "stdoutPath", "stderrPath")
    return {**{k: result.get(k) for k in keys},
            "stderrPreview": (result.get("stderr") or "")[:2000],
            "rawEvidenceStored": bool(result.get("stdoutPath")),
            "signal": (-result["exit"] if (result.get("exit") or 0) < 0 else
                       result["exit"] - 128 if died_on_signal(result.get("exit")) else None)}


def checked_output(result: Dict[str, Any], accepted=(0,)) -> str:
    status = execution_status(result, accepted)
    # Some readers print a fatal error while returning an otherwise accepted code.
    fatal = re.search(r"\[fatal\]|permission denied|unable to (?:get|obtain) task",
                      result.get("stderr") or "", re.I)
    if status != "ok" or fatal:
        detail = (result.get("stderr") or result.get("stdout") or "no diagnostic output")[:600]
        raise ToolError(f"reader {status if not fatal else 'failed'} "
                        f"(exit {result.get('exit')}): {detail}", command_evidence(result))
    return result.get("stdout") or ""


def run(argv: List[str], timeout: int = DEFAULT_TIMEOUT,
        cwd: Optional[str] = None, evidence_dir: Optional[Path] = None,
        max_output_bytes: int = MAX_OUTPUT_BYTES) -> Dict[str, Any]:
    """Run a command as an argument vector. Never through a shell.

    A bundle id, class pattern, address or path can contain characters that
    change the meaning of a shell program; passing a vector removes the
    question entirely.
    """
    if not argv or timeout <= 0 or max_output_bytes <= 0:
        raise ToolError("command, positive timeout and positive output limit required")
    session = _SESSION.get()
    directory = evidence_dir or (session["directory"] if session else None)
    ident = uuid.uuid4().hex
    started, monotonic = utc_now(), time.monotonic()
    result = {"operationId": ident, "argv": argv,
              "executable": shutil.which(argv[0]), "startedAt": started,
              "timedOut": False, "outputLimitExceeded": False}
    with tempfile.TemporaryDirectory(prefix="memreader-") as temp:
        base = Path(directory).expanduser().resolve() if directory else Path(temp)
        base.mkdir(parents=True, exist_ok=True)
        stdout_path, stderr_path = base / f"{ident}.stdout", base / f"{ident}.stderr"
        with stdout_path.open("xb") as stdout, stderr_path.open("xb") as stderr:
            proc = None
            try:
                proc = subprocess.Popen(argv, stdout=stdout, stderr=stderr, cwd=cwd)
                while proc.poll() is None:
                    if time.monotonic() - monotonic >= timeout:
                        result["timedOut"] = True
                        proc.kill()
                        break
                    if max(os.fstat(stdout.fileno()).st_size,
                           os.fstat(stderr.fileno()).st_size) > max_output_bytes:
                        result["outputLimitExceeded"] = True
                        proc.kill()
                        break
                    time.sleep(0.02)
                proc.wait()
                result["exit"] = proc.returncode
            except OSError as exc:
                result["exit"] = 127
                stderr.write(str(exc).encode())
            finally:
                if proc is not None and proc.poll() is None:
                    # Cancellation belongs to this reader, never the app PID.
                    proc.kill()
                    proc.wait()
        result["outputTruncated"] = False
        for name, path in (("stdout", stdout_path), ("stderr", stderr_path)):
            size = path.stat().st_size
            result[f"{name}Bytes"] = size
            with path.open("rb") as stream:
                result[name] = stream.read(max_output_bytes).decode("utf-8", errors="replace")
            result["outputTruncated"] |= size > max_output_bytes
            result[f"{name}Path"] = str(path) if directory else None
        result["endedAt"] = utc_now()
        result["durationSeconds"] = round(time.monotonic() - monotonic, 6)
    if session is not None:
        session["commands"].append(command_evidence(result))
    return result


def classify_artifact(path: Path) -> Dict[str, Any]:
    """Decide whether a file is safe to hand to an Apple reader, and why not.

    Returns a `status` that is always one of:
      ok | missing | not-a-file | no-permission | empty | too-small |
      unknown-format
    """
    p = Path(path).expanduser()

    if not p.exists():
        return {"status": "missing", "readable": False, "bytes": None,
                "detail": f"{p} does not exist"}
    if p.is_dir():
        return {"status": "not-a-file", "readable": False, "bytes": None,
                "detail": f"{p} is a directory, not a graph"}
    if not p.is_file():
        return {"status": "not-a-file", "readable": False, "bytes": None,
                "detail": f"{p} is not a regular file"}
    if not os.access(p, os.R_OK):
        return {"status": "no-permission", "readable": False, "bytes": None,
                "detail": f"{p} exists but is not readable by this user"}

    size = p.stat().st_size
    if size == 0:
        return {"status": "empty", "readable": False, "bytes": 0,
                "detail": (f"{p} is zero bytes. A reader would report "
                           f"'isn't in the correct format', which is the same "
                           f"message it gives for a corrupt file.")}

    try:
        with p.open("rb") as stream:
            head = stream.read(8)
    except OSError as exc:
        return {"status": "no-permission", "readable": False, "bytes": size,
                "detail": str(exc)}

    magic = next((m for m in GRAPH_MAGICS if head.startswith(m)), None)
    if magic is None:
        return {"status": "unknown-format", "readable": False, "bytes": size,
                "magic": head.hex(),
                "detail": (f"{p} does not begin with a known graph signature "
                           f"({' or '.join(m.decode() for m in GRAPH_MAGICS)}). "
                           f"Treat as not a memory graph.")}

    if size < MIN_GRAPH_BYTES:
        return {"status": "too-small", "readable": False, "bytes": size,
                "magic": magic.decode(),
                "detail": (f"{p} has a valid signature but is only {size} bytes. "
                           f"A truncated graph aborts the Apple readers with "
                           f"SIGABRT (exit {SIGABRT_EXIT}) rather than failing "
                           f"cleanly, so it is rejected here instead.")}

    return {
        "status": "ok", "readable": True, "bytes": size,
        "magic": magic.decode(),
        # Recorded, not required: it tells the caller whether allocation history
        # is likely present, which decides what questions the graph can answer.
        "fullStackHistory": None,
        "historyFormatHint": "container" if magic == b"MEMGRAPH" else "binary-plist",
        "historyAvailability": "unknown; query recorded stacks/events, not file magic",
        "detail": None,
    }


def probe_readable(path: Path, timeout: int = 120) -> Dict[str, Any]:
    """Confirm an Apple reader can actually open the graph.

    `classify_artifact` is a static check and cannot detect truncation past the
    size floor: a graph cut at 200 KB still carries a valid signature and still
    aborts every reader. The only honest test is to try the cheapest reader and
    classify how it fails.

    A reader crash is not proof of corruption. Preserve the signal and error;
    do not repeatedly retry an artifact that reproducibly aborts a reader.
    """
    result = run(["vmmap", "-summary", str(Path(path).expanduser().resolve())], timeout=timeout)

    if result.get("timedOut"):
        return {"probe": "timed-out", "readable": False, "exit": None,
                "detail": f"vmmap did not return within {timeout}s"}
    if died_on_signal(result["exit"]):
        aborted = result["exit"] in (SIGABRT_NEGATIVE, SIGABRT_EXIT)
        return {"probe": "aborted" if aborted else "terminated", "readable": False,
                "exit": result["exit"], "command": command_evidence(result),
                "detail": ("Reader aborted (SIGABRT); corruption or a reader defect is possible. "
                           "Preserve the artifact and diagnostic; do not retry unchanged."
                           if aborted else "Reader terminated by a signal; artifact corruption is not established."),
                "stderr": (result["stderr"] or "")[:300]}
    try:
        checked_output(result)
    except ToolError:
        return {"probe": "rejected", "readable": False, "exit": result["exit"],
                "detail": (result["stderr"] or result["stdout"] or "").strip()[:300]}
    if not re.search(r"^Physical footprint:|^Process:|^====.*Summary", result["stdout"], re.M):
        return {"probe": "unrecognized", "readable": False, "exit": 0,
                "detail": "vmmap returned no recognized report header"}
    return {"probe": "ok", "readable": True, "exit": 0, "detail": None,
            "command": command_evidence(result)}


def require_graph(path: Path, deep: bool = True) -> Dict[str, Any]:
    """classify_artifact, raising on anything a reader should not be given.

    With `deep`, also probes an actual reader, which is the only way to catch a
    large truncated graph before it aborts the real query.
    """
    info = classify_artifact(path)
    if not info["readable"]:
        raise ToolError(f"{info['status']}: {info['detail']}")
    if deep:
        probe = probe_readable(path)
        info["probe"] = probe["probe"]
        if not probe["readable"]:
            raise ToolError(f"{probe['probe']}: {probe['detail']}")
    return info


def leaks_mode_of(args: List[str]) -> str:
    """Which LEAK_FINDING_MODES key an argument list corresponds to."""
    modes = [a.split("=", 1)[0] for a in args]
    for mode in modes:
        if mode in LEAK_FINDING_MODES and not LEAK_FINDING_MODES[mode]:
            return mode
    for a in args:
        head = a.split("=", 1)[0]
        if head in LEAK_FINDING_MODES and head:
            return head
    return ""


def exit_carries_finding(args: List[str]) -> bool:
    """True when this leaks invocation encodes the finding in its exit status."""
    return LEAK_FINDING_MODES.get(leaks_mode_of(args), False)


def interpret_leaks(result: Dict[str, Any], args: List[str]) -> Dict[str, Any]:
    """Separate 'the command worked' from 'leaks were found'.

    These are different facts, and for half of leaks' modes the exit status
    says nothing at all about the second one.
    """
    status, out = result["exit"], result["stdout"]
    mode = leaks_mode_of(args)
    carries = exit_carries_finding(args)

    summary = None
    count = total = None
    for line in out.splitlines():
        if " leaks for " in line and "total leaked bytes" in line:
            summary = line.strip()
            number = r"(?:\d{1,3}(?:,\d{3})+|\d+)"
            match = re.search(rf"(?<![\w,])({number}) leaks for ({number}) total leaked bytes", line)
            if match:
                count, total = (int(s.replace(",", "")) for s in match.groups())
            break

    operation = execution_status(result, (0, 1))
    if re.search(r"\[fatal\]", result.get("stderr") or "", re.I):
        operation = "failed"

    if operation != "ok":
        finding = "unknown"
    elif count is not None and total is not None:
        finding = "leaks-found" if count > 0 else "no-leaks-detected"
    else:
        # This mode's exit status says nothing about leaks and no summary line
        # was printed. Reporting "clean" here would be an invention.
        finding = "unknown"

    return {
        "operation": operation,
        "parseStatus": "recognized" if count is not None and total is not None else "unrecognized",
        "command": command_evidence(result),
        "exit": status,
        "mode": mode or "(plain)",
        "exitCarriesFinding": carries,
        "finding": finding,
        "leakCount": count,
        "leakedBytes": total,
        "summaryLine": summary,
        "stderr": (result["stderr"] or "").strip()[:600],
        "note": (None if carries else
                 f"`leaks {mode}` returns 0 whether or not leaks exist; this "
                 f"verdict comes from the summary line, not the exit status."),
    }


def human_bytes(n: Optional[int]) -> str:
    if n is None:
        return "—"
    for unit in ("B", "KB", "MB", "GB"):
        if abs(n) < 1024 or unit == "GB":
            return f"{n:,.0f} {unit}" if unit == "B" else f"{n:,.1f} {unit}"
        n /= 1024.0
    return str(n)
