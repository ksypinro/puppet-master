from __future__ import annotations

import importlib.util
import json
import select
import subprocess
import sys
import tempfile
import threading
import unittest
import urllib.error
import urllib.request
from http.server import ThreadingHTTPServer
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def load(name: str, path: Path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    assert spec.loader
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


harness = load("macos_driver_harness", ROOT / "tools/macos_driver_harness.py")
web = load("macos_driver_web_fixture", ROOT / "runtime/macos-driver/Fixtures/WebFixture/server.py")
worker = load("macos_driver_worker", ROOT / "runtime/macos-driver/Fixtures/ResourceWorker/worker.py")
ECHO_SERVER = ROOT / "runtime/macos-driver/Fixtures/ResourceWorker/echo_server.py"


class HarnessTests(unittest.TestCase):
    def test_result_classification_preserves_non_pass_states(self):
        self.assertEqual(harness.classify(ready=False, supported=False, expected=None, driver=None, oracle=None, not_run=True).verdict, harness.Verdict.NOT_RUN)
        self.assertEqual(harness.classify(ready=False, supported=True, expected="ok", driver="ok", oracle="ok").verdict, harness.Verdict.BLOCKED)
        self.assertEqual(harness.classify(ready=True, supported=False, expected="ok", driver="ok", oracle="ok").verdict, harness.Verdict.UNSUPPORTED)
        self.assertEqual(harness.classify(ready=True, supported=True, expected="ok", driver="ok", oracle=None).verdict, harness.Verdict.INCONCLUSIVE)
        self.assertEqual(harness.classify(ready=True, supported=True, expected="ok", driver="ok", oracle="bad").verdict, harness.Verdict.FAIL)
        self.assertEqual(harness.classify(ready=True, supported=True, expected="ok", driver="ok", oracle="ok").verdict, harness.Verdict.PASS)

    def test_fault_schedule_is_ordered_and_repeatable(self):
        schedule = harness.FaultSchedule(["after_intent", "before_receipt"])
        self.assertFalse(schedule.trigger("before_receipt"))
        self.assertTrue(schedule.trigger("after_intent"))
        self.assertTrue(schedule.trigger("before_receipt"))
        self.assertEqual(schedule.remaining, [])
        with self.assertRaises(ValueError):
            harness.FaultSchedule(["run-shell"])

    def test_fixture_run_paths_are_owned_and_cleanup_is_scoped(self):
        run = harness.FixtureRun("owned-test")
        artifact = run.path("evidence/result.json")
        artifact.write_text("{}")
        run.register_artifact(artifact)
        with self.assertRaises(ValueError):
            run.register_artifact(ROOT / "README.md")
        result = run.cleanup()
        self.assertTrue(result["removed_scratch"])
        self.assertEqual(result["registered_artifact_count"], 1)

    def test_web_oracle_counts_each_commit_independently_of_response(self):
        with tempfile.TemporaryDirectory() as temporary:
            oracle_path = Path(temporary) / "private" / "receipts.jsonl"
            server = ThreadingHTTPServer(("127.0.0.1", 0), web.handler_for(oracle_path))
            thread = threading.Thread(target=server.serve_forever, daemon=True)
            thread.start()
            try:
                url = f"http://127.0.0.1:{server.server_address[1]}"
                self.assertEqual(json.loads(urllib.request.urlopen(url + "/health").read()), {"ready": True})
                self.assertIn(b"fixture-shadow", urllib.request.urlopen(url + "/").read())
                self.assertIn(b"frame-draft", urllib.request.urlopen(url + "/frame").read())
                for _ in range(2):
                    request = urllib.request.Request(url + "/submit", data=b'{"request_id":"same-key","text":"fixture"}', headers={"Content-Type": "application/json"}, method="POST")
                    self.assertEqual(json.loads(urllib.request.urlopen(request).read())["status"], "accepted")
                rows = [json.loads(line) for line in oracle_path.read_text().splitlines()]
                self.assertEqual(len(rows), 2)
                self.assertEqual([row["request_id"] for row in rows], ["same-key", "same-key"])
                with self.assertRaises(urllib.error.HTTPError) as error:
                    urllib.request.urlopen(url + "/oracle")
                self.assertEqual(error.exception.code, 404)
            finally:
                server.shutdown()
                server.server_close()
                thread.join(timeout=2)

    def test_resource_worker_caps_duration_and_reports_known_modes(self):
        result = worker.run("memory", 0.1)
        self.assertEqual(result["mode"], "memory")
        self.assertGreater(result["operations"], 0)
        with tempfile.TemporaryDirectory() as temporary:
            file_result = worker.run("file", 0.1, Path(temporary))
            self.assertTrue(file_result["temporary_file_removed"])
        with self.assertRaises(ValueError):
            worker.run("network", 0.1)

    def test_network_worker_uses_owned_loopback_echo_process(self):
        child = subprocess.Popen([sys.executable, "-u", str(ECHO_SERVER)], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        ledger = harness.OwnedResourceLedger()
        ledger.add_process("loopback-echo", child)
        try:
            assert child.stdout
            self.assertTrue(select.select([child.stdout], [], [], 3)[0], "echo fixture did not announce its port")
            port = int(child.stdout.readline().strip())
            result = worker.run("network", 0.1, port=port)
            self.assertGreater(result["operations"], 0)
        finally:
            cleanup = ledger.cleanup(timeout=1)
            self.assertTrue(cleanup[0]["stopped"])
            if child.stdout:
                child.stdout.close()
            if child.stderr:
                child.stderr.close()

    def test_cleanup_ledger_only_stops_registered_child(self):
        child = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(30)"])
        ledger = harness.OwnedResourceLedger()
        ledger.add_process("fixture-child", child)
        rows = ledger.cleanup(timeout=1)
        self.assertEqual(len(rows), 1)
        self.assertEqual(rows[0]["pid"], child.pid)
        self.assertTrue(rows[0]["stopped"])


if __name__ == "__main__":
    unittest.main()
