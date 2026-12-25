#!/usr/bin/env python3
"""Offline regressions for query semantics and shared command evidence.

The small native-output excerpts represent the owned Objective-C research
fixture. They require neither Apple tools nor a live target.
"""
import io
import json
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import memgraph_query as q
import memgraph_util as u

GRAPH = Path("/offline.memgraph")
HEADER = "   COUNT      BYTES       AVG   CLASS_NAME                 TYPE    BINARY\n"
INVENTORY = HEADER + """       2     245760  122880.0   NSConcreteMutableData (Bytes Storage)  C       Foundation
       2         96      48.0   NSConcreteMutableData  ObjC    Foundation
"""
LAYOUT = """SCANNING <MemoryResearchNode 0x1030a1b10> [32]
REFERENCES TO THIS: 1
   <MemoryResearchNode 0x1030a1b50> [32]     +8: __strong _peer 0x1030a1b58
LAYOUT OF MemoryResearchNode (ObjC)
    8: __strong MemoryResearchNode* _peer  --> <MemoryResearchNode 0x1030a1b50> [32]
CONTENTS:
    +8: __strong _peer       0x1030a1b18 --> <MemoryResearchNode 0x1030a1b50> [32]
"""


def result(out="", code=0, err="", **extra):
    return {"stdout": out, "stderr": err, "exit": code, "timedOut": False, **extra}


class Queries(unittest.TestCase):
    def setUp(self):
        self.guard = patch.object(q, "require_graph", return_value={
            "bytes": 5000, "magic": "MEMGRAPH", "fullStackHistory": None})
        self.guard.start()
        self.addCleanup(self.guard.stop)

    def test_class_labels_and_literal_patterns_preserved(self):
        with patch.object(q, "run", return_value=result(INVENTORY)):
            data = q.classes(GRAPH)
        self.assertEqual(data["classes"][0]["class"], "NSConcreteMutableData (Bytes Storage)")
        self.assertNotEqual(data["classes"][0]["class"], data["classes"][1]["class"])
        self.assertIn(r"\(", data["classes"][0]["objectPattern"])

    def test_class_filter_uses_full_label(self):
        with patch.object(q, "run", return_value=result(INVENTORY)):
            self.assertEqual(q.classes(GRAPH, "Bytes Storage")["total"], 1)

    def test_class_errors_cannot_be_empty_success(self):
        for r in (result(code=255, err="permission denied"), result(timedOut=True),
                  result("usage: heap"), result(HEADER),
                  result(INVENTORY + "  3  80  broken table row\n")):
            with self.subTest(r=r), patch.object(q, "run", return_value=r):
                with self.assertRaises(u.ToolError):
                    q.classes(GRAPH)

    def test_explicit_zero_heap_is_valid(self):
        with patch.object(q, "run", return_value=result("All zones: 0 nodes\n" + HEADER)):
            self.assertEqual(q.classes(GRAPH)["total"], 0)

    def test_object_crash_after_rows_does_not_succeed(self):
        out = q.HEAP_HEADER + "\n0x1234: Widget (32 bytes)\n"
        with patch.object(q, "run", return_value=result(out, -6)):
            with self.assertRaises(u.ToolError):
                q.objects(GRAPH, "Widget")

    def test_failing_secondary_inventory_is_not_absence(self):
        with patch.object(q, "run", side_effect=[result(q.HEAP_HEADER), result(code=255)]):
            with self.assertRaises(u.ToolError):
                q.objects(GRAPH, "Widget")

    def test_headerless_addresses_is_unrecognized(self):
        with patch.object(q, "run", return_value=result("usage: heap")):
            with self.assertRaises(u.ToolError):
                q.objects(GRAPH, "Widget")

    def test_actual_incoming_owner_without_arrow(self):
        with patch.object(q, "run", return_value=result(LAYOUT)):
            data = q.layout(GRAPH, "0x1030a1b10")
        self.assertEqual(data["referencesToThis"], 1)
        self.assertEqual(len(data["incoming"]), 1)
        self.assertEqual(data["incomingEdges"][0]["ownership"], "strong")
        self.assertEqual(data["incomingEdges"][0]["field"], "_peer")
        self.assertEqual(data["parseStatus"], "recognized")

    def test_unparsed_incoming_count_is_partial(self):
        with patch.object(q, "run", return_value=result(LAYOUT.replace("THIS: 1", "THIS: 2"))):
            self.assertEqual(q.layout(GRAPH, "0x1030a1b10")["parseStatus"], "partial")

    def test_unknown_pointer_is_not_counted_as_typed_owner(self):
        with patch.object(q, "run", return_value=result(LAYOUT.replace("__strong ", ""))):
            data = q.layout(GRAPH, "0x1030a1b10")
        self.assertEqual(data["coverage"]["typedIncoming"], 0)
        self.assertEqual(data["coverage"]["structuredIncoming"], 1)

    def test_layout_wrong_address_rejected(self):
        with patch.object(q, "run", return_value=result(LAYOUT)):
            with self.assertRaises(u.ToolError):
                q.layout(GRAPH, "0x1234")

    def test_paths_failure_and_timeout_raise(self):
        for r in (result(code=255, err="address not found"), result(timedOut=True),
                  result("unexpected grammar")):
            with self.subTest(r=r), patch.object(q, "run", return_value=r):
                with self.assertRaises(u.ToolError):
                    q.paths(GRAPH, "0x1234")

    def test_recognized_zero_roots_remains_valid(self):
        text = "Tracing: <Node 0x1234> [32]\nFound 0 roots referencing: <Node 0x1234> [32]\n"
        with patch.object(q, "run", return_value=result(text)):
            self.assertEqual(q.paths(GRAPH, "0x1234")["rootCount"], 0)

    def test_diff_preserves_buffer_and_object(self):
        with patch.object(q, "run", side_effect=[result(INVENTORY),
                  result("Process 1: 4 leaks for 82032 total leaked bytes.", 1)]):
            data = q.diff(GRAPH, GRAPH)
        self.assertNotEqual(data["newOrGrown"][0]["class"], data["newOrGrown"][1]["class"])
        self.assertEqual(data["leaks"]["leakCount"], 4)

    def test_diff_respects_requested_limit(self):
        with patch.object(q, "run", side_effect=[result(INVENTORY),
                  result("Process 1: 4 leaks for 82032 total leaked bytes.", 1)]):
            data = q.diff(GRAPH, GRAPH, limit=1)
        self.assertEqual(len(data["newOrGrown"]), 1)
        self.assertEqual(data["matchedCount"], 2)
        self.assertTrue(data["truncated"])

    def test_summary_reader_error_raises(self):
        with patch.object(q, "run", return_value=result(code=255)):
            with self.assertRaises(u.ToolError):
                q.summary(GRAPH)

    def test_cli_failure_has_nonzero_status_and_json(self):
        with tempfile.TemporaryDirectory() as temp:
            graph = Path(temp) / "valid.memgraph"
            graph.write_bytes(b"MEMGRAPH" + b"\0" * 5000)
            buf = io.StringIO()
            with patch.object(sys, "argv", ["query", "paths", str(graph), "0xdeadbeef", "--json"]), \
                    patch.object(q, "run", return_value=result(code=255, err="address not found")), \
                    redirect_stdout(buf):
                code = q.main()
            self.assertEqual(code, 2)
            self.assertEqual(json.loads(buf.getvalue())["operation"], "failed")

    def test_cli_snapshot_change_is_rejected(self):
        with patch.object(sys, "argv", ["query", "summary", "/graph", "--json"]), \
                patch.object(q, "snapshot_identity", side_effect=[{"sha256": "a"}, {"sha256": "b"}]), \
                patch.object(q, "_dispatch", return_value=({}, lambda _: None)), redirect_stdout(io.StringIO()):
            self.assertEqual(q.main(), 2)


class SharedEvidence(unittest.TestCase):
    def test_history_text_preserves_full_frame_offset(self):
        frame = "0 " + "long_symbol_" * 15 + " + 244"
        data = {"mode": "address", "hasAllocationHistory": None, "highWaterMark": None,
                "physicalFootprintPeak": None, "sample": [frame], "note": None}
        out = io.StringIO()
        with redirect_stdout(out):
            q._render_history(data)
        self.assertIn(frame, out.getvalue())

    def test_comma_counts_are_positive_not_clean(self):
        d = u.interpret_leaks(result("Process 1: 60,436 leaks for 8,277,184 total leaked bytes.", 1), [])
        self.assertEqual(d["leakCount"], 60436)
        self.assertEqual(d["finding"], "leaks-found")

    def test_bad_count_is_unknown(self):
        for out in ("Process 1: unknown leaks for 8277184 total leaked bytes.", "", "usage: leaks"):
            self.assertEqual(u.interpret_leaks(result(out), [])["finding"], "unknown")

    def test_combined_modes_do_not_depend_on_order(self):
        self.assertFalse(u.exit_carries_finding(["--groupByType", "--referenceTree"]))
        self.assertFalse(u.exit_carries_finding(["--referenceTree", "--groupByType"]))

    def test_kill_is_not_abort_or_proven_corruption(self):
        with patch.object(u, "run", return_value=result(code=-9)):
            d = u.probe_readable(GRAPH)
        self.assertEqual(d["probe"], "terminated")
        self.assertNotIn("SIGABRT", d["detail"])

    def test_success_without_vmmap_grammar_is_unrecognized(self):
        with patch.object(u, "run", return_value=result("usage")):
            self.assertFalse(u.probe_readable(GRAPH)["readable"])

    def test_partial_output_limit_is_not_accepted(self):
        with self.assertRaises(u.ToolError):
            u.checked_output(result("valid prefix", outputTruncated=True))

    def test_timeout_retains_partial_output_and_evidence(self):
        with tempfile.TemporaryDirectory() as temp:
            r = u.run([sys.executable, "-c", "import time; print('partial',flush=True); time.sleep(5)"],
                      timeout=0.15, evidence_dir=Path(temp))
            self.assertTrue(r["timedOut"])
            self.assertIn("partial", r["stdout"])
            self.assertIn("partial", Path(r["stdoutPath"]).read_text())
            self.assertIsNotNone(r["startedAt"])
            self.assertIsNotNone(r["endedAt"])

    def test_command_output_is_bounded(self):
        r = u.run([sys.executable, "-c", "print('a'*10000)"], max_output_bytes=128)
        self.assertTrue(r["outputTruncated"])
        self.assertEqual(len(r["stdout"]), 128)
        with self.assertRaises(u.ToolError):
            u.checked_output(r)

    def test_missing_executable_is_recorded(self):
        r = u.run(["/definitely-not-a-memory-tool"])
        self.assertEqual(r["exit"], 127)
        self.assertTrue(r["stderr"])


if __name__ == "__main__":
    unittest.main()
