#!/usr/bin/env python3
"""Reduce Phase 4 qualification reports into a conservative, hash-aware gate ledger."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import platform
import stat
import sys
from collections import Counter, defaultdict
from datetime import datetime, timezone
from pathlib import Path
from typing import Any
from macos_phase4_catalog import case_suite
from macos_phase4_unknowns import CONTRACT_ID, PAIRED_CASES, REQUIRED_TESTS, safety_test_errors, target_exit_errors
from macos_phase4_variants import variant_errors
from macos_phase4_live import read_oracle, OracleIncomplete


ROOT = Path(__file__).resolve().parents[1]
MATRIX_PATH = ROOT / "docs/macos-driver/phase-4-plan/acceptance-matrix.json"
PLAN_PATH = ROOT / "docs/macos-driver/phase-4-completion-plan.md"
LEDGER_SCHEMA_PATH = ROOT / "docs/macos-driver/phase-4-qualification.schema.json"
DEFAULT_OUTPUT = ROOT / "docs/macos-driver/phase-4-qualification.json"
SOURCE_SUFFIXES = {".swift", ".py", ".json", ".schema", ".md", ".mjs"}


def digest(path: Path) -> str | None:
    if not path.is_file() or path.is_symlink():
        return None
    hasher = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            hasher.update(block)
    return hasher.hexdigest()


def current_source_inventory() -> dict[str, str]:
    paths = [ROOT / "docs/macos-driver/phase-4-plan/k08-device-contract.md", MATRIX_PATH, PLAN_PATH, LEDGER_SCHEMA_PATH, ROOT / "docs/macos-driver/phase-4-plan/k-expected-unknown-contract.md",
        ROOT / "docs/macos-driver/phase-4-plan/k04-textedit-contract.md", ROOT / "docs/macos-driver/phase-4-plan/k05-finder-contract.md", ROOT / "docs/macos-driver/phase-4-plan/k08-geometry-contract.md", ROOT / "docs/macos-driver/phase-4-plan/k08-replacement-contract.md", ROOT / "docs/macos-driver/phase-4-plan/k08-session-contract.md", ROOT / "docs/macos-driver/phase-4-plan/k08-ime-contract.md", ROOT / "docs/macos-driver/phase-4-plan/k08-activity-contract.md", ROOT / "docs/macos-driver/phase-4-plan/k08-overhead-contract.md", ROOT / "runtime/macos-driver/Package.swift", ROOT / "runtime/macos-driver/README.md",
             ROOT / "evals/macos-driver/phase4/text-cases.json", ROOT / "evals/macos-driver/phase4/text-cases.schema.json"]
    paths.extend(p for p in (ROOT / "docs/macos-driver/phase-4-plan").glob("*.md")
                 if len(p.name) > 2 and p.name[0] in "ABCDEFGHIJKL" and p.name[1] == "-")
    for base in (ROOT / "runtime/macos-driver/Sources", ROOT / "runtime/macos-driver/Tests", ROOT / "runtime/macos-driver/Fixtures",
                 ROOT / "runtime/macos-driver/Schemas", ROOT / "runtime/macos-driver/Examples", ROOT / "runtime/macos-driver/browser/tests",
                 ROOT / "skills/macos-driver", ROOT / "tools"):
        if base.exists():
            paths.extend(p for p in base.rglob("*") if p.is_file() and p.suffix in SOURCE_SUFFIXES
                         and ".build" not in p.parts and not p.is_symlink())
    paths.extend(p for p in (ROOT / "runtime/macos-driver/browser").glob("*") if p.suffix in SOURCE_SUFFIXES)
    result: dict[str, str] = {}
    for path in sorted(set(paths)):
        value = digest(path)
        if value is not None:
            result[str(path.relative_to(ROOT))] = value
    return result


def private_report(path: Path) -> bool:
    try:
        info = path.lstat()
    except OSError:
        return False
    return stat.S_ISREG(info.st_mode) and info.st_uid == os.getuid() and info.st_mode & 0o077 == 0


def load_report(path: Path) -> tuple[dict[str, Any] | None, list[str]]:
    errors: list[str] = []
    if not private_report(path):
        return None, [f"{path}: report must be an owner-only regular file"]
    try:
        report = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as error:
        return None, [f"{path}: unreadable JSON ({error})"]
    if not isinstance(report, dict) or report.get("schema") != "macos.driver.phase4_qualification" \
            or report.get("schema_version") != 1:
        return None, [f"{path}: unsupported report schema"]
    if not isinstance(report.get("cases"), list) or not isinstance(report.get("source_hashes_before"), dict) \
            or not isinstance(report.get("source_hashes_after"), dict):
        errors.append(f"{path}: report is missing cases or source hash maps")
    if report.get("sources_unchanged") is not True \
            or report.get("source_hashes_before") != report.get("source_hashes_after"):
        errors.append(f"{path}: source changed during the run")
    cleanup = report.get("cleanup")
    if not isinstance(cleanup, dict) or cleanup.get("complete") is not True:
        errors.append(f"{path}: cleanup is not confirmed complete")
    host = report.get("host")
    if not isinstance(host, dict) or not host.get("platform") or not host.get("machine"):
        errors.append(f"{path}: host identity is incomplete")
    return report, errors


def module_completion() -> tuple[bool, list[str]]:
    try:
        text = PLAN_PATH.read_text(encoding="utf-8")
    except OSError:
        return False, ["Phase 4 completion plan is unreadable"]
    unfinished: list[str] = []
    in_checklist = False
    for line in text.splitlines():
        if line.strip() == "## 4. Phases and module checklist":
            in_checklist = True
            continue
        if in_checklist and line.startswith("## "):
            break
        if in_checklist and line.strip().startswith("- [ ] "):
            unfinished.append(line.strip()[6:])
    return not unfinished, unfinished


def artifact_errors(case: dict[str, Any], report_path: Path) -> list[str]:
    errors: list[str] = []
    artifacts = case.get("artifacts")
    if not isinstance(artifacts, list) or not artifacts:
        return ["case has no integrity-bound oracle artifacts"]
    for item in artifacts:
        if not isinstance(item, dict) or not isinstance(item.get("path"), str) or not isinstance(item.get("sha256"), str):
            errors.append("case contains a malformed artifact record")
            continue
        path = (report_path.parent / item["path"]).resolve()
        if not path.is_relative_to(report_path.parent.resolve()):
            errors.append("artifact path escapes its report directory")
            continue
        actual = digest(path)
        if not private_report(path):
            errors.append(f"artifact is not an owner-only regular file: {item['path']}")
        if actual is None or actual != item["sha256"]:
            errors.append(f"artifact is missing or has a hash mismatch: {item['path']}")
    if case.get("oracle_independent") is not True:
        errors.append("case does not declare an independent application oracle")
    if case.get("case_id", "").startswith(("A01-OP-", "A01-NEG-")):
        oracles = [item for item in artifacts if isinstance(item, dict) and isinstance(item.get("path"), str)
                   and Path(item["path"]).name == "oracle.jsonl"]
        run_id = case.get("oracle_run_id")
        bundle = case.get("fixture_bundle")
        if len(oracles) != 1 or not isinstance(run_id, str) or not run_id or not isinstance(bundle, str) or not bundle.startswith("ai.puppetmaster.phase4.run"):
            errors.append("owned fixture oracle/run identity is missing or ambiguous")
        else:
            path = (report_path.parent / oracles[0]["path"]).resolve()
            if not path.is_relative_to(report_path.parent.resolve()):
                errors.append("oracle escapes report directory")
            else:
                try: read_oracle(path, run_id, case["case_id"])
                except (OSError, OracleIncomplete): errors.append("fixture oracle is malformed, truncated or belongs to another run/case")
    errors.extend(variant_errors(case))
    errors.extend(target_exit_errors(case, report_path))
    from macos_phase4_textedit import evidence_errors
    errors.extend(evidence_errors(case, report_path))
    from macos_phase4_finder import evidence_errors as finder_evidence_errors
    errors.extend(finder_evidence_errors(case, report_path))
    from macos_phase4_geometry import evidence_errors as geometry_evidence_errors
    errors.extend(geometry_evidence_errors(case, report_path))
    from macos_phase4_replacement import evidence_errors as replacement_evidence_errors
    errors.extend(replacement_evidence_errors(case, report_path))
    from macos_phase4_devices import evidence_errors as device_evidence_errors
    errors.extend(device_evidence_errors(case, report_path))
    from macos_phase4_overhead import evidence_errors as overhead_evidence_errors
    errors.extend(overhead_evidence_errors(case, report_path))
    from macos_phase4_activity import evidence_errors as activity_evidence_errors
    errors.extend(activity_evidence_errors(case, report_path))
    from macos_phase4_ime import evidence_errors as ime_evidence_errors
    errors.extend(ime_evidence_errors(case, report_path))
    from macos_phase4_session import evidence_errors as session_evidence_errors
    errors.extend(session_evidence_errors(case, report_path))
    return errors


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--report", action="append", type=Path, default=[], help="qualification report; repeat per suite")
    parser.add_argument("--output", type=Path, default=DEFAULT_OUTPUT)
    args = parser.parse_args(argv)

    try:
        matrix = json.loads(MATRIX_PATH.read_text(encoding="utf-8"))
        rows = matrix["rows"]
        if matrix.get("matrix_id") != "macos-driver-phase-4-A01" or matrix.get("version") != 1 or not isinstance(rows, list):
            raise ValueError("acceptance matrix is not a frozen row list")
    except (OSError, KeyError, json.JSONDecodeError, ValueError) as error:
        parser.error(f"cannot load frozen Phase 4 matrix: {error}")

    required_ids = {row["case_id"] for row in rows if row.get("required") is True}
    errors: list[str] = []
    reports: list[tuple[Path, dict[str, Any]]] = []
    invalid_reports: set[Path] = set()
    for raw_path in args.report:
        path = raw_path.expanduser().absolute()
        report, report_errors = load_report(path)
        errors.extend(report_errors)
        if report_errors:
            invalid_reports.add(path)
        if report is not None:
            reports.append((path, report))

    seen: dict[str, list[tuple[Path, dict[str, Any]]]] = defaultdict(list)
    for path, report in reports:
        for case in report.get("cases", []):
            if not isinstance(case, dict) or not isinstance(case.get("case_id"), str):
                errors.append(f"{path}: malformed case record")
                continue
            if case["case_id"] not in {row["case_id"] for row in rows}:
                if report.get("suite") == "offline" and case["case_id"].startswith("offline-"):
                    continue
                errors.append(f"{path}: unknown case ID {case['case_id']}")
                continue
            row = next(row for row in rows if row["case_id"] == case["case_id"])
            if report.get("suite") == "offline" or (report.get("suite") != "regression" and case_suite(row) != report.get("suite")):
                errors.append(f"{path}: matrix case is outside this suite: {case['case_id']}")
                continue
            seen[case["case_id"]].append((path, case))

    passed: set[str] = set()
    case_status: dict[str, str] = {}
    for case_id in sorted(required_ids):
        matches = seen.get(case_id, [])
        if not matches:
            case_status[case_id] = "missing"
            continue
        if any(count > 1 for count in Counter(str(path) for path, _ in matches).values()):
            case_status[case_id] = "duplicate"
            errors.append(f"{case_id}: duplicate case within one report")
            continue
        statuses = {case.get("status") for _, case in matches}
        if statuses != {"pass"}:
            case_status[case_id] = "fail" if "fail" in statuses else "inconclusive" if "inconclusive" in statuses else "blocked"
            continue
        issues = []
        for path, case in matches:
            issues.extend(f"{path} [{case_id}]: {issue}" for issue in artifact_errors(case, path))
        if not issues:
            passed.add(case_id)
            case_status[case_id] = "pass"
        else:
            case_status[case_id] = "invalid_evidence"
            errors.extend(issues)

    implementation_complete, unfinished_modules = module_completion()
    if not reports:
        errors.append("no qualification reports were supplied")
    if unfinished_modules:
        errors.append("implementation modules remain unchecked: " + ", ".join(unfinished_modules))
    hosts = {(report.get("host", {}).get("platform"), report.get("host", {}).get("machine")) for _, report in reports}
    if len(hosts) > 1:
        errors.append("qualification reports do not describe one consistent host/build environment")
    current_hashes = current_source_inventory()
    def hashes_match_current(report: dict[str, Any]) -> bool:
        # A report must bind the entire inventory, rather than a caller-chosen subset.
        if report.get("source_hashes_after") != current_hashes:
            return False
        inputs = report.get("preflight_input_hashes")
        if report.get("suite") != "offline":
            if not isinstance(inputs, dict) or inputs != report.get("postflight_input_hashes"):
                return False
            binary_paths = [path for path in inputs if Path(path).name in {"macos-driver", "macos-driver-fixture"}]
            if len(binary_paths) != 2 or report.get("execution", {}).get("build_exit_code") != 0:
                return False
            for raw_path in binary_paths:
                path = Path(raw_path)
                actual = digest(path if path.is_absolute() else ROOT / path)
                if actual is None or actual != inputs[raw_path]:
                    return False
        return True

    exact_current_hashes = all(hashes_match_current(report) for _, report in reports)
    if reports and not exact_current_hashes:
        errors.append("one or more reports do not match the current source inventory")

    # The count is a current qualification count, not a historical pass count.
    # Global gate errors alone must not leave stale/unclean rows labeled passed.
    invalid_reports.update(path for path, report in reports if not hashes_match_current(report))
    for case_id in list(passed):
        if any(path in invalid_reports for path, _ in seen[case_id]):
            passed.remove(case_id)
            case_status[case_id] = "invalid_evidence"

    all_cases_pass = required_ids == passed
    suites = {report.get("suite"): report for _, report in reports}
    def offline_report_passes(path: Path, report: dict[str, Any]) -> bool:
        if report.get("suite") != "offline" or report.get("verdict") != "pass":
            return False
        commands = report.get("execution", {}).get("commands", [])
        if {record.get("case_id") for record in commands} != {"offline-swiftpm-suite", "offline-phase4-python-suite"} or len(commands) != 2:
            return False
        for record in commands:
            if record.get("exit_code") != 0 or not isinstance(record.get("test_count"), int) or record["test_count"] <= 0:
                return False
            for kind in ("stdout", "stderr"):
                artifact = (path.parent / record.get(kind + "_artifact", "")).resolve()
                if not artifact.is_relative_to(path.parent.resolve()) or digest(artifact) != record.get(kind + "_sha256"):
                    return False
        return True
    offline_pass = any(offline_report_passes(path, report) for path, report in reports)
    safety_reports = []
    for path, report in reports:
        if path in invalid_reports or not offline_report_passes(path, report):
            continue
        command = next(c for c in report["execution"]["commands"] if c["case_id"] == "offline-swiftpm-suite")
        try:
            output = (path.parent / command["stdout_artifact"]).read_text(encoding="utf-8")
        except (OSError, UnicodeError):
            continue
        if not safety_test_errors(output):
            safety_reports.append(str(path))
    unknown_safety_qualified = bool(safety_reports)
    if not unknown_safety_qualified:
        errors.append("expected-unknown safety contract lacks a current complete offline proof set")
        for case_id in PAIRED_CASES & passed:
            passed.remove(case_id)
            case_status[case_id] = "missing_offline_safety_evidence"
    all_cases_pass = required_ids == passed
    expected_unknown_safety = {
        "contract_id": CONTRACT_ID,
        "status": "qualified_offline" if unknown_safety_qualified else "missing_current_evidence",
        "required_tests": [suite + "/" + method for suite, method in REQUIRED_TESTS],
        "evidence_reports": safety_reports,
        "application_acceptance": "not_established",
        "runtime_fences_affected": False,
    }
    semantic_pass = all(case_status.get(case_id) == "pass" for case_id in required_ids
                        if next(row for row in rows if row["case_id"] == case_id).get("owner_module", "")[:1] in "BCDE")
    def suite_has_complete_pass(name: str) -> bool:
        expected = {row["case_id"] for row in rows if name == "regression" or case_suite(row) == name}
        return any(report.get("suite") == name and report.get("verdict") == "pass"
                   and report.get("suite_complete") is True
                   and {case.get("case_id") for case in report["cases"]} == expected for _, report in reports)
    live_pass = all(suite_has_complete_pass(name)
                    for name in ("semantic", "input", "text", "composite", "faults", "apps", "environment", "regression"))
    phase4_complete = implementation_complete and offline_pass and all_cases_pass and live_pass and exact_current_hashes and not errors

    qualified_evidence = bool(reports) and exact_current_hashes and not any(
        not error.startswith("implementation modules remain unchecked:") for error in errors)

    ledger = {
        "schema": "macos.driver.phase4_gate",
        "schema_version": 1,
        "recorded_at": datetime.now(timezone.utc).isoformat(),
        "matrix_id": matrix.get("matrix_id"),
        "current_environment": {"platform": platform.platform(), "machine": platform.machine()},
        "current_source_hashes": current_hashes,
        "reports": [{"path": str(path), "sha256": digest(path), "suite": report.get("suite"),
                     "verdict": report.get("verdict")} for path, report in reports],
        "case_status": case_status,
        "expected_unknown_safety": expected_unknown_safety,
        "required_case_count": len(required_ids),
        "required_cases_passed": len(passed),
        "implementation_complete": implementation_complete,
        "scoped_semantics_qualified": semantic_pass and offline_pass and qualified_evidence,
        "native_route_qualified": live_pass and all_cases_pass and qualified_evidence,
        "real_apps_qualified": qualified_evidence and all(suite_has_complete_pass(name) for name in ("apps", "regression")),
        "phase4_complete": phase4_complete,
        "release_ready": False,
        "unfinished_modules": unfinished_modules,
        "errors": errors,
    }
    output = args.output.expanduser().absolute()
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(json.dumps(ledger, sort_keys=True, indent=2) + "\n", encoding="utf-8")
    os.chmod(output, 0o600)
    sys.stdout.write(json.dumps({"ledger": str(output), "phase4_complete": phase4_complete,
                                 "implementation_complete": implementation_complete,
                                 "required_cases_passed": len(passed), "required_case_count": len(required_ids),
                                 "blockers": len(errors) + len(unfinished_modules)}) + "\n")
    return 0 if phase4_complete else 2


if __name__ == "__main__":
    raise SystemExit(main())
