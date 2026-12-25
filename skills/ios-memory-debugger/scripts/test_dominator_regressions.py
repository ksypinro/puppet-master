#!/usr/bin/env python3
"""Offline production-path regressions; no live app, graph or Apple tools needed."""

from pathlib import Path
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import memgraph_dominator as dom

GRAPH = Path("/unused/fixture.memgraph")
TREE = """reader header
    4 (160K) << TOTAL >>
      3 (160K) VM: __DATA  0x1000-0x2000 [V=16K] rw-/rw-
      + 2 (160K) retainedCache --> <Cache 0xabcd> [48]
      + ! 1 (160K) <Cache (Storage) 0xbcde> [163792]
"""
LAYOUT = """SCANNING <Node 0x100> [48]
REFERENCES TO THIS: 1
   <Owner 0x200> [32] +8: __strong child 0x208 --> <Node 0x100> [48]
LAYOUT OF Node (Swift)
   8: __strong Node* child --> <Node 0x300> [48]
  16: __unowned Node* parent --> <Node 0x400> [48] 8 bytes into allocation
  24: __weak_untracked Node* delegate --> <Node 0x500> [48]
CONTENTS:
   +8: __strong child 0x108 --> <Node 0x300> [48]
SCANNING <Node 0x300> [48]
LAYOUT OF Node (Swift)
"""


def result(stdout="", code=0, **kwargs):
    return {"argv": ["mock-reader"], "stdout": stdout, "stderr": "",
            "exit": code, "timedOut": False, **kwargs}


class ProductionQueries(unittest.TestCase):
    def setUp(self):
        self.validation = patch.object(dom, "require_graph", return_value={
            "fullStackHistory": None, "magic": "bplist00"})
        self.validation.start()
        self.addCleanup(self.validation.stop)

    def call(self, fn, stdout, *args, **kwargs):
        with patch.object(dom, "run", return_value=result(stdout)):
            return fn(GRAPH, *args, **kwargs)

    def test_real_production_dominator_parser_preserves_nesting(self):
        rows = self.call(dom._dominator_rows, TREE)
        self.assertEqual([r["depth"] for r in rows], [0, 1, 2, 3])
        self.assertEqual([r["parent"] for r in rows], [None, 0, 1, 2])
        self.assertEqual(rows[2]["referenceName"], "retainedCache")
        self.assertEqual(rows[3]["class"], "Cache (Storage)")

    def test_filtered_vm_parent_never_hides_child_with_equal_rounded_size(self):
        answer = self.call(dom.biggest, TREE)
        self.assertEqual([n["address"] for n in answer["nodes"]], ["0xabcd", "0xbcde"])
        self.assertFalse(answer["includesVMRegions"])

    def test_scaled_display_size_is_explicitly_approximate(self):
        rows = self.call(dom._dominator_rows, TREE.replace("160K", "1.1M"))
        self.assertEqual(rows[2]["retainedSizeText"], "1.1M")
        self.assertTrue(rows[2]["retainedBytesApproximate"])
        self.assertEqual(rows[2]["retainedBytes"], 1153433)

    def test_plain_byte_size_is_exact(self):
        rows = self.call(dom._dominator_rows, TREE.replace("160K", "163840 bytes"))
        self.assertFalse(rows[2]["retainedBytesApproximate"])

    def test_unsized_vm_row_is_unknown_not_zero(self):
        rows = self.call(dom._dominator_rows, TREE + "      1 VM: __DATA  0x3000-0x4000 [V=16K]\n")
        self.assertIsNone(rows[-1]["retainedBytes"])
        self.assertIsNone(rows[-1]["retainedBytesApproximate"])

    def test_native_submap_description_continuation_is_not_a_node(self):
        rows = self.call(dom._dominator_rows, TREE +
                         "      1 VM: Submap  0x3000-0x4000 [V=16K]\n"
                         "__DATA  0x3000-0x3010 [V=16] rw-/rw- image\n")
        self.assertEqual(len(rows), 5)
        self.assertEqual(len(rows[-1]["descriptionContinuations"]), 1)

    def test_missing_malformed_or_nonempty_total_only_rejected(self):
        for text in ("future grammar", "    words (160K) << TOTAL >>\n",
                     "    1 (160K) << TOTAL >>\n", TREE + "      new row grammar\n"):
            with self.subTest(text=text), self.assertRaises(dom.ToolError):
                self.call(dom.retained, text)

    def test_explicit_empty_dominator_total_is_recognized(self):
        answer = self.call(dom.retained, "    0 (0 bytes) << TOTAL >>\n")
        self.assertEqual(answer["roots"], [])
        self.assertEqual(answer["parseStatus"], "recognized")

    def test_dominator_selection_discloses_truncation(self):
        answer = self.call(dom.biggest, TREE, limit=1)
        self.assertEqual(answer["selection"]["matched"], 2)
        self.assertTrue(answer["selection"]["truncated"])

    def test_address_is_case_normalized(self):
        answer = self.call(dom.retained, TREE, address="0xABCD")
        self.assertTrue(answer["found"])
        self.assertEqual(answer["chainKind"], "dominator-ancestors-not-necessarily-direct-owners")

    def test_malformed_address_and_negative_limits_are_rejected(self):
        for fn, kwargs in ((dom.retained, {"address": "not-an-address"}),
                           (dom.biggest, {"limit": -1}),
                           (dom.graph_edges, {"limit": -1}),
                           (dom.history, {"limit": -1})):
            with self.subTest(fn=fn.__name__), self.assertRaises(dom.ToolError):
                self.call(fn, TREE, **kwargs)

    def test_each_native_failure_or_incomplete_stream_is_rejected(self):
        for fn, text in ((dom.retained, TREE), (dom.biggest, TREE),
                         (dom.graph_edges, LAYOUT), (dom.zones, ""),
                         (dom.history, "malloc_history Report Version: 2.0")):
            for failed in (result(text, 255, stderr="reader failed"),
                           result(text, -6), result(text, -9),
                           result(text, timedOut=True), result(text, outputLimitExceeded=True)):
                with self.subTest(fn=fn.__name__, result=failed):
                    with patch.object(dom, "run", return_value=failed), self.assertRaises(dom.ToolError):
                        fn(GRAPH)

    def test_graph_preserves_ownership_fields_interior_and_raw_evidence(self):
        answer = self.call(dom.graph_edges, LAYOUT, limit=10)
        self.assertEqual(answer["edges"], 3)
        child, parent, delegate = answer["edgeSample"]
        self.assertEqual(child["field"], "child")
        self.assertEqual(child["offset"], 8)
        self.assertEqual(len(child["evidence"]), 2)
        self.assertEqual(parent["ownershipKind"], "unowned")
        self.assertTrue(parent["interiorPointer"])
        self.assertEqual(parent["interiorOffset"], 8)
        self.assertEqual(delegate["ownership"], "__weak_untracked")
        self.assertEqual(delegate["ownershipKind"], "weak")

    def test_incoming_sections_do_not_become_outgoing_edges(self):
        answer = self.call(dom.graph_edges, LAYOUT, limit=10)
        self.assertFalse(any(e["to"] == "0x100" for e in answer["edgeSample"]))

    def test_duplicate_display_preserves_additional_interior_evidence(self):
        text = LAYOUT.replace("+8: __strong child 0x108 --> <Node 0x300> [48]",
                              "+8: __strong child 0x108 --> <Node 0x300> [48] 4 bytes into allocation")
        answer = self.call(dom.graph_edges, text, limit=10)
        self.assertTrue(answer["edgeSample"][0]["interiorPointer"])
        self.assertEqual(answer["edgeSample"][0]["interiorOffset"], 4)

    def test_bulk_graph_reports_omitted_domains_and_limits(self):
        answer = self.call(dom.graph_edges, "SCANNING Thread 0 test\n" + LAYOUT, limit=1)
        self.assertEqual(answer["coverageLimits"]["omittedScanningCategories"], {"threads": 1})
        self.assertFalse(answer["coverageLimits"]["completeAdjacency"])
        self.assertTrue(answer["selection"]["truncated"])

    def test_bulk_layout_unknown_output_does_not_become_empty_graph(self):
        for text in ("", "new reader grammar", "SCANNING ?? unknown\n" + LAYOUT):
            with self.subTest(text=text), self.assertRaises(dom.ToolError):
                self.call(dom.graph_edges, text)

    def test_unresolved_pointer_target_marks_partial(self):
        answer = self.call(dom.graph_edges, LAYOUT + "   8: child --> unknown-pointer\n")
        self.assertEqual(answer["unresolvedTargets"], 1)
        self.assertEqual(answer["parseStatus"], "partial")

    def test_zones_empty_reader_output_is_not_healthy(self):
        with self.assertRaises(dom.ToolError):
            self.call(dom.zones, "")

    def test_zones_explicit_zero_is_no_accounting_not_healthy(self):
        answer = self.call(dom.zones, "Process 12: 0 zones\n")
        self.assertEqual(answer["zones"], [])
        self.assertIn("unavailable", answer["note"])

    def test_zone_count_mismatch_is_rejected(self):
        with self.assertRaises(dom.ToolError):
            self.call(dom.zones, "Process 12: 2 zones\n"
                      "Zone One: Overall size: 4096; 4 nodes malloced for 512 (12.5% of capacity)\n")

    def test_low_utilisation_is_not_a_root_cause_diagnosis(self):
        answer = self.call(dom.zones, "Process 12: 1 zone\n"
                          "Zone One: Overall size: 4KB; 4 nodes malloced for 512 (12.5% of capacity)\n")
        self.assertEqual(answer["zones"][0]["liveBytes"], 512)
        self.assertTrue(answer["zones"][0]["capacityApproximate"])
        self.assertIn("not proof", answer["note"])

    def test_history_current_stacks_not_blocked_by_graph_magic(self):
        answer = self.call(dom.history, "malloc_history Report Version: 2.0\n"
                          "1 call for 32 bytes: 0x123 allocate\n")
        self.assertTrue(answer["allocationRecordsAvailable"])
        self.assertIsNone(answer["hasAllocationHistory"])
        self.assertEqual(answer["historyStatus"], "unknown")

    def test_address_specific_history_uses_requested_address(self):
        with patch.object(dom, "run", return_value=result(
                "malloc_history Report Version: 2.0\nALLOC 0xabcd-0xabef [size=32]:\n0 image 0x123 alloc\n")) as run:
            answer = dom.history(GRAPH, address="0xABCD")
        self.assertEqual(run.call_args.args[0], ["malloc_history", str(GRAPH), "-fullStacks", "0xabcd"])
        self.assertEqual(answer["mode"], "address")
        self.assertEqual(answer["sampleLineNumbers"][0], 2)

    def test_history_incompatible_address_and_mode_is_rejected(self):
        with self.assertRaises(dom.ToolError):
            dom.history(GRAPH, mode="peak", address="0xabcd")

    def test_history_header_only_is_not_successful_empty_records(self):
        with self.assertRaises(dom.ToolError):
            self.call(dom.history, "malloc_history Report Version: 2.0\n")

    def test_history_reports_explicit_unavailable(self):
        answer = self.call(dom.history, "malloc_history Report Version: 2.0\n"
                          "MallocStackLogging was not enabled\n")
        self.assertFalse(answer["hasAllocationHistory"])
        self.assertFalse(answer["allocationRecordsAvailable"])

    def test_history_samples_are_byte_bounded_with_visible_limits(self):
        text = "malloc_history Report Version: 2.0\n" + "1 call for 32 bytes: " + "x" * 10000
        answer = self.call(dom.history, text, limit=1)
        self.assertLessEqual(len(answer["sample"][0].encode()), 4096)
        self.assertTrue(answer["selection"]["truncated"])


if __name__ == "__main__":
    unittest.main()
