#!/usr/bin/env python3
"""Deterministic result classification and owned-resource cleanup for macOS driver fixtures."""

from __future__ import annotations

import argparse
import json
import platform
import hashlib
import tempfile
import subprocess
import sys
import uuid
from dataclasses import dataclass
from datetime import datetime, timezone
from enum import Enum
from pathlib import Path
from typing import Any


class Verdict(str, Enum):
    PASS = "pass"
    FAIL = "fail"
    BLOCKED = "blocked"
    UNSUPPORTED = "unsupported"
    INCONCLUSIVE = "inconclusive"
    NOT_RUN = "not_run"


class FaultSchedule:
    """Repeatable ordered cut points consumed by fixture adapters."""

    VALID = {"after_intent", "before_dispatch", "after_dispatch", "before_receipt", "after_receipt"}

    def __init__(self, cuts: list[str]) -> None:
        if any(cut not in self.VALID for cut in cuts):
            raise ValueError("unknown fixture fault cut")
        self._cuts = list(cuts)
        self._cursor = 0

    def trigger(self, cut: str) -> bool:
        if self._cursor < len(self._cuts) and self._cuts[self._cursor] == cut:
            self._cursor += 1
            return True
        return False

    @property
    def remaining(self) -> list[str]:
        return self._cuts[self._cursor:]


@dataclass(frozen=True)
class Classification:
    verdict: Verdict
    reason: str


def classify(*, ready: bool, supported: bool, expected: str | None,
             driver: str | None, oracle: str | None, not_run: bool = False) -> Classification:
    if not_run:
        return Classification(Verdict.NOT_RUN, "case was declared but not executed")
    if not ready:
        return Classification(Verdict.BLOCKED, "required prerequisite unavailable")
    if not supported:
        return Classification(Verdict.UNSUPPORTED, "operation is outside the advertised route")
    if expected is None or driver is None or oracle is None:
        return Classification(Verdict.INCONCLUSIVE, "expected, driver, or independent oracle result is missing")
    if driver != expected:
        return Classification(Verdict.FAIL, "driver result differs from expected behavior")
    if oracle != expected:
        return Classification(Verdict.FAIL, "independent oracle disagrees with expected behavior")
    return Classification(Verdict.PASS, "driver and independent oracle agree")


class OwnedResourceLedger:
    """Tracks only child processes spawned by this harness instance."""

    def __init__(self) -> None:
        self._children: list[tuple[str, subprocess.Popen[bytes]]] = []

    def add_process(self, name: str, process: subprocess.Popen[bytes]) -> None:
        self._children.append((name, process))

    def cleanup(self, timeout: float = 2.0) -> list[dict[str, Any]]:
        results = []
        for name, process in reversed(self._children):
            if process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=timeout)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait(timeout=timeout)
            results.append({"name": name, "pid": process.pid, "returncode": process.returncode, "stopped": process.poll() is not None})
        self._children.clear()
        return results


class FixtureRun:
    """Private scratch root and process cleanup scope for one fixture case."""

    def __init__(self, case_id: str) -> None:
        self.case_id = case_id
        self._temporary = tempfile.TemporaryDirectory(prefix="macos-driver-fixture-")
        self.root = Path(self._temporary.name).resolve()
        self.ledger = OwnedResourceLedger()
        self.artifacts: list[Path] = []
        self._closed = False

    def path(self, name: str) -> Path:
        candidate = (self.root / name).resolve()
        if candidate != self.root and self.root not in candidate.parents:
            raise ValueError("fixture artifact path escapes the owned scratch root")
        candidate.parent.mkdir(parents=True, exist_ok=True)
        return candidate

    def register_artifact(self, path: Path) -> None:
        resolved = path.resolve()
        if self.root not in resolved.parents:
            raise ValueError("only files inside the owned scratch root can be registered")
        self.artifacts.append(resolved)

    def cleanup(self) -> dict[str, Any]:
        if self._closed:
            return {"case_id": self.case_id, "stopped_processes": [], "removed_scratch": True}
        stopped = self.ledger.cleanup()
        self._temporary.cleanup()
        self._closed = True
        return {"case_id": self.case_id, "stopped_processes": stopped,
                "removed_scratch": not self.root.exists(), "registered_artifact_count": len(self.artifacts)}


def build_record(*, case_id: str, classification: Classification, ready: bool,
                 supported: bool, expected: str | None, driver: str | None,
                 oracle: str | None, artifacts: list[str], cleanup: list[dict[str, Any]],
                 driver_version: str, fixture_version: str) -> dict[str, Any]:
    return {
        "schema": "macos.driver.fixture_result",
        "schema_version": 1,
        "case_id": case_id,
        "run_id": str(uuid.uuid4()),
        "recorded_at": datetime.now(timezone.utc).isoformat(),
        "host": {"platform": platform.platform(), "machine": platform.machine(), "python": platform.python_version()},
        "versions": {"driver": driver_version, "fixture": fixture_version, "harness_sha256": hashlib.sha256(Path(__file__).read_bytes()).hexdigest()},
        "prerequisites": {"ready": ready, "supported": supported},
        "expected": expected,
        "driver_result": driver,
        "oracle_result": oracle,
        "verdict": classification.verdict.value,
        "reason": classification.reason,
        "artifacts": artifacts,
        "cleanup": cleanup,
    }


def main(argv: list[str] | None = None) -> int:
    import subprocess, sys
    arguments = sys.argv[1:] if argv is None else argv
    if arguments and arguments[0] == "browser-qualify":
        runner = Path(__file__).resolve().parents[1] / "runtime/macos-driver/browser/tests/qualification.py"
        return subprocess.run([sys.executable, str(runner), *arguments[1:]]).returncode
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("classify", nargs="?", choices=["classify"], default="classify")
    parser.add_argument("--case-id", required=True)
    parser.add_argument("--expected")
    parser.add_argument("--driver")
    parser.add_argument("--oracle")
    parser.add_argument("--ready", action="store_true")
    parser.add_argument("--supported", action="store_true")
    parser.add_argument("--not-run", action="store_true")
    parser.add_argument("--driver-version", default="unknown")
    parser.add_argument("--fixture-version", default="unknown")
    parser.add_argument("--artifact", action="append", default=[])
    parser.add_argument("--out", type=Path)
    args = parser.parse_args(argv)
    classification = classify(ready=args.ready, supported=args.supported, expected=args.expected,
                              driver=args.driver, oracle=args.oracle, not_run=args.not_run)
    record = build_record(case_id=args.case_id, classification=classification, ready=args.ready,
                          supported=args.supported, expected=args.expected, driver=args.driver,
                          oracle=args.oracle, artifacts=args.artifact, cleanup=[],
                          driver_version=args.driver_version, fixture_version=args.fixture_version)
    encoded = json.dumps(record, sort_keys=True, indent=2) + "\n"
    if args.out:
        args.out.parent.mkdir(parents=True, exist_ok=True)
        args.out.write_text(encoded, encoding="utf-8")
    else:
        sys.stdout.write(encoded)
    return 0 if classification.verdict in (Verdict.PASS, Verdict.BLOCKED, Verdict.UNSUPPORTED, Verdict.NOT_RUN) else 1


if __name__ == "__main__":
    raise SystemExit(main())
