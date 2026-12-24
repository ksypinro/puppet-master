"""Owned-fixture Phase 4 adapters. No fixture oracle location is passed to the driver."""
from __future__ import annotations

import hashlib
from contextlib import closing
import json
import os
from pathlib import Path
import plistlib
import secrets
import shutil
import sqlite3
import stat
import subprocess
import tempfile
import threading
import time
import uuid
from typing import Any

from macos_phase4_variants import REQUIRED_VARIANTS, variant_errors

# A journal is the only record that can settle an uncertain action, so it must outlive
# macOS temporary-file cleanup and reboots. Everything else a case owns stays in scratch:
# it is disposable, and fault hooks only accept barriers under the temporary directory.
JOURNAL_ROOT = Path.home() / "Library/Application Support/PuppetMaster/p4-journals"
SOCKET_PATH_LIMIT = 102  # sockaddr_un holds 104 bytes; NativeIPC keeps one spare plus NUL.

FAULT_CASES = {"A01-NEG-crash_after_possible_dispatch", "A01-NEG-cleanup_after_cancel", "A01-NEG-policy_denial", "A01-OP-cancel", "A01-OP-reconcile", "A01-NEG-focus_geometry_interference"}
FAULT_BUILD_CASES = FAULT_CASES | {"A01-OP-scroll_reveal", "A01-OP-menu_modal", "A01-OP-standard_drag"}

APP_CASES = {"A01-REAL-replacement_races_real_apps", "A01-REAL-calculator_expression", "A01-REAL-textedit_create_save", "A01-REAL-finder_create_rename_open"}

SUPPORTED_CASES = {
    "A01-DEFER-os_device_matrix",
    "A01-DEFER-observer_overhead_latency",
    "A01-DEFER-activity_monitor_comparison",
    "A01-DEFER-ime_layout_composition",
    "A01-REAL-real_session_permissions_transitions", "A01-REAL-display_input_geometry_hardware", "A01-OP-observe_resolve", "A01-OP-press", "A01-OP-ensure_boolean",
    "A01-OP-numeric_value", "A01-OP-replace", "A01-OP-foreground_move_click",
    "A01-OP-insert", "A01-OP-append", "A01-OP-focus", "A01-OP-text_range_selection", "A01-OP-key_hotkey", "A01-OP-clipboard_paste",
    "A01-NEG-disabled_readonly_secure", "A01-NEG-duplicate_key_changed_payload",
    "A01-NEG-unsupported_optional_input_variants", "A01-NEG-same_instance_replaced",
    "A01-NEG-incomplete_tree_ambiguity",
} | FAULT_BUILD_CASES | APP_CASES


class CaseBlocked(Exception):
    pass


class CaseUnsupported(Exception):
    pass


class OracleIncomplete(Exception):
    pass


def read_oracle(path: Path, run_id: str, case_id: str) -> list[dict[str, Any]]:
    if not path.is_file() or path.is_symlink() or path.stat().st_size > 8 * 1024 * 1024:
        raise OracleIncomplete("missing, unsafe or oversized independent oracle")
    data = path.read_bytes()
    if not data or not data.endswith(b"\n"):
        raise OracleIncomplete("empty or truncated oracle")
    try:
        events = [json.loads(line) for line in data.splitlines()]
        for index, event in enumerate(events, 1):
            if not isinstance(event, dict) or event.get("schema") != "macos.driver.fixture_oracle" \
                    or type(event.get("schema_version")) is not int or event.get("schema_version") != 1 or event.get("run_id") != run_id \
                    or event.get("case_id") != case_id or type(event.get("sequence")) is not int or event.get("sequence") != index \
                    or event.get("truncated", False) is not False \
                    or not isinstance(event.get("instance_id"), str) or not event["instance_id"]:
                raise OracleIncomplete("oracle identity or sequence mismatch")
    except (ValueError, UnicodeError) as error:
        raise OracleIncomplete("malformed oracle JSON") from error
    return events


def assert_effect(events: list[dict[str, Any]], baseline: int, operation: str, value: str, instance: str | None = None) -> None:
    if type(baseline) is not int or baseline < 0 or baseline > len(events):
        raise OracleIncomplete("invalid oracle baseline")
    effects = [event for event in events[baseline:] if event.get("operation") not in {"instance", "input_event", "focus", "text_selection", "viewport"}]
    if len(effects) != 1 or effects[0].get("operation") != operation or effects[0].get("value") != value or (instance is not None and effects[0].get("instance_id") != instance):
        raise AssertionError("independent oracle saw a missing, duplicate or wrong-target model effect")


def assert_text_effect(events, baseline, text, caret, instance):
    suffix = events[baseline:]
    models = [e for e in suffix if e.get("operation") in {"model_text_changed", "draft_changed", "plain_text_changed"}]
    if len(models) != 1 or models[0].get("instance_id") != instance or models[0].get("control_id") != "fixture.text-view" or models[0].get("value") != text:
        raise AssertionError("independent text model saw missing, duplicate or wrong-target edit")
    selections = [e for e in suffix if e.get("operation") == "text_selection" and e.get("instance_id") == instance and e.get("control_id") == "fixture.text-view"]
    if not selections or selections[-1].get("value") != f"{caret}:0":
        raise OracleIncomplete("independent text selection has not confirmed the final caret")


def attribute(node: dict[str, Any], name: str) -> dict[str, Any] | None:
    return next((item.get("value") for item in node.get("attributes", [])
                 if item.get("name") == name and item.get("availability") == "available"), None)


def driver_environment(state: Path) -> dict[str, str]:
    environment = {key: value for key, value in os.environ.items()
                   if not key.startswith("MACOS_DRIVER_FIXTURE_")}
    environment["MACOS_DRIVER_STATE_DIR"] = str(state)
    environment["MACOS_DRIVER_BROWSER_CONSENT"] = "deny"  # Nobody is there to answer an alert.
    return environment


def journal_root_error() -> str | None:
    """Why no journal can be allocated, or None. Creates the private root if needed."""
    longest = JOURNAL_ROOT / ("0" * 8) / "native-control.sock"
    if len(os.fsencode(longest)) > SOCKET_PATH_LIMIT:
        return "durable journal path is too long for the driver's local sockets: " + str(JOURNAL_ROOT)
    try:
        JOURNAL_ROOT.mkdir(mode=0o700, parents=True, exist_ok=True)
        info = JOURNAL_ROOT.lstat()
    except OSError as error:
        return "durable journal root is unavailable: " + str(error)
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
        return "durable journal root must be a private directory owned by this user: " + str(JOURNAL_ROOT)
    return None


def new_journal() -> Path:
    problem = journal_root_error()
    if problem:
        raise CaseBlocked(problem)
    while True:
        path = JOURNAL_ROOT / secrets.token_hex(4)
        try:
            path.mkdir(mode=0o700)
            return path
        except FileExistsError:
            continue


class FixtureSession:
    def __init__(self, driver: Path, fixture: Path, case_dir: Path, case_id: str):
        self.driver, self.case_dir, self.case_id = driver, case_dir, case_id
        self.run_id = str(uuid.uuid4())
        self.bundle = "ai.puppetmaster.phase4.run" + uuid.uuid4().hex
        self.journal = new_journal()
        self.scratch = Path(tempfile.mkdtemp(prefix="p4-"))
        manifest = self.case_dir / "owned-resources.json"
        manifest.write_text(json.dumps({"scratch": str(self.scratch), "journal": str(self.journal), "run_id": self.run_id, "case_id": self.case_id}) + "\n")
        manifest.chmod(0o600)
        self.oracle = self.scratch / "oracle.jsonl"
        self.command_dir = self.scratch / "fixture-commands"
        self.environment = driver_environment(self.journal)
        self.process: subprocess.Popen[bytes] | None = None
        self.fixture = fixture
        self.variants: list[dict[str, Any]] = []
        self.calls = 0
        self.calls_lock = threading.Lock()
        self.service_started = False
        self.owned_files: list[Any] = []

    def launch(self) -> None:
        self.command_dir.mkdir(mode=0o700)
        app = self.scratch / "Phase4Fixture.app"
        binary = app / "Contents/MacOS/phase4-fixture"
        binary.parent.mkdir(parents=True, mode=0o700)
        shutil.copy2(self.fixture, binary)
        binary.chmod(0o700)
        (app / "Contents/Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": self.bundle, "CFBundleExecutable": binary.name,
            "CFBundleName": "Phase4Fixture", "CFBundlePackageType": "APPL", "LSUIElement": False,
        }))
        environment = dict(self.environment)
        environment.update(MACOS_DRIVER_FIXTURE_ORACLE_PATH=str(self.oracle),
                           MACOS_DRIVER_FIXTURE_RUN_ID=self.run_id, MACOS_DRIVER_FIXTURE_CASE_ID=self.case_id,
                           MACOS_DRIVER_FIXTURE_COMMAND_DIR=str(self.command_dir))
        stdout = (self.case_dir / "fixture.stdout").open("wb")
        stderr = (self.case_dir / "fixture.stderr").open("wb")
        self.owned_files.extend([stdout, stderr])
        # Keep an unresolved owned fixture available when the invoking shell exits.
        # Normal cleanup still terminates this exact Popen child.
        self.process = subprocess.Popen([str(binary)], env=environment, stdout=stdout, stderr=stderr,
                                        start_new_session=True)
        deadline = time.monotonic() + 10
        while time.monotonic() < deadline:
            if self.process.poll() is not None:
                raise CaseBlocked("owned fixture exited before readiness")
            if self.oracle.exists():
                events = read_oracle(self.oracle, self.run_id, self.case_id)
                if any(event.get("operation") == "instance" for event in events):
                    # Activation is owned fixture setup; task actions use driver requests below.
                    subprocess.run(["/usr/bin/osascript", "-e", f'tell application id "{self.bundle}" to activate'],
                                   check=True, capture_output=True, timeout=5)
                    return
            time.sleep(0.05)
        raise CaseBlocked("owned fixture did not publish its independent readiness event")

    def request(self, operation: str, payload: dict[str, Any], *, allow_error: bool = False) -> dict[str, Any]:
        with self.calls_lock:
            self.calls += 1
            call_number = self.calls
        profile = operation.startswith("profile.native.")
        envelope = {"schema": "macos.driver.request" if profile else "macos.driver.native_request",
                    "schema_version": 1 if profile else 2,
                    "request_id": str(uuid.uuid4()), "operation": operation, "payload": payload}
        encoded = json.dumps(envelope, allow_nan=False)
        stem = self.case_dir / f"driver-{call_number:03d}"
        stem.with_suffix(".request.json").write_text(encoded + "\n")
        result = subprocess.run([str(self.driver), "request", "--stdin"], input=encoded, text=True,
                                capture_output=True, env=self.environment, timeout=12)
        stem.with_suffix(".stdout.json").write_text(result.stdout)
        stem.with_suffix(".stderr.txt").write_text(result.stderr)
        try:
            response = json.loads(result.stdout)
        except ValueError as error:
            raise OracleIncomplete("driver returned incomplete JSON") from error
        if result.returncode and not allow_error:
            raise CaseBlocked("driver refused the case preconditions (" + str(response.get("result", {}).get("code", "unknown")) + "); inspect retained response")
        return response

    def observe(self) -> dict[str, Any]:
        assert self.process is not None
        self.service_started = True
        deadline = time.monotonic() + 5
        while True:
            payload = {"bundle_id": self.bundle, "pid": self.process.pid,
                "include_values": True, "max_nodes": 1500, "max_depth": 24}
            if getattr(self, "window_title", None):
                payload["window_title"] = self.window_title
            result = self.request("native.observe", payload, allow_error=True)["result"]
            if result.get("code") != "OBSERVATION_UNAVAILABLE" or time.monotonic() >= deadline:
                break
            time.sleep(.05)
        if result.get("code"):
            raise CaseBlocked("native.observe refused: " + str(result["code"]) + ": " + str(result.get("message", "")))
        if result.get("coverage", {}).get("verdict") != "unique":
            raise CaseBlocked("fixture observation lacks complete bounded coverage")
        return result

    def node(self, observation: dict[str, Any], identifier: str) -> dict[str, Any]:
        nodes = [node for node in observation["nodes"] if attribute(node, "AXIdentifier") == {"type": "string", "value": identifier}]
        if len(nodes) != 1 or not nodes[0].get("ref"):
            raise CaseBlocked("fixture control does not resolve uniquely with a live reference: " + identifier)
        return nodes[0]

    def action(self, node: dict[str, Any], kind: str, **fields: Any) -> dict[str, Any]:
        foreground = kind in {"move", "click", "key", "hotkey", "drag", "scroll"}
        payload = {"kind": kind, "ref": node["ref"], "idempotency_key": str(uuid.uuid4()),
                   "timeout_ms": 5000, "delivery": {"delivery": "foreground_input" if foreground else "semantic_ax",
                                                   "allow_foreground": foreground}, **fields}
        result = self.request("native.action", payload)["result"]
        return result

    def command(self, kind: str, instance: str) -> str:
        if kind not in {"resource_idle", "resource_cpu_one", "resource_cpu_two", "resource_memory", "ime_snapshot", "replace_control", "replace_window", "focus_other", "edit_draft", "move_geometry", "noop", "reject_model", "snapshot_clipboard",
                        "calibration_next", "calibration_shift", "calibration_snapshot", "drag_reset", "drag_reject", "drag_occlude", "drag_move_source", "drag_move_destination", "drag_snapshot", "menu_normal", "menu_delayed", "menu_unknown", "menu_replace_window", "scroll_reset", "scroll_freeze", "scroll_ambiguous", "scroll_end", "scroll_replace", "scroll_snapshot"}:
            raise ValueError("unknown fixture-only command")
        command_id = str(uuid.uuid4())
        path = self.command_dir / (command_id + ".pending")
        path.write_text(json.dumps({"id": command_id, "instance_id": instance, "kind": kind}) + "\n")
        path.chmod(0o600)
        path.replace(self.command_dir / "command.json")
        return command_id

    def events(self) -> list[dict[str, Any]]:
        return read_oracle(self.oracle, self.run_id, self.case_id)

    def resources(self, retained: bool) -> list[dict[str, Any]]:
        return [{"path": str(path), "retained": retained} for path in (self.scratch, self.journal)]

    def cleanup(self) -> dict[str, Any]:
        complete = True
        errors = []
        database = self.journal / "journal.sqlite"
        if not self.journal.is_dir():
            # A vanished journal is lost evidence, not proof that nothing is unresolved.
            complete = False
            errors.append("owned journal directory is missing; its recovery state is unknown")
        elif database.exists():
            try:
                with closing(sqlite3.connect(database.as_uri() + "?mode=ro", uri=True)) as connection:
                    for stage, report in connection.execute("SELECT stage,report_json FROM native_action_runs"):
                        saved = json.loads(report) if report else {}
                        if stage in {"dispatch_possible", "uncertain", "cleanup_pending"} or saved.get("cleanup") in {"unknown", "pending", "unresolved", "failed"}:
                            complete = False
                            errors.append("owned journal contains unresolved dispatch or input cleanup")
            except (sqlite3.Error, ValueError):
                complete = False
                errors.append("owned journal recovery state could not be inspected")
        # Keep the app and service available for public recovery. Closing the app
        # first can destroy the only causal receipt for an uncertain action.
        if complete:
            if self.service_started:
                try:
                    status = self.request("native.session.status", {})["result"]
                    if status.get("session_id"):
                        closed = self.request("native.session.close", {"session_id": status["session_id"]})["result"]
                        if closed.get("close_refused") or closed.get("state") != "stopped":
                            complete = False
                            errors.append("owned driver service refused close")
                except Exception:
                    complete = False
                    errors.append("owned service cleanup not confirmed")
        if complete and self.process is not None:
            try:
                if self.process.poll() is None:
                    self.process.terminate()
                self.process.wait(timeout=3)
            except (subprocess.TimeoutExpired, RuntimeError, OSError):
                complete = False
                errors.append("owned app exit or process identity could not be confirmed")
        for stream in self.owned_files:
            stream.close()
        if self.oracle.exists():
            shutil.copy2(self.oracle, self.case_dir / "oracle.jsonl")
        for name in ("native-service.log", "native-service.owned", "native-worker.log"):
            log = self.journal / name
            if log.is_file() and not log.is_symlink() and log.stat().st_size <= 2 * 1024 * 1024:
                shutil.copy2(log, self.case_dir / name)
        if complete:
            shutil.rmtree(self.scratch)
            shutil.rmtree(self.journal)
        result = {"complete": complete, "owned_resources": self.resources(retained=not complete), "errors": errors}
        path = self.case_dir / "cleanup.json"
        path.write_text(json.dumps(result, indent=2) + "\n")
        path.chmod(0o600)
        return result


def execute_case(session: FixtureSession) -> None:
    if session.case_id in APP_CASES:
        if session.case_id == "A01-REAL-replacement_races_real_apps":
            from macos_phase4_replacement import replacement
            replacement(session)
        elif session.case_id == "A01-REAL-finder_create_rename_open":
            from macos_phase4_finder import finder
            finder(session)
        elif session.case_id == "A01-REAL-textedit_create_save":
            from macos_phase4_textedit import textedit
            textedit(session)
        else:
            from macos_phase4_apps import calculator
            calculator(session)
        return
    session.launch()
    observation = session.observe()
    initial = session.events()
    instances = {event["instance_id"] for event in initial if event["operation"] == "instance"}
    if len(instances) != 1:
        raise OracleIncomplete("fixture instance is ambiguous")
    session.node(observation, "fixture.instance." + next(iter(instances)))
    baseline = len(initial)
    if session.case_id == "A01-REAL-display_input_geometry_hardware":
        from macos_phase4_geometry import execute_geometry
        execute_geometry(session, next(iter(instances)))
        return
    if session.case_id in FAULT_CASES:
        from macos_phase4_fault_cases import execute_fault
        execute_fault(session, observation, next(iter(instances)))
        return
    if session.case_id.startswith("A01-NEG-"):
        from macos_phase4_refusals import execute_refusal
        execute_refusal(session, observation, next(iter(instances)))
        return
    operation = session.case_id.removeprefix("A01-OP-")
    if operation == "standard_drag":
        from macos_phase4_drag import execute_drag
        execute_drag(session, next(iter(instances)))
        return
    if operation == "menu_modal":
        from macos_phase4_menu import execute_menu
        execute_menu(session, next(iter(instances)))
        return
    if operation == "scroll_reveal":
        from macos_phase4_scroll import execute_scroll
        execute_scroll(session, next(iter(instances)))
        return
    if operation == "observe_resolve":
        session.node(observation, "fixture.apply")
        duplicates = [node for node in observation["nodes"] if any(attribute(node, name) == {"type": "string", "value": "Duplicate"} for name in ("AXTitle", "AXDescription"))]
        if len(duplicates) != 2:
            raise CaseBlocked("duplicate-label ambiguity fixture is not exposed as expected")
        if any(e["operation"] not in {"instance", "focus", "text_selection", "viewport", "control_ready"} for e in session.events()[baseline:]):
            raise AssertionError("observation changed the independent application model or emitted input")
        return
    if operation in {"focus", "text_range_selection", "key_hotkey", "foreground_move_click", "clipboard_paste"}:
        from macos_phase4_positive import execute_positive
        execute_positive(session, observation, next(iter(instances)), operation)
        return
    if operation in {"insert", "append"}:
        node = session.node(observation, "fixture.text-view")
        current = attribute(node, "AXValue")
        if not current or current.get("type") != "string":
            raise CaseBlocked("owned text view baseline unavailable")
        setup = session.action(node, "replace", text={"mode":"replace", "mechanism":"accessibility_value", "text":"Draft", "expected_current":current["value"]})
        if setup.get("verification") != "verified":
            raise CaseBlocked("fixture text setup was not verified")
        foreground = {"delivery":"semantic_ax", "allow_foreground":True}
        if session.action(node, "focus", delivery=foreground).get("verification") != "verified":
            raise CaseBlocked("fixture text receiver not focused")
        if session.action(node, "select_range", range_start=5, range_length=0).get("verification") != "verified":
            raise CaseBlocked("fixture text selection setup was not verified")
        baseline = len(session.events())
        insertion = "X" if operation == "insert" else " tail"
        expected = "Draft" + insertion
        receipt = session.action(node, operation, text={"mode":operation, "mechanism":"selected_text", "text":insertion, "expected_current":"Draft"},
                                 range_start=5, range_length=0, delivery=foreground)
        if receipt.get("dispatch") != "dispatched" or receipt.get("verification") != "verified":
            raise AssertionError("text action did not return a verified AX result")
        deadline = time.monotonic() + 2
        while True:
            try:
                assert_text_effect(session.events(), baseline, expected, len(expected.encode("utf-16-le"))//2, next(iter(instances)))
                return
            except (OracleIncomplete, AssertionError):
                if time.monotonic() >= deadline:
                    raise
                time.sleep(.02)
    if operation == "press":
        receipt = session.action(session.node(observation, "fixture.apply"), "press")
        expected_operation, expected_value = "apply", "1"
    elif operation == "ensure_boolean":
        node = session.node(observation, "fixture.enabled")
        receipt = session.action(node, "ensure_boolean", boolean_value=True, expected_boolean=False)
        fresh = session.observe()
        already = session.action(session.node(fresh, "fixture.enabled"), "ensure_boolean", boolean_value=True, expected_boolean=True)
        if already.get("dispatch") != "not_dispatched" or already.get("outcome") != "already_satisfied":
            raise AssertionError("boolean ensure repeated a satisfied transition")
        expected_operation, expected_value = "toggle", "true"
    elif operation == "numeric_value":
        receipt = session.action(session.node(observation, "fixture.slider"), "set_numeric", number_value=40, expected_number=25)
        fresh = session.observe()
        refusal = session.action(session.node(fresh, "fixture.slider"), "set_numeric", number_value=101, expected_number=40)
        if refusal.get("dispatch") != "not_dispatched":
            raise AssertionError("out-of-range numeric request reached dispatch")
        expected_operation, expected_value = "slider", "40.0"
    elif operation == "replace":
        node = session.node(observation, "fixture.draft")
        current = attribute(node, "AXValue")
        if not current or current.get("type") != "string":
            raise CaseBlocked("draft baseline is unreadable")
        expected_value = "Phase 4 synthetic replacement"
        receipt = session.action(node, "replace", text={"mode": "replace", "mechanism": "accessibility_value",
            "text": expected_value, "expected_current": current["value"]})
        expected_operation = "draft_changed"
    else:
        raise CaseBlocked("no complete adapter for this frozen case")
    if receipt.get("dispatch") != "dispatched" or receipt.get("outcome") != "completed":
        raise AssertionError("driver did not return the expected dispatch receipt")
    from macos_phase4_positive import wait_until
    def confirmed():
        assert_effect(session.events(), baseline, expected_operation, expected_value, next(iter(instances)))
        return True
    wait_until(confirmed)


def run_cases(driver: Path, fixture: Path, rows: list[dict[str, Any]], output: Path,
              reopened: set[str], seed: int | None = None, fault_injection: bool = False, device_campaign: Path | None = None, overhead_campaign: Path | None = None, activity_campaign: Path | None = None, ime_campaign: Path | None = None, session_campaign: Path | None = None, session_scope_hash: str | None = None) -> tuple[list[dict[str, Any]], dict[str, Any]]:
    rows = list(rows)
    if seed is not None:
        import random
        random.Random(seed).shuffle(rows)
    results = []
    cleanup_records = []
    stopped_for_cleanup = False
    for row in rows:
        case_id = row["case_id"]
        record = {"case_id": case_id, "owner_module": row["owner_module"], "required": row["required"],
                  "artifacts": [], "oracle_independent": True}
        if row["status"] == "deferred" and case_id not in reopened:
            record.update(status="deferred", reason="required deferred scope has not been reopened")
        elif stopped_for_cleanup:
            record.update(status="blocked", reason="earlier unresolved dispatch/cleanup forbids further mutation cases")
        elif case_id == "A01-DEFER-os_device_matrix":
            if device_campaign is None or session_scope_hash is None:
                record.update(status="blocked", reason="predeclared OS/device matrix and complete portable evidence required")
            else:
                try:
                    from macos_phase4_devices import import_case
                    record.update(import_case(device_campaign, output, session_scope_hash, driver, fixture))
                except (OSError, ValueError, KeyError, TypeError, AssertionError, OracleIncomplete) as error:
                    record.update(status="blocked", reason=str(error))
        elif case_id == "A01-DEFER-observer_overhead_latency":
            if overhead_campaign is None or session_scope_hash is None:
                record.update(status="blocked", reason="reserved matched benchmark campaign and predeclared limits required")
            else:
                try:
                    from macos_phase4_overhead import import_case
                    record.update(import_case(overhead_campaign.resolve(), output, session_scope_hash, driver, fixture))
                except (OSError, ValueError, KeyError, TypeError, OverflowError, AssertionError, CaseBlocked, OracleIncomplete) as error:
                    record.update(status="blocked", reason=str(error))
        elif case_id == "A01-DEFER-activity_monitor_comparison":
            if activity_campaign is None or session_scope_hash is None:
                record.update(status="blocked", reason="reserved Activity Monitor campaign required; no UI controls operated")
            else:
                try:
                    from macos_phase4_activity import import_case
                    record.update(import_case(activity_campaign.resolve(), output, session_scope_hash, driver, fixture))
                except (OSError, ValueError, KeyError, TypeError, AssertionError, CaseBlocked, OracleIncomplete) as error:
                    record.update(status="blocked", reason=str(error))
        elif case_id == "A01-DEFER-ime_layout_composition":
            if ime_campaign is None or session_scope_hash is None:
                record.update(status="blocked", reason="reserved IME checkpoint campaign required; input source is never changed by this runner")
            else:
                try:
                    from macos_phase4_ime import import_case
                    record.update(import_case(ime_campaign.resolve(), output, session_scope_hash, driver, fixture))
                except (OSError, ValueError, KeyError, TypeError, AssertionError, CaseBlocked, OracleIncomplete) as error:
                    record.update(status="blocked", reason=str(error))
        elif case_id == "A01-REAL-real_session_permissions_transitions":
            if session_campaign is None or session_scope_hash is None:
                record.update(status="blocked", reason="reserved session checkpoint campaign required; no daily-session transitions performed")
            else:
                try:
                    from macos_phase4_session import import_case
                    record.update(import_case(session_campaign.resolve(), output, session_scope_hash, driver, fixture))
                except (OSError, ValueError, KeyError, TypeError, AssertionError, CaseBlocked) as error:
                    record.update(status="blocked", reason=str(error))
        elif case_id in FAULT_BUILD_CASES and not fault_injection:
            record.update(status="blocked", reason="this case requires an explicitly compiled fault-injection build")
        elif case_id not in SUPPORTED_CASES:
            record.update(status="blocked", reason="complete operation/fault/environment adapter is unavailable for this frozen case")
        elif journal_problem := journal_root_error():
            record.update(status="blocked", reason=journal_problem)
        else:
            case_dir = output / case_id
            case_dir.mkdir(mode=0o700)
            if case_id == "A01-REAL-finder_create_rename_open":
                from macos_phase4_finder import FinderSession
                session = FinderSession(driver, fixture, case_dir, case_id)
            elif case_id in APP_CASES:
                from macos_phase4_apps import RealAppSession
                session = RealAppSession(driver, fixture, case_dir, case_id)
            else:
                session = FixtureSession(driver, fixture, case_dir, case_id)
            record["oracle_run_id"] = session.run_id
            record["fixture_bundle"] = session.bundle
            try:
                if case_id in FAULT_BUILD_CASES:
                    from macos_phase4_fault_cases import configure_faults
                    configure_faults(session)
                execute_case(session)
                if session.variants:
                    record["variants"] = [{**item, "artifact_paths": [str(case_dir.relative_to(output) / path) for path in item["artifact_paths"]]}
                                          for item in session.variants]
                record.update(status="pass", reason="fresh application UI and independent app oracle agree" if case_id in APP_CASES else "driver receipt and independent fixture model agree")
            except CaseUnsupported as error:
                record.update(status="unsupported", reason=str(error))
            except subprocess.TimeoutExpired:
                record.update(status="inconclusive", reason="driver/fixture timed out; effect remains uncertain")
            except CaseBlocked as error:
                record.update(status="blocked", reason=str(error))
            except (OracleIncomplete, KeyError, ValueError) as error:
                record.update(status="inconclusive", reason=str(error))
            except Exception as error:
                record.update(status="fail", reason=str(error))
            finally:
                cleanup = session.cleanup()
                cleanup_records.append(cleanup)
                if not cleanup["complete"]:
                    record["execution_result"] = {"status": record["status"], "reason": record["reason"]}
                    record["cleanup_errors"] = cleanup.get("errors", [])
                    record.update(status="fail", reason="owned cleanup was not confirmed: " + record["reason"])
                    stopped_for_cleanup = True
                for artifact in sorted(case_dir.rglob("*")):
                    if artifact.is_file() and not artifact.is_symlink():
                        artifact.chmod(0o600)
                        record["artifacts"].append({"path": str(artifact.relative_to(output)),
                            "sha256": hashlib.sha256(artifact.read_bytes()).hexdigest()})
        if record.get("status") == "pass" and case_id in REQUIRED_VARIANTS:
            issues = variant_errors(record)
            if issues:
                record.update(status="blocked", reason="; ".join(issues))
        results.append(record)
    return results, {"complete": all(item["complete"] for item in cleanup_records),
                     "owned_resources": [resource for item in cleanup_records for resource in item["owned_resources"]]}
