"""Read-only wrapper handshake tests. No native service, AX or input is used."""
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

path = Path(__file__).resolve().parents[1] / "skills/macos-driver/scripts/macos_driver.py"
spec = importlib.util.spec_from_file_location("phase4_wrapper", path)
wrapper = importlib.util.module_from_spec(spec)
spec.loader.exec_module(wrapper)

class WrapperTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.binary = Path(self.tmp.name) / "driver"
        self.binary.write_bytes(b"test executable")
        self.identity = {"schema": "macos.driver.binary_identity", "schema_version": 1, "result": {
            "build_version": "0.1.0", "native_protocol_version": "1", "native_request_schema_version": "2",
            "executable_sha256": hashlib.sha256(self.binary.read_bytes()).hexdigest()}}
    def response(self):
        return subprocess.CompletedProcess([], 0, json.dumps(self.identity), "")
    def testCanonicalArgumentsAndResultCodeArePreserved(self):
        args = ["request", "--file", "/tmp/with spaces.json"]
        with patch.dict(os.environ, {}, clear=True), patch.object(wrapper.subprocess, "run", side_effect=[self.response(), subprocess.CompletedProcess([], 7)]) as run:
            self.assertEqual(wrapper.forward(self.binary, args), 7)
            self.assertEqual(run.call_args_list[1].args[0], [str(self.binary), *args])
    def testMismatchRefusesBeforeForward(self):
        for key, wrong in [("build_version", "old"), ("native_protocol_version", "9"), ("native_request_schema_version", "1"), ("executable_sha256", "wrong")]:
            with self.subTest(key=key):
                saved = self.identity["result"][key]; self.identity["result"][key] = wrong
                with patch.dict(os.environ, {}, clear=True), patch.object(wrapper.subprocess, "run", return_value=self.response()) as run:
                    self.assertEqual(wrapper.forward(self.binary, ["request", "--stdin"]), 2)
                    self.assertEqual(run.call_count, 1)
                self.identity["result"][key] = saved
    def testExplicitDigestMismatchHasZeroSubprocessWork(self):
        with patch.dict(os.environ, {"MACOS_DRIVER_BINARY_SHA256": "wrong"}), patch.object(wrapper.subprocess, "run") as run:
            self.assertEqual(wrapper.forward(self.binary, ["doctor"]), 2)
            run.assert_not_called()
    def testMalformedHandshakeAndTimeoutRefuse(self):
        for response in [subprocess.CompletedProcess([], 0, "not-json", ""), subprocess.CompletedProcess([], 0, "{}", "")]:
            with patch.dict(os.environ, {}, clear=True), patch.object(wrapper.subprocess, "run", return_value=response) as run:
                self.assertEqual(wrapper.forward(self.binary, ["doctor"]), 2); self.assertEqual(run.call_count, 1)
        with patch.object(wrapper.subprocess, "run", side_effect=subprocess.TimeoutExpired("binary-info", 5)):
            self.assertEqual(wrapper.forward(self.binary, ["doctor"]), 2)
