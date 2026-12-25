#!/usr/bin/env python3
"""Phase 4 qualification inventory/preflight runner.

Offline checks and explicitly scoped live adapters retain independent fixture evidence.
Live adapters launch only unique owned fixture bundles; deferred cases require reopened scope.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import platform
import re
import shutil
import stat
import subprocess
import sys
import uuid

from macos_phase4_catalog import case_suite
from macos_phase4_live import run_cases
from check_macos_phase4_gate import current_source_inventory
from datetime import datetime, timezone
from pathlib import Path
from typing import Any


ROOT = Path(__file__).resolve().parents[1]
PACKAGE = ROOT / "runtime/macos-driver"
MATRIX = ROOT / "docs/macos-driver/phase-4-plan/acceptance-matrix.json"
SCHEMA = PACKAGE / "Schemas/native-control-v2.schema.json"
DRIVER_CANDIDATES = [PACKAGE / ".build/out/Products/Debug/macos-driver", PACKAGE / ".build/debug/macos-driver"]
FIXTURE_CANDIDATES = [PACKAGE / ".build/out/Products/Debug/macos-driver-fixture", PACKAGE / ".build/debug/macos-driver-fixture"]
DRIVER = next((path for path in DRIVER_CANDIDATES if path.is_file()), DRIVER_CANDIDATES[0])
FIXTURE = next((path for path in FIXTURE_CANDIDATES if path.is_file()), FIXTURE_CANDIDATES[0])
LIVE_SUITES = {"semantic", "input", "text", "composite", "faults", "apps", "environment", "regression"}


def sha256(path: Path) -> str | None:
    if not path.is_file() or path.is_symlink():
        return None
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def private_regular(path: Path) -> bool:
    try:
        info = path.lstat()
    except OSError:
        return False
    return stat.S_ISREG(info.st_mode) and info.st_uid == os.getuid() and info.st_mode & 0o077 == 0 and 0 < info.st_size <= 65_536


def validate_scope(path: Path, suite: str) -> tuple[bool, str]:
    if not private_regular(path):
        return False, "scope file must be a user-owned private regular file"
    try:
        scope = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return False, "scope file is unreadable or invalid JSON"
    required = {"schema", "authorization_id", "allowed_suites", "expires_at"}
    if not isinstance(scope, dict) or not required.issubset(scope) or set(scope) - required - {"reopened_deferred_case_ids", "input_source_ids", "reserved_session", "ime_recipes", "activity_monitor", "observer_benchmark"} or scope.get("schema") != "macos.driver.phase4_scope" \
            or not isinstance(scope.get("authorization_id"), str) or not 0 < len(scope["authorization_id"]) <= 128 \
            or not isinstance(scope.get("allowed_suites"), list) or suite not in scope["allowed_suites"]:
        return False, "scope file does not explicitly authorize this suite"
    suites = scope["allowed_suites"]
    reopened = scope.get("reopened_deferred_case_ids", [])
    if not all(isinstance(item, str) and item in LIVE_SUITES for item in suites) or len(set(suites)) != len(suites) \
            or not isinstance(reopened, list) or not all(isinstance(item, str) and 0 < len(item) <= 128 for item in reopened) \
            or len(set(reopened)) != len(reopened):
        return False, "scope contains malformed suite or reopened-case identities"
    input_sources = scope.get("input_source_ids", [])
    if not isinstance(input_sources, list) or any(not isinstance(item, str) or not 0 < len(item) <= 128 for item in input_sources) or len(set(input_sources)) != len(input_sources):
        return False, "scope input-source identities are malformed"
    try:
        expiry = datetime.fromisoformat(scope["expires_at"].replace("Z", "+00:00"))
    except (AttributeError, TypeError, ValueError):
        return False, "scope expiry is invalid"
    if expiry.tzinfo is None or expiry <= datetime.now(timezone.utc):
        return False, "scope file is expired or lacks a timezone"
    return True, str(scope["authorization_id"])


def readiness_error(doctor: dict, cases: list[dict]) -> str | None:
    """Preflight is diagnostic only; worker checks remain authoritative at dispatch."""
    result = doctor.get("result") if isinstance(doctor, dict) else None
    if not isinstance(result, dict):
        return "native session not ready: malformed_doctor_result"
    state = result.get("native_session")
    if not isinstance(state, dict) or type(state.get("ready")) is not bool or not isinstance(state.get("blockers"), list) or any(not isinstance(x, str) or not x for x in state["blockers"]):
        return "native session not ready: readiness_evidence_missing_or_malformed"
    if state["ready"] is not True or state["blockers"]:
        return "native session not ready: " + ", ".join(state["blockers"] or ["readiness_evidence_inconsistent"])
    observation_only = bool(cases) and all(c["case_id"] == "A01-OP-observe_resolve" for c in cases)
    admission = result.get("mutation_admission")
    if not observation_only and admission != "clear":
        return "native mutation admission blocked: " + str(admission or "admission_evidence_missing")
    return None


def selected_cases(rows: list[dict[str, Any]], suite: str, requested: list[str] | None) -> list[dict[str, Any]]:
    eligible = [] if suite == "offline" else [row for row in rows if suite == "regression" or case_suite(row) == suite]
    if requested:
        if len(requested) != len(set(requested)):
            raise ValueError("case IDs must be unique")
        known = {row["case_id"] for row in rows}
        unknown = sorted(set(requested) - known)
        if unknown:
            raise ValueError("unknown case IDs: " + ", ".join(unknown))
        outside = set(requested) - {row["case_id"] for row in eligible}
        if outside:
            raise ValueError("case IDs are outside the authorized suite: " + ", ".join(sorted(outside)))
        return [row for row in eligible if row["case_id"] in set(requested)]
    return eligible


def pinned_binaries(driver: Path | None, fixture: Path | None) -> tuple[Path, Path]:
    if driver is None or fixture is None or not driver.is_absolute() or not fixture.is_absolute():
        raise ValueError("live qualification requires explicit absolute --driver-binary and --fixture-binary paths")
    paths = (driver.resolve(), fixture.resolve())
    if paths[0].name != "macos-driver" or paths[1].name != "macos-driver-fixture":
        raise ValueError("qualification binaries must have their canonical Swift product names")
    if any(not path.is_file() or not os.access(path, os.X_OK) for path in paths):
        raise ValueError("qualification binary is missing or not executable; build the current package first")
    return paths


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--suite", choices=["offline", *sorted(LIVE_SUITES)], required=True)
    parser.add_argument("--cases", help="comma-separated frozen acceptance-matrix case IDs")
    parser.add_argument("--run-dir", type=Path, required=True, help="must be a new directory path")
    parser.add_argument("--seed", type=int)
    parser.add_argument("--scope-file", type=Path)
    parser.add_argument("--device-plan", type=Path, help="predeclared release OS/device matrix")
    parser.add_argument("--device-configuration", help="exact configuration ID in device plan")
    parser.add_argument("--device-campaign", type=Path, help="completed portable OS/device coverage bundle")
    parser.add_argument("--overhead-campaign", type=Path, help="completed matched observer/capture benchmark")
    parser.add_argument("--activity-campaign", type=Path, help="completed reserved Activity Monitor comparison campaign")
    parser.add_argument("--ime-campaign", type=Path, help="completed reserved IME lifecycle/refusal campaign")
    parser.add_argument("--session-campaign", type=Path, help="completed reserved T07 checkpoints; no transitions performed by import")
    parser.add_argument("--driver-binary", type=Path)
    parser.add_argument("--fixture-binary", type=Path)
    parser.add_argument("--build-scratch-path", type=Path)
    parser.add_argument("--fault-injection", action="store_true", help="explicit test build; faults, composite or regression suite")
    args = parser.parse_args(argv)
    if args.scope_file:
        args.scope_file = args.scope_file.expanduser().absolute()

    device_before = None
    if bool(args.device_plan) != bool(args.device_configuration):
        parser.error("--device-plan and --device-configuration must be supplied together")
    if args.device_plan:
        from macos_phase4_devices import binding
        args.device_plan = args.device_plan.expanduser().absolute()
        try: device_before = binding(args.device_plan, args.device_configuration)
        except (OSError, ValueError, KeyError, TypeError) as error: parser.error(str(error))

    output = args.run_dir.expanduser().absolute()
    if output.exists() or output.is_symlink():
        parser.error("--run-dir must identify a new, not-yet-existing directory")
    output.parent.mkdir(parents=True, exist_ok=True)
    output.mkdir(mode=0o700)
    if output.lstat().st_uid != os.getuid() or output.lstat().st_mode & 0o077:
        parser.error("run directory must be user-owned and private")

    driver, fixture = DRIVER, FIXTURE
    binary_error = None
    if args.build_scratch_path and not args.build_scratch_path.is_absolute():
        binary_error = "--build-scratch-path must be absolute"
    if args.fault_injection and args.suite not in {"faults", "composite", "regression"}:
        binary_error = "fault-injection builds require an explicitly scoped faults, composite or regression suite"
    if args.suite in LIVE_SUITES:
        try: driver, fixture = pinned_binaries(args.driver_binary, args.fixture_binary)
        except ValueError as error: binary_error = str(error)
    input_paths = [MATRIX, SCHEMA]
    if args.device_plan: input_paths.append(args.device_plan)
    if args.suite in LIVE_SUITES:
        input_paths.extend([driver, fixture])
    if args.scope_file:
        input_paths.append(args.scope_file.expanduser().absolute())
    before = current_source_inventory()
    input_hashes = {str(path.relative_to(ROOT) if path.is_relative_to(ROOT) else path): sha256(path) for path in input_paths}
    rows: list[dict[str, Any]] = []
    try:
        matrix = json.loads(MATRIX.read_text(encoding="utf-8"))
        rows = matrix["rows"]
        if not isinstance(rows, list) or any(not isinstance(row, dict) or not {"case_id", "operation", "owner_module", "required", "status"}.issubset(row) for row in rows):
            raise ValueError("acceptance matrix has malformed rows")
        cases = selected_cases(rows, args.suite, args.cases.split(",") if args.cases else None)
    except (OSError, KeyError, json.JSONDecodeError, ValueError) as error:
        cases = []
        preflight_error = str(error)
    else:
        preflight_error = None

    scope_authorization = None
    scope_document: dict[str, Any] = {}
    scope_ok = args.suite not in LIVE_SUITES
    scope_reason = ""
    if args.suite in LIVE_SUITES:
        if args.scope_file is None:
            scope_reason = "live suite requires an explicit --scope-file; no app is launched by this inventory runner"
        else:
            scope_ok, scope_reason = validate_scope(args.scope_file.expanduser().absolute(), args.suite)
            if scope_ok:
                scope_authorization = scope_reason
                scope_document = json.loads(args.scope_file.read_text(encoding="utf-8"))

    required_inputs = [("acceptance matrix", MATRIX), ("schema", SCHEMA)]
    if args.suite in LIVE_SUITES:
        required_inputs.extend([("driver binary", driver), ("fixture binary", fixture)])
    missing_inputs = [name for name, path in required_inputs
                      if input_hashes.get(str(path.relative_to(ROOT) if path.is_relative_to(ROOT) else path)) is None]
    execution = {"command": None, "exit_code": None, "stdout_artifact": None, "stderr_artifact": None}
    inventory: list[dict[str, Any]] = []
    cleanup = {"owned_resources": [], "complete": True}
    if binary_error:
        preflight_error = binary_error
    if preflight_error or missing_inputs or not scope_ok:
        verdict, reason = "blocked", preflight_error or ("missing build inputs: " + ", ".join(missing_inputs) if missing_inputs else scope_reason)
    elif args.suite == "offline":
        swift = shutil.which("swift")
        python = shutil.which("python3")
        commands = []
        if swift:
            commands.append(("offline-swiftpm-suite", [swift, "test", "--package-path", str(PACKAGE)], "swift-test"))
        if python:
            commands.append(("offline-phase4-python-suite", [python, str(ROOT / "tools/run_macos_phase4_python_tests.py")], "python-test"))
        if not swift or not python:
            verdict, reason = "blocked", "required Swift or Python toolchain is unavailable"
        else:
            command_records = []
            for case_id, command, stem in commands:
                try:
                    completed = subprocess.run(command, cwd=ROOT, capture_output=True, text=True, timeout=1800, check=False)
                    stdout, stderr, exit_code = completed.stdout, completed.stderr, completed.returncode
                except subprocess.TimeoutExpired as error:
                    stdout = error.stdout.decode("utf-8", "replace") if isinstance(error.stdout, bytes) else (error.stdout or "")
                    stderr = error.stderr.decode("utf-8", "replace") if isinstance(error.stderr, bytes) else (error.stderr or "")
                    exit_code = 124
                pattern = r"Executed (\d+) tests?" if stem == "swift-test" else r"Ran (\d+) tests?"
                discovered = [int(count) for count in re.findall(pattern, stdout + stderr)]
                test_count = max(discovered, default=0)
                if exit_code == 0 and test_count == 0:
                    exit_code = 2
                    stderr += "\nDiscovery did not establish any executed tests; qualification refused.\n"
                stdout_path, stderr_path = output / f"{stem}.stdout.txt", output / f"{stem}.stderr.txt"
                stdout_path.write_text(stdout, encoding="utf-8"); stderr_path.write_text(stderr, encoding="utf-8")
                os.chmod(stdout_path, 0o600); os.chmod(stderr_path, 0o600)
                command_records.append({"case_id": case_id, "command": command, "exit_code": exit_code,
                                        "stdout_artifact": stdout_path.name, "stderr_artifact": stderr_path.name,
                                        "stdout_sha256": sha256(stdout_path), "stderr_sha256": sha256(stderr_path), "test_count": test_count})
                inventory.append({"case_id": case_id, "required": True,
                                  "status": "pass" if exit_code == 0 else "fail",
                                  "reason": "suite completed" if exit_code == 0 else "suite failed or exceeded its time limit"})
            execution = {"commands": command_records}
            verdict = "pass" if all(record["exit_code"] == 0 for record in command_records) else "fail"
            reason = "offline Swift and Python suites completed" if verdict == "pass" else "one or more offline suites failed or exceeded their time limit"
    else:
        # Preflight TCC without requesting a prompt or launching a fixture.
        try:
            swift = shutil.which("swift")
            if not swift:
                raise ValueError("Swift toolchain unavailable for a source-bound live build")
            command = [swift, "build", "--package-path", str(PACKAGE)]
            if args.build_scratch_path:
                command += ["--scratch-path", str(args.build_scratch_path)]
            if args.fault_injection:
                command += ["-Xswiftc", "-DMACOS_DRIVER_FAULT_INJECTION"]
            location = subprocess.run([*command, "--show-bin-path"], capture_output=True, text=True, timeout=30, check=False)
            expected = Path(location.stdout.strip()).resolve()
            if location.returncode or driver != expected / "macos-driver" or fixture != expected / "macos-driver-fixture":
                raise ValueError("pinned binaries do not match this source-bound build's output directory; no fixture launched")
            built = subprocess.run(command, capture_output=True, text=True, timeout=180, check=False)
            (output / "build.stdout.txt").write_text(built.stdout, encoding="utf-8")
            (output / "build.stderr.txt").write_text(built.stderr, encoding="utf-8")
            for name in ("build.stdout.txt", "build.stderr.txt"):
                os.chmod(output / name, 0o600)
            if built.returncode:
                raise ValueError("source-bound live build failed; no fixture launched")
            if current_source_inventory() != before:
                raise ValueError("source changed during preflight; no fixture launched")
            for path in input_paths:
                key = str(path.relative_to(ROOT) if path.is_relative_to(ROOT) else path)
                if path in (driver, fixture):
                    input_hashes[key] = sha256(path)
                elif input_hashes[key] != sha256(path):
                    raise ValueError("scope or frozen input changed during preflight; no fixture launched")
            execution = {"build_command": command, "build_exit_code": built.returncode}
            doctor = subprocess.run([str(driver), "doctor"], capture_output=True, text=True, timeout=10, check=False)
            (output / "doctor.stdout.json").write_text(doctor.stdout, encoding="utf-8")
            (output / "doctor.stderr.txt").write_text(doctor.stderr, encoding="utf-8")
            for name in ("doctor.stdout.json", "doctor.stderr.txt"):
                os.chmod(output / name, 0o600)
            report = json.loads(doctor.stdout)
            if not isinstance(report, dict) or not isinstance(report.get("result"), dict):
                raise ValueError("doctor returned malformed readiness evidence; no owned fixture launched")
            trusted = report.get("result", {}).get("accessibility_trusted") is True
            importing_session = args.session_campaign is not None and {row["case_id"] for row in cases} == {"A01-REAL-real_session_permissions_transitions"}
            if (doctor.returncode != 0 or not trusted) and not importing_session:
                raise ValueError("Accessibility permission preflight failed; no owned fixture launched")
            importing_only = all(row["case_id"] in {
                "A01-DEFER-os_device_matrix", "A01-DEFER-observer_overhead_latency",
                "A01-DEFER-activity_monitor_comparison", "A01-DEFER-ime_layout_composition",
                "A01-REAL-real_session_permissions_transitions"} for row in cases)
            if not importing_only:
                readiness_issue = readiness_error(report, cases)
                if readiness_issue: raise ValueError(readiness_issue + "; no owned fixture launched")
        except (OSError, ValueError, subprocess.TimeoutExpired) as error:
            verdict, reason = "blocked", str(error)
            inventory = [{"case_id": row["case_id"], "required": row["required"], "status": "blocked", "reason": reason} for row in cases]
        else:
            reopened = set(scope_document.get("reopened_deferred_case_ids", []))
            inventory, cleanup = run_cases(driver, fixture, cases, output, reopened, seed=args.seed, fault_injection=args.fault_injection, device_campaign=args.device_campaign, overhead_campaign=args.overhead_campaign, activity_campaign=args.activity_campaign, ime_campaign=args.ime_campaign, session_campaign=args.session_campaign, session_scope_hash=sha256(args.scope_file) if args.scope_file else None)
            statuses = {case["status"] for case in inventory}
            verdict = "pass" if inventory and statuses == {"pass"} else ("fail" if "fail" in statuses else "blocked")
            reason = "selected live case inventory completed" if verdict == "pass" else "selected cases include failed, deferred, inconclusive or blocked work"
    after = current_source_inventory()
    inputs_after = {str(path.relative_to(ROOT) if path.is_relative_to(ROOT) else path): sha256(path) for path in input_paths}
    if before != after or input_hashes != inputs_after:
        verdict, reason = "fail", "source or built input changed during qualification"
    device_after = None
    if args.device_plan:
        try: device_after = binding(args.device_plan, args.device_configuration)
        except (OSError, ValueError, KeyError, TypeError): pass
        if device_before != device_after:
            verdict, reason = "fail", "device configuration changed during qualification"
    device_binaries = {}
    if device_before and args.suite in LIVE_SUITES and verdict == "pass":
        binary_dir = output / "device-binaries"
        binary_dir.mkdir(mode=0o700)
        for binary in (driver, fixture):
            destination = binary_dir / binary.name
            shutil.copyfile(binary, destination)
            destination.chmod(0o600)
            device_binaries[binary.name] = {"path": str(destination.relative_to(output)), "sha256": sha256(destination)}
    record = {
        "device_binaries": device_binaries,
        "device_binding_before": device_before,
        "device_binding_after": device_after,
        "schema": "macos.driver.phase4_qualification",
        "schema_version": 1,
        "run_id": str(uuid.uuid4()),
        "suite": args.suite,
        "suite_complete": args.suite == "offline" or {row["case_id"] for row in cases} ==
            {row["case_id"] for row in selected_cases(rows, args.suite, None)},
        "seed": args.seed,
        "recorded_at": datetime.now(timezone.utc).isoformat(),
        "host": {"platform": platform.platform(), "machine": platform.machine(), "python": platform.python_version()},
        "scope_authorization_id": scope_authorization,
        "preflight": {"error": preflight_error, "missing_inputs": missing_inputs, "scope_valid": scope_ok},
        "source_hashes_before": before,
        "source_hashes_after": after,
        "preflight_input_hashes": input_hashes,
        "postflight_input_hashes": inputs_after,
        "sources_unchanged": before == after,
        "cases": inventory,
        "execution": execution,
        "cleanup": cleanup,
        "verdict": verdict,
        "reason": reason,
    }
    report = output / "phase4-qualification.json"
    report.write_text(json.dumps(record, sort_keys=True, indent=2) + "\n", encoding="utf-8")
    os.chmod(report, 0o600)
    sys.stdout.write(json.dumps({"run_dir": str(output), "report": str(report), "verdict": verdict, "reason": reason}) + "\n")
    return 0 if verdict in {"pass", "blocked", "unsupported", "not_run"} else 1


if __name__ == "__main__":
    raise SystemExit(main())
