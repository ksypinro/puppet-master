#!/usr/bin/env python3
"""Offline capture-controller regressions. Never inspect or capture a live app."""

import json
import io
from pathlib import Path
import plistlib
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import memory_capture as capture
from memgraph_util import ToolError, file_sha256, run


START = "Mon Sep 14 12:00:00 2026"
EXECUTABLE = "/tmp/SIM-A/data/Containers/Bundle/Application/APP/Friendly App.app/Real Binary"


def result(argv, stdout="", stderr="", code=0, seconds=30.0, **extra):
    return {"argv": argv, "stdout": stdout, "stderr": stderr, "exit": code,
            "durationSeconds": seconds, "startedAt": "2026-09-14T12:00:00+00:00",
            "endedAt": "2026-09-14T12:00:30+00:00", "timedOut": False, **extra}


def process_line(pid=123, started=START, state="S", executable=EXECUTABLE):
    return f"{pid} {started} {state} {executable}\n"


class CaptureRegressions(unittest.TestCase):
    def test_cli_filesystem_error_returns_failed_json(self):
        output = io.StringIO()
        with patch.object(sys, "argv", ["capture", "capture", "--pid", "123", "--out", "/unused", "--json"]), \
                patch.object(capture, "capture", side_effect=PermissionError("output directory denied")), \
                patch.object(sys, "stdout", output):
            code = capture.main()
        self.assertEqual(code, 2)
        self.assertEqual(json.loads(output.getvalue())["executionStatus"], "failed")

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="memory-capture-tests-")
        self.root = Path(self.temp.name)
        self.calls = []

    def tearDown(self):
        self.temp.cleanup()

    def mock_run(self, argv, **kwargs):
        self.calls.append(argv)
        if argv[0] == "ps":
            return result(argv, process_line())
        if argv[0] == "xcodebuild":
            return result(argv, "Xcode fixture\nBuild version fixture\n")
        if argv[0] == "leaks":
            path = Path(next(arg.split("=", 1)[1] for arg in argv if arg.startswith("--outputGraph=")))
            path.write_bytes(b"bplist00" + bytes(4096))
            return result(argv, "Fixture capture complete\n")
        raise AssertionError(f"unexpected command: {argv}")

    def make_bundle(self, bundle="com.example.unrelated", binary="Real Binary"):
        container = self.root / "SIM-A" / "data" / "Friendly App.app"
        container.mkdir(parents=True)
        with (container / "Info.plist").open("wb") as stream:
            plistlib.dump({"CFBundleIdentifier": bundle, "CFBundleExecutable": binary}, stream)
        return container

    def test_resolve_uses_bundle_executable_not_identifier_suffix(self):
        container = self.make_bundle()
        def reader(argv, **kwargs):
            if argv[0] == "xcrun":
                return result(argv, str(container) + "\n")
            return result(argv, f"123 {START} {container}/Real Binary\n")
        with patch.object(capture, "run", side_effect=reader):
            resolved = capture.resolve("com.example.unrelated", "SIM-A", None)
        self.assertEqual(resolved["resolved"], 123)
        self.assertEqual(resolved["identity"]["command"], str(container / "Real Binary"))

    def test_resolve_does_not_fall_back_to_another_simulator(self):
        container = self.make_bundle()
        wrong = str(container).replace("SIM-A", "SIM-B") + "/Real Binary"
        with patch.object(capture, "run", side_effect=[
                result([], str(container)), result([], f"123 {START} {wrong}\n")]):
            resolved = capture.resolve("com.example.unrelated", "SIM-A", None)
        self.assertIsNone(resolved["resolved"])
        self.assertEqual(resolved["matchingCount"], 0)
        self.assertEqual(resolved["candidateCount"], 1)

    def test_udid_name_constraints_are_intersected(self):
        with patch.object(capture, "run", return_value=result([], f"123 {START} /tmp/SIM-B/App\n")):
            resolved = capture.resolve(None, "SIM-A", "App")
        self.assertIsNone(resolved["resolved"])

    def test_failed_container_query_does_not_use_name_fallback(self):
        with patch.object(capture, "run", return_value=result([], code=255, stderr="not installed")):
            with self.assertRaises(ToolError):
                capture.resolve("com.example.app", "SIM-A", None)

    def test_bundle_identity_conflict_is_rejected(self):
        container = self.make_bundle(bundle="com.example.other")
        with patch.object(capture, "run", return_value=result([], str(container))):
            with self.assertRaises(ToolError):
                capture.resolve("com.example.expected", "SIM-A", None)

    def test_bundle_requires_specific_simulator(self):
        for device in (None, "booted"):
            with self.assertRaises(ToolError):
                capture.resolve("com.example.app", device, None)

    def test_probe_never_captures_or_claims_history(self):
        with patch.object(capture, "run", side_effect=self.mock_run):
            observed = capture.probe(123)
        self.assertTrue(observed["alive"])
        self.assertTrue(observed["identityVerified"])
        self.assertIsNone(observed["capturable"])
        self.assertIsNone(observed["fullStackHistoryAvailable"])
        self.assertEqual([call[0] for call in self.calls], ["ps"])

    def test_failed_ps_is_unknown_not_alive(self):
        with patch.object(capture, "run", return_value=result([], code=255, stderr="denied")):
            observed = capture.probe(123)
        self.assertIsNone(observed["alive"])
        self.assertFalse(observed["identityVerified"])
        self.assertFalse(observed["capturable"])

    def test_gone_pid_is_not_capturable(self):
        with patch.object(capture, "run", return_value=result([], code=1)):
            observed = capture.probe(123)
        self.assertFalse(observed["alive"])
        self.assertFalse(observed["capturable"])

    def test_probe_rejects_reused_pid_binding(self):
        identity = capture._parse_process(process_line(started="Mon Sep 14 11:00:00 2026"), True)
        with patch.object(capture, "run", side_effect=self.mock_run):
            observed = capture.probe(123, target={"identity": identity})
        self.assertFalse(observed["identityVerified"])

    def test_empty_explicit_binding_is_rejected(self):
        with patch.object(capture, "run", side_effect=self.mock_run):
            observed = capture.probe(123, target={})
        self.assertFalse(observed["identityVerified"])

    def test_device_binding_is_not_host_authority(self):
        with patch.object(capture, "run", side_effect=self.mock_run):
            observed = capture.probe(123, target={"platform": "device", "identity":
                                                 capture._parse_process(process_line(), True)})
        self.assertFalse(observed["identityVerified"])

    def test_capture_defaults_to_single_structural_attempt_with_manifest(self):
        with patch.object(capture, "run", side_effect=self.mock_run), \
             patch.object(capture, "probe_readable", return_value={"readable": True, "probe": "ok"}):
            captured = capture.capture(123, self.root)
        self.assertTrue(captured["captured"])
        invocations = [call for call in self.calls if call[0] == "leaks"]
        self.assertEqual(len(invocations), 1)
        self.assertNotIn("--fullStackHistory", invocations[0])
        self.assertEqual(captured["sha256"], file_sha256(Path(captured["graph"])))
        self.assertIsNone(captured["hasAllocationHistory"])
        self.assertTrue(captured["identityUnchanged"])
        self.assertEqual(captured["finalDisposition"], "same-process-not-stopped")
        self.assertEqual(json.loads(Path(captured["manifest"]).read_text()), captured)
        self.assertIsNone(captured["buildProvenance"]["binaryUUIDs"])

    def test_explicit_history_failure_is_preserved_without_retry(self):
        def reader(argv, **kwargs):
            if argv[0] == "leaks":
                self.calls.append(argv)
                return result(argv, code=255, stderr="[fatal] MallocStackLogging was not enabled")
            return self.mock_run(argv, **kwargs)
        with patch.object(capture, "run", side_effect=reader):
            captured = capture.capture(123, self.root, want_history=True)
        self.assertFalse(captured["captured"])
        self.assertEqual(captured["executionStatus"], "failed")
        self.assertEqual(len([call for call in self.calls if call[0] == "leaks"]), 1)
        self.assertIn("--fullStackHistory", captured["argv"])
        self.assertTrue(Path(captured["manifest"]).is_file())

    def test_capture_zero_without_artifact_is_failure(self):
        def reader(argv, **kwargs):
            return result(argv) if argv[0] == "leaks" else self.mock_run(argv, **kwargs)
        with patch.object(capture, "run", side_effect=reader):
            captured = capture.capture(123, self.root)
        self.assertFalse(captured["captured"])
        self.assertFalse(captured["artifactProduced"])
        self.assertTrue(Path(captured["manifest"]).is_file())

    def test_capture_preserves_reader_validation_failure(self):
        with patch.object(capture, "run", side_effect=self.mock_run), \
             patch.object(capture, "probe_readable", return_value={"readable": False,
                         "probe": "terminated", "detail": "reader was killed"}):
            captured = capture.capture(123, self.root)
        self.assertFalse(captured["captured"])
        self.assertTrue(captured["artifactProduced"])
        self.assertIsNotNone(captured["sha256"])
        self.assertIn("reader was killed", captured["detail"])

    def test_capture_detects_identity_change_during_snapshot(self):
        process_calls = 0
        def reader(argv, **kwargs):
            nonlocal process_calls
            if argv[0] == "ps":
                process_calls += 1
                return result(argv, process_line(started=START if process_calls <= 2 else
                                                 "Mon Sep 14 12:01:00 2026"))
            return self.mock_run(argv, **kwargs)
        with patch.object(capture, "run", side_effect=reader):
            captured = capture.capture(123, self.root)
        self.assertFalse(captured["captured"])
        self.assertFalse(captured["identityUnchanged"])
        self.assertEqual(captured["finalDisposition"], "unknown-or-identity-changed")
        self.assertTrue(captured["artifactProduced"])

    def test_capture_detects_identity_change_before_snapshot(self):
        process_calls = 0
        def reader(argv, **kwargs):
            nonlocal process_calls
            if argv[0] == "ps":
                process_calls += 1
                return result(argv, process_line(started=START if process_calls == 1 else
                                                 "Mon Sep 14 12:01:00 2026"))
            return self.mock_run(argv, **kwargs)
        with patch.object(capture, "run", side_effect=reader):
            captured = capture.capture(123, self.root)
        self.assertFalse(captured["captured"])
        self.assertEqual(captured["captureAttempts"], 0)
        self.assertEqual(captured["finalDisposition"], "unknown-or-identity-changed")

    def test_capture_timeout_preserves_command_and_final_state(self):
        def reader(argv, **kwargs):
            if argv[0] == "leaks":
                return result(argv, code=-9, timedOut=True, stderr="partial capture")
            return self.mock_run(argv, **kwargs)
        with patch.object(capture, "run", side_effect=reader):
            captured = capture.capture(123, self.root)
        self.assertFalse(captured["captured"])
        self.assertEqual(captured["executionStatus"], "timed-out")
        self.assertEqual(captured["commandEvidence"]["signal"], 9)
        self.assertEqual(captured["finalDisposition"], "same-process-not-stopped")
        self.assertTrue(Path(captured["manifest"]).is_file())

    def test_capture_does_not_touch_preexisting_stopped_target(self):
        with patch.object(capture, "run", return_value=result([], process_line(state="T"))) as mocked:
            captured = capture.capture(123, self.root)
        self.assertFalse(captured["captured"])
        self.assertEqual(captured["captureAttempts"], 0)
        self.assertEqual(captured["finalDisposition"], "stopped")
        self.assertTrue(all(call.args[0][0] == "ps" for call in mocked.call_args_list))

    def test_capture_preserves_existing_manifest_and_rejects_path_labels(self):
        marker = self.root / "graph.capture.json"
        marker.write_text("existing evidence")
        with self.assertRaises(ToolError):
            capture.capture(123, self.root)
        self.assertEqual(marker.read_text(), "existing evidence")
        for label in ("../outside", "/absolute", ".", ""):
            with self.assertRaises(ToolError):
                capture.capture(123, self.root, label=label)

    def watch_result(self, native, **kwargs):
        def reader(argv, **options):
            return native if argv[0] == "footprint" else self.mock_run(argv, **options)
        with patch.object(capture, "run", side_effect=reader):
            return capture.watch(123, interval=0.5, duration=1.0, **kwargs)

    def test_failed_watch_retains_partial_samples_without_stable_verdict(self):
        observed = self.watch_result(result([], "Auxiliary data:\nphys_footprint: 100 B\n"
                                           "Auxiliary data:\nphys_footprint: 100 B\n",
                                           "No such process", code=255))
        self.assertEqual(observed["sampleCount"], 2)
        self.assertEqual(observed["verdict"], "unknown")
        self.assertFalse(observed["recordingComplete"])
        self.assertIsNone(observed["peakBytes"])
        self.assertEqual(observed["maximumSampledBytes"], 100)

    def test_watch_distinguishes_requested_duration_and_unknown_sample_time(self):
        observed = self.watch_result(result([], "Auxiliary data:\nphys_footprint: 100 B\n"
                                           "Auxiliary data:\nphys_footprint: 100 B\n", seconds=0.3))
        self.assertEqual(observed["requestedDurationSeconds"], 1)
        self.assertEqual(observed["commandDurationSeconds"], 0.3)
        self.assertIsNone(observed["observedDurationSeconds"])
        self.assertIsNone(observed["samples"][0]["observedAt"])
        self.assertEqual(observed["verdict"], "unknown")

    def test_complete_watch_may_describe_stable_samples(self):
        observed = self.watch_result(result([], "Auxiliary data:\nphys_footprint: 100 B\n"
                                           "phys_footprint_peak: 120 B\n"
                                           "Auxiliary data:\nphys_footprint: 100 B\n", seconds=1.1))
        self.assertTrue(observed["recordingComplete"])
        self.assertEqual(observed["verdict"], "stable")
        self.assertEqual(observed["peakBytes"], 120)

    def test_timeout_and_warnings_make_watch_incomplete(self):
        stdout = "Auxiliary data:\nphys_footprint: 100 B\nAuxiliary data:\nphys_footprint: 100 B\n"
        for native in (result([], stdout, timedOut=True),
                       result([], stdout, stderr="permission warning"),
                       result([], stdout, outputTruncated=True)):
            observed = self.watch_result(native)
            self.assertFalse(observed["recordingComplete"])
            self.assertEqual(observed["verdict"], "unknown")

    def test_watch_validates_finite_positive_sampling(self):
        for value in (0, -1, float("nan"), float("inf")):
            with self.assertRaises(ToolError):
                capture.watch(123, interval=value)
            with self.assertRaises(ToolError):
                capture.watch(123, duration=value)

    def test_watch_process_identity_change_invalidates_trend(self):
        calls = 0
        def reader(argv, **kwargs):
            nonlocal calls
            if argv[0] == "ps":
                calls += 1
                return result(argv, process_line(started=START if calls == 1 else
                                                 "Mon Sep 14 12:01:00 2026"))
            return result(argv, "Auxiliary data:\nphys_footprint: 100 B\n"
                               "Auxiliary data:\nphys_footprint: 100 B\n")
        with patch.object(capture, "run", side_effect=reader):
            observed = capture.watch(123, interval=0.5, duration=1.0)
        self.assertFalse(observed["identityUnchanged"])
        self.assertFalse(observed["recordingComplete"])
        self.assertEqual(observed["verdict"], "unknown")

    def test_incomplete_watch_cli_returns_failure_even_with_samples(self):
        with patch.object(sys, "argv", ["memory_capture.py", "watch", "--pid", "123", "--json"]), \
             patch.object(capture, "watch", return_value={"sampleCount": 2, "recordingComplete": False}), \
             patch.object(sys, "stdout", io.StringIO()):
            status = capture.main()
        self.assertEqual(status, 1)

    def test_capture_manifest_integrates_owned_subprocess_raw_evidence(self):
        observed = {"pid": 123, "alive": True, "status": "observed", "commandEvidence": {},
                    "identity": capture._parse_process(process_line(), True)}
        def reader(argv, **kwargs):
            if argv[0] == "leaks":
                graph = Path(next(a.split("=", 1)[1] for a in argv if a.startswith("--outputGraph=")))
                graph.write_bytes(b"bplist00" + bytes(4096))
            # Execute only owned Python children that print fixture text.
            return run([sys.executable, "-c", "import sys; print('fixture evidence'); print('fixture stderr', file=sys.stderr)"],
                       evidence_dir=kwargs["evidence_dir"])
        with patch.object(capture, "run", side_effect=reader), \
             patch.object(capture, "_process_identity", return_value=observed), \
             patch.object(capture, "probe_readable", return_value={"readable": True, "probe": "ok"}):
            captured = capture.capture(123, self.root)
        self.assertTrue(captured["captured"])
        self.assertEqual(len(captured["commands"]), 2)
        for command in captured["commands"]:
            self.assertTrue(command["rawEvidenceStored"])
            self.assertEqual(Path(command["stdoutPath"]).read_text(), "fixture evidence\n")
            self.assertEqual(Path(command["stderrPath"]).read_text(), "fixture stderr\n")

    def test_owned_offline_subprocess_persists_raw_streams(self):
        # This subprocess is an owned Python fixture, not a native app reader.
        native = run([sys.executable, "-c", "import sys; print('fixture'); print('warning', file=sys.stderr)"],
                     evidence_dir=self.root / "raw")
        self.assertEqual(native["exit"], 0)
        self.assertEqual(Path(native["stdoutPath"]).read_text(), "fixture\n")
        self.assertEqual(Path(native["stderrPath"]).read_text(), "warning\n")
        self.assertIsNotNone(native["startedAt"])
        self.assertGreaterEqual(native["durationSeconds"], 0)


if __name__ == "__main__":
    unittest.main()
