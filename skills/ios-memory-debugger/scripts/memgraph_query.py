#!/usr/bin/env python3
"""Query a captured memory graph without inventing certainty.

    summary  <graph>                  footprint, heap and scanner totals
    classes  <graph> [--match TEXT]   list real class names (find the full one)
    objects  <graph> <class>          instances, with a full-match guard
    layout   <graph> <address>        fields, offsets, incoming/outgoing edges
    paths    <graph> <address>        retaining paths toward roots
    diff     <before> <after>         what changed between two checkpoints

    retained <graph> [address]        what a node dominates -- retained size
    biggest  <graph>                  ranked by ownership, not by class total
    graph    <graph>                  the reference graph, with honest coverage
    zones    <graph>                  allocator capacity vs live payload
    history  <graph> [--mode M]       allocation provenance and peak

Add --json for machine-readable output.

TWO TRAPS THIS EXISTS TO CLOSE

1. `heap -addresses` matches the WHOLE class name, not a substring. Measured
   against a class that exists, agreeing with Python's re.fullmatch on 8 of 8
   patterns:

       'MemoryResearchNode'   2 matches
       'MemoryResearch'       0 matches   <- prefix
       'Node'                 0 matches   <- suffix
       '.*Node'               2 matches
       '^MemoryResearchNode$' invalid -- dumps help, exit 255

   A partial class name returns ZERO at exit 0, which is indistinguishable from
   "no such class". On Swift mangled names nobody types the full symbol by
   hand, so this is the default failure. `objects` refuses to report an empty
   result until it has checked whether the class exists under another spelling.

2. `leaks` puts the finding in its exit status for only some modes. On one
   graph with four leaks: plain / --fullStacks / --groupByType exit 1, while
   --referenceTree / --autoreleasePools / --debug exit 0. Every leaks call here
   goes through interpret_leaks, which reports operation and finding
   separately and says "unknown" rather than guessing.
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path
from typing import Any, Dict, List, Optional

sys.path.insert(0, str(Path(__file__).resolve().parent))
from memgraph_util import (  # noqa: E402
    ToolError, human_bytes, interpret_leaks, require_graph, run,
    checked_output, command_evidence, evidence_session, snapshot_identity,
)
from memgraph_dominator import (  # noqa: E402
    HISTORY_MODES, biggest, graph_edges, history, retained, zones,
)

HEX = re.compile(r"^0x[0-9a-fA-F]+$")
# `0xADDR: ClassName (N bytes)` from heap -addresses
ADDR_ROW = re.compile(r"^(0x[0-9a-f]+):\s+(.+?)\s+\((\d+)\s+bytes?\)")
# heap's per-class inventory rows: count bytes avg CLASS ...
CLASS_ROW = re.compile(r"^\s*([\d,]+)\s+([\d.,]+\w*)\s+[\d.,]+\s+"
                       r"(.+?)\s{2,}(\S+)\s{2,}(.+?)\s*$")
HEAP_HEADER = "Active blocks in all zones that match pattern"


def _inventory(out: str) -> List[Dict[str, Any]]:
    """Read complete class labels, including non-object/backing-store names."""
    if not re.search(r"COUNT\s+BYTES\s+AVG\s+CLASS_NAME", out):
        raise ToolError("unrecognized heap inventory: missing table header")
    found = []
    for line in out.splitlines():
        m = CLASS_ROW.match(line)
        if m:
            found.append({"class": m.group(3), "count": int(m.group(1).replace(",", "")),
                          "bytes": m.group(2).replace(",", ""),
                          "type": m.group(4), "binary": m.group(5),
                          "objectPattern": re.escape(m.group(3))})
        elif re.match(r"^\s*\d+[\d,]*\s+\d", line):
            raise ToolError(f"unrecognized heap inventory row: {line[:200]}")
    if not found and not re.search(r"All zones:\s+0 nodes", out):
        raise ToolError("heap inventory contains no recognized rows or explicit empty heap")
    return found


def _validate_address(addr: str) -> str:
    if not HEX.match(addr):
        raise ToolError(f"'{addr}' is not a hexadecimal address. Addresses must "
                        f"be taken from the selected snapshot, not typed.")
    return addr.lower()


# --------------------------------------------------------------------------
# summary
# --------------------------------------------------------------------------

def summary(graph: Path) -> Dict[str, Any]:
    info = require_graph(graph)

    fp = run(["vmmap", "-summary", str(graph)])
    fp_out = checked_output(fp)
    footprint = None
    for line in fp_out.splitlines():
        if line.strip().lower().startswith("physical footprint:"):
            footprint = line.split(":", 1)[1].strip()
            break

    # The two tools word this line differently:
    #   leaks: "Process 96979: 888 nodes malloced for 351 KB"
    #   heap:  "All zones: 888 nodes malloced - Sizes: 160KB[1] ..."
    # leaks carries the byte total, so prefer it and fall back to heap.
    lk_first = run(["leaks", str(graph)])
    checked_output(lk_first, accepted=(0, 1))
    nodes = total = None
    m = re.search(r"([\d,]+) nodes malloced for ([\d,.]+\s*\w+)",
                  lk_first["stdout"])
    if m:
        nodes, total = m.group(1), m.group(2)
    else:
        hp = run(["heap", str(graph)])
        checked_output(hp)
        m = re.search(r"([\d,]+) nodes malloced", hp["stdout"])
        if m:
            nodes = m.group(1)

    leak = interpret_leaks(lk_first, [])
    parsed = footprint is not None and nodes is not None and leak["parseStatus"] == "recognized"

    return {
        "graph": str(graph),
        "artifact": {k: info[k] for k in ("bytes", "magic", "fullStackHistory")},
        "physicalFootprint": footprint,
        "nodesMalloced": nodes,
        "heapTotal": total,
        "leaks": leak,
        "operation": "ok", "parseStatus": "recognized" if parsed else "partial",
        "commands": [command_evidence(fp), command_evidence(lk_first)],
        "note": ("Heap payload, resident/dirty regions, virtual size, physical "
                 "footprint and scanner-leaked bytes measure different things. "
                 "Never sum them."),
        "historyNote": "File format does not establish available stacks/events. Query history for the selected allocation.",
    }


# --------------------------------------------------------------------------
# classes -- so the caller can find the FULL name before querying by it
# --------------------------------------------------------------------------

def classes(graph: Path, match: Optional[str] = None,
            limit: int = 40) -> Dict[str, Any]:
    require_graph(graph)
    r = run(["heap", "-sortBySize", str(graph)])

    inventory = _inventory(checked_output(r))
    found = [row for row in inventory if not match or match.lower() in row["class"].lower()]

    return {
        "match": match,
        "total": len(found),
        "classes": found[:limit],
        "truncated": len(found) > limit,
        "operation": "ok", "parseStatus": "recognized", "command": command_evidence(r),
        "returnedCount": len(found[:limit]), "limit": limit,
        "note": ("Full class labels are preserved. Pass objectPattern to objects: "
                 "heap matches a whole-name regular expression, not literal text."),
    }


# --------------------------------------------------------------------------
# objects -- the full-match guard
# --------------------------------------------------------------------------

def objects(graph: Path, pattern: str, limit: int = 50) -> Dict[str, Any]:
    require_graph(graph)

    if pattern.startswith("^"):
        raise ToolError(
            f"'{pattern}' begins with '^'. heap -addresses is already anchored "
            f"to the whole class name; a leading '^' makes the pattern invalid "
            f"and heap prints its help text instead of results. Drop the "
            f"anchors.")

    r = run(["heap", "-addresses", pattern, str(graph)])
    out = checked_output(r)
    header = HEAP_HEADER in out

    rows = []
    for line in out.splitlines():
        m = ADDR_ROW.match(line.strip())
        if m:
            rows.append({"address": m.group(1), "class": m.group(2),
                         "bytes": int(m.group(3))})

    result: Dict[str, Any] = {
        "pattern": pattern,
        "exit": r["exit"],
        "headerPresent": header,
        "count": len(rows),
        "objects": rows[:limit],
        "truncated": len(rows) > limit,
        "returnedCount": len(rows[:limit]), "limit": limit,
        "command": command_evidence(r), "operation": "ok", "parseStatus": "recognized",
    }

    if not header:
        raise ToolError("unrecognized heap address report: missing pattern header", command_evidence(r))

    if any(line.lstrip().startswith("0x") and not ADDR_ROW.match(line.strip())
           for line in out.splitlines()):
        raise ToolError("partial heap address report: unrecognized allocation row", command_evidence(r))

    if rows:
        result["status"] = "ok"
        return result

    # Empty result. Before reporting it, find out whether the class exists
    # under a different spelling -- the full-match rule makes this the most
    # likely explanation.
    inventory = classes(graph, match=re.sub(r"[.*+?^$\[\]()|\\]", "", pattern),
                        limit=10)
    suggestions = [c["class"] for c in inventory["classes"]]

    result["status"] = "no-match"
    result["suggestions"] = suggestions
    result["detail"] = (
        (f"No objects matched. heap matches the WHOLE class name, and these "
         f"real classes contain your text: {', '.join(suggestions[:5])}. "
         f"Use one of those exactly, or a pattern that spans the full name "
         f"such as '.*{pattern}.*'.")
        if suggestions else
        "No objects matched this pattern in the recognized inventory. "
        "Check the complete class label and regex escaping before inferring class absence.")
    return result


# --------------------------------------------------------------------------
# layout and paths
# --------------------------------------------------------------------------

def layout(graph: Path, address: str, limit: int = 20) -> Dict[str, Any]:
    require_graph(graph)
    address = _validate_address(address)

    r = run(["leaks", "--debug=layout", f"--debug={address}", str(graph)])
    out = checked_output(r)
    if not re.search(r"^SCANNING .*\b" + re.escape(address) + r">", out, re.M | re.I):
        raise ToolError("unrecognized layout or selected allocation not present", command_evidence(r))

    fields, incoming, outgoing = [], [], []
    refs_to = None
    in_incoming = False
    incoming_edges = []
    for line in out.splitlines():
        s = line.strip()
        m = re.match(r"^REFERENCES TO THIS:\s*(\d+)", s)
        if m:
            refs_to = int(m.group(1))
            in_incoming = True
            continue
        if s.startswith(("LAYOUT", "CONTENTS", "SCANNING")):
            in_incoming = False
        if in_incoming and s.startswith("<"):
            incoming.append(s)
            node = re.match(r"<(.+?) (0x[0-9a-fA-F]+)>\s*\[(\d+)\]\s*\+(\d+):\s*(.*)", s)
            if node:
                own = re.search(r"__(strong|weak|unowned|unsafe_unretained)\b", node.group(5))
                field = re.search(r"(?:__\w+\s+)?([^\s]+)\s+0x", node.group(5))
                incoming_edges.append({"from": node.group(2), "to": address,
                                       "class": node.group(1), "offset": int(node.group(4)),
                                       "ownership": own.group(1) if own else "unknown",
                                       "field": field.group(1) if field else None, "raw": s})
            continue
        m = re.match(r"^(\d+):\s+(.*?)\s+(\w+)\s*(-->.*)?$", s)
        if m and "LAYOUT" not in s:
            fields.append({"offset": int(m.group(1)), "type": m.group(2),
                           "name": m.group(3),
                           "target": (m.group(4) or "").replace("-->", "").strip()
                           or None})
        if s.startswith("+") and "-->" in s:
            outgoing.append(s)

    return {
        "address": address,
        "exit": r["exit"],
        "referencesToThis": refs_to,
        "fields": fields,
        "outgoing": outgoing[:limit],
        "incoming": incoming[:limit], "incomingEdges": incoming_edges[:limit],
        "operation": "ok",
        "parseStatus": "recognized" if refs_to is not None and len(incoming) == refs_to else "partial",
        "command": command_evidence(r),
        "coverage": {"reportedIncoming": refs_to, "parsedIncoming": len(incoming),
                     "structuredIncoming": len(incoming_edges),
                     "typedIncoming": sum(e["ownership"] != "unknown" for e in incoming_edges),
                     "outgoingCount": len(outgoing),
                     "limit": limit, "truncated": max(len(incoming), len(outgoing)) > limit,
                     "rawTruncated": len(out) > 4000, "rawCharacterLimit": 4000,
                     "completeAdjacency": False},
        "raw": out[:4000],
        "note": ("No field output does not prove the object has no fields or "
                 "no owners -- it can mean the layout is unavailable for this "
                 "type. `--debug=references` only reports allocations with "
                 "reference count > 1, so empty output there is not 'no "
                 "references'."),
    }


def paths(graph: Path, address: str) -> Dict[str, Any]:
    require_graph(graph)
    address = _validate_address(address)

    trace = run(["leaks", f"--trace={address}", str(graph)])
    trace_out = checked_output(trace)
    tree = run(["leaks", f"--traceTree={address}", str(graph)])
    tree_out = checked_output(tree)
    roots = re.search(r"Found (\d+) roots? referencing:", tree_out)
    if not roots or not re.search(r"Tracing:.*\b" + re.escape(address) + r">", tree_out, re.I):
        raise ToolError("unrecognized root-path report for selected allocation", command_evidence(tree))

    root_paths = [l for l in tree["stdout"].splitlines() if l.strip()]
    return {
        "address": address,
        "trace": trace["stdout"][:2000],
        "traceTree": tree["stdout"][:4000],
        "rootPathLines": len(root_paths),
        "rootCount": int(roots.group(1)), "operation": "ok", "parseStatus": "recognized",
        "commands": [command_evidence(trace), command_evidence(tree)],
        "coverage": {"traceCharacterLimit": 2000, "treeCharacterLimit": 4000,
                     "traceTruncated": len(trace_out) > 2000, "treeTruncated": len(tree_out) > 4000,
                     "completeAdjacency": False},
        "note": ("Zero paths to roots is EXPECTED for an unreachable leaked "
                 "cycle -- it is not a failed query. Distinguish it from a "
                 "filtered or incomplete graph. Inspect every incoming path "
                 "before proposing to remove one owner."),
    }


# --------------------------------------------------------------------------
# diff
# --------------------------------------------------------------------------

def diff(before: Path, after: Path, limit: int = 30) -> Dict[str, Any]:
    require_graph(before)
    require_graph(after)

    h = run(["heap", "-diffFrom", str(before), str(after)])
    new_classes = _inventory(checked_output(h))
    l = run(["leaks", f"--diffFrom={before}", str(after)])
    checked_output(l, accepted=(0, 1))
    leak = interpret_leaks(l, ["--diffFrom"])

    return {
        "before": str(before),
        "after": str(after),
        "heapDiffExit": h["exit"],
        "newOrGrown": new_classes[:limit],
        "leaks": leak, "operation": "ok", "parseStatus": leak["parseStatus"],
        "commands": [command_evidence(h), command_evidence(l)],
        "matchedCount": len(new_classes), "returnedCount": len(new_classes[:limit]),
        "truncated": len(new_classes) > limit, "limit": limit,
        "note": ("Addresses are reused and are not durable identity. Compare "
                 "same-process checkpoints only; across launches compare types "
                 "and normalised stacks, never pointers."),
    }


# --------------------------------------------------------------------------
# rendering
# --------------------------------------------------------------------------

def _render_summary(d: Dict[str, Any]) -> None:
    a = d["artifact"]
    print(f"\n{d['graph']}")
    print(f"  {human_bytes(a['bytes'])}  format {a['magic']}  "
          "allocation history: query required")
    print(f"\n  physical footprint : {d['physicalFootprint'] or '—'}")
    print(f"  heap               : {d['nodesMalloced'] or '—'} nodes, "
          f"{d['heapTotal'] or '—'}")
    lk = d["leaks"]
    print(f"  scanner            : {lk['finding']}", end="")
    if lk["leakCount"] is not None:
        print(f"  ({lk['leakCount']} leaks, {lk['leakedBytes']:,} bytes)")
    else:
        print()
    print(f"\n  {d['note']}")
    if d["historyNote"]:
        print(f"  {d['historyNote']}")
    print()


def _render_classes(d: Dict[str, Any]) -> None:
    print(f"\n{d['total']} class(es)"
          f"{' matching ' + repr(d['match']) if d['match'] else ''}\n")
    for c in d["classes"]:
        print(f"  {c['count']:>8}  {c['bytes']:>10}  {c['class']}")
    if d["truncated"]:
        print(f"  … truncated")
    print(f"\n  {d['note']}\n")


def _render_objects(d: Dict[str, Any]) -> None:
    print(f"\npattern {d['pattern']!r} — {d['status']}")
    if d["status"] == "ok":
        print(f"  {d['count']} instance(s)\n")
        for o in d["objects"]:
            print(f"    {o['address']}  {o['class']}  ({o['bytes']} bytes)")
        if d["truncated"]:
            print("    … truncated")
    else:
        print(f"\n  {d['detail']}")
    print()


def _render_layout(d: Dict[str, Any]) -> None:
    print(f"\n{d['address']}")
    if d["referencesToThis"] is not None:
        print(f"  REFERENCES TO THIS: {d['referencesToThis']}")
    if d["fields"]:
        print("\n  fields")
        for f in d["fields"]:
            tgt = f"  --> {f['target']}" if f["target"] else ""
            print(f"    +{f['offset']:<4} {f['name']:<22} {f['type']}{tgt}")
    for label, rows in (("outgoing", d["outgoing"]), ("incoming", d["incoming"])):
        if rows:
            print(f"\n  {label}")
            for r in rows[:8]:
                print(f"    {r[:96]}")
    print(f"\n  {d['note']}\n")


def _render_paths(d: Dict[str, Any]) -> None:
    print(f"\n{d['address']} — {d['rootCount']} root(s) reported by the reader\n")
    for line in d["traceTree"].splitlines()[:20]:
        print(f"  {line}")
    if len(d["traceTree"].splitlines()) > 20:
        print("  … further lines omitted; see JSON/raw evidence")
    print(f"\n  {d['note']}\n")


def _render_diff(d: Dict[str, Any]) -> None:
    print(f"\n{len(d['newOrGrown'])} class(es) new or grown\n")
    for c in d["newOrGrown"]:
        print(f"  {c['count']:>8}  {c['bytes']:>10}  {c['class']}")
    lk = d["leaks"]
    print(f"\n  leaks diff: {lk['finding']}", end="")
    print(f"  ({lk['leakCount']} leaks)" if lk["leakCount"] is not None else "")
    print(f"\n  {d['note']}\n")


def _n(v):
    return f"{v:,}" if isinstance(v, int) else "—"


def _render_retained(d: Dict[str, Any]) -> None:
    tot = d.get("total") or {}
    print(f"\ntotal dominated (display-derived estimate): {_n(tot.get('retainedBytes'))} bytes "
          f"across {_n(tot.get('count'))} allocations\n")

    if d["address"] and not d["found"]:
        print(f"  {d['detail']}\n")
        return

    if d["address"]:
        n = d["node"]
        own = n["ownBytes"]
        amp = f"  ({n['retainedBytes']/own:,.0f}x its own size)" if own and n['retainedBytes'] is not None else ""
        print(f"  {n['class']}  {d['address']}")
        if n["referenceName"]:
            print(f"  referenced as: {n['referenceName']}")
        print(f"  own size     : {_n(own)} bytes")
        print(f"  DOMINATES    : approximately {_n(n['retainedBytes'])} bytes "
              f"across {_n(n['count'])} allocations{amp}")
        if d["ownerChain"]:
            chain = " → ".join((o["vmRegion"] or o["class"] or "TOTAL")
                               for o in d["ownerChain"])
            print(f"  dominator chain (not necessarily direct owners): {chain}")
        if d["children"]:
            print("\n  it dominates:")
            for c in d["children"][:8]:
                print(f"    {'≈' if c.get('retainedBytesApproximate') else ''}{_n(c['retainedBytes']):>12}  "
                      f"{(c['class'] or c['text'])[:52]}")
    else:
        print("  top-level dominators")
        for r in d["roots"]:
            print(f"    {'≈' if r.get('retainedBytesApproximate') else ''}{_n(r['retainedBytes']):>12}  "
                  f"{(r['vmRegion'] or r['class'] or r['text'])[:56]}")
    print(f"\n  {d['note']}\n")


def _render_biggest(d: Dict[str, Any]) -> None:
    print(f"\nranked by retained bytes (min {_n(d['minBytes'])})\n")
    print(f"  {'retained':>12}  {'own':>9}  {'amp':>9}  what")
    print("  " + "-" * 74)
    for n in d["nodes"]:
        amp = f"{n['amplification']:,.0f}x" if n.get("amplification") else "—"
        label = (n["class"] or n["vmRegion"] or n["text"])[:34]
        ref = f"  {n['referenceName']}" if n.get("referenceName") else ""
        print(f"  {_n(n['retainedBytes']):>12}  {_n(n['ownBytes']):>9}  "
              f"{amp:>9}  {label}{ref[:24]}")
    print(f"\n  {d['note']}\n")


def _render_graph(d: Dict[str, Any]) -> None:
    print(f"\n{_n(d['nodes'])} nodes · {_n(d['edges'])} edges · "
          f"nodes with parsed outgoing edges {d['coverage']*100:.0f}% (not graph completeness)\n")
    for k, v in sorted(d["byOwnership"].items(), key=lambda kv: -kv[1]):
        print(f"    {v:>9,}  {k}")
    print(f"\n    {d['interiorPointers']:>9,}  interior pointers")
    print(f"    {d['unresolvedTargets']:>9,}  unresolved targets")
    print(f"\n  {d['note']}\n")


def _render_zones(d: Dict[str, Any]) -> None:
    print()
    for z in d["zones"]:
        flag = "!" if z["utilisationPercent"] <= 25 else " "
        print(f"  {flag} {z['zone'][:40]:42s} capacity {z['capacityText']:>10}  "
              f"live {z['liveText']:>9}  {z['utilisationPercent']:>3}% used")
    print(f"\n  {d['note']}\n")


def _render_history(d: Dict[str, Any]) -> None:
    print(f"\nmode: {d['mode']}   allocation history in graph: "
          f"{ {True: 'observed', False: 'not available', None: 'unknown'}.get(d['hasAllocationHistory'], 'unknown')}")
    if d["highWaterMark"]:
        print(f"  high water mark : {d['highWaterMark']['highWaterMark']} "
              f"(record {d['highWaterMark']['recordIndex']})")
    if d["physicalFootprintPeak"]:
        print(f"  physical peak   : {d['physicalFootprintPeak']}")
    if d["highWaterMark"] or d["physicalFootprintPeak"]:
        print(f"  {d['peakNote']}")
    if d["sample"]:
        print()
        for line in d["sample"][:18]:
            print(f"  {line}")
        if len(d["sample"]) > 18:
            print("  … further sample lines omitted; see JSON/raw evidence")
        if d.get("selection", {}).get("truncated"):
            print("  … bounded history extract; full available output is in raw evidence")
    if d.get("note"):
        print(f"\n  {d['note']}")
    print()


def _dispatch(args, p):
    if args.command == "summary":
        return summary(args.graph), _render_summary
    if args.command == "classes":
        return classes(args.graph, args.match, args.limit), _render_classes
    if args.command in ("objects", "layout", "paths", "diff") and not args.target:
        raise ToolError(f"{args.command} requires a target")
    if args.command == "objects":
        return objects(args.graph, args.target, args.limit), _render_objects
    if args.command == "layout":
        return layout(args.graph, args.target, args.limit), _render_layout
    if args.command == "paths":
        return paths(args.graph, args.target), _render_paths
    if args.command == "diff":
        return diff(args.graph, Path(args.target), args.limit), _render_diff
    if args.command == "retained":
        return retained(args.graph, args.target, args.virtual, args.limit), _render_retained
    if args.command == "biggest":
        return biggest(args.graph, args.limit, args.min_bytes,
                       args.virtual, args.include_vm), _render_biggest
    if args.command == "graph":
        return graph_edges(args.graph, limit=args.limit), _render_graph
    if args.command == "zones":
        return zones(args.graph), _render_zones
    if args.target and args.mode != "by-size":
        raise ToolError("address-specific history cannot be combined with --mode")
    return history(args.graph, args.mode, args.limit,
                   address=_validate_address(args.target) if args.target else None), _render_history


def main() -> int:
    p = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("command",
                   choices=["summary", "classes", "objects", "layout", "paths",
                            "diff", "retained", "biggest", "graph", "zones",
                            "history"])
    p.add_argument("graph", type=Path)
    p.add_argument("target", nargs="?", help="class pattern, address, or after-graph")
    p.add_argument("--match", help="classes: substring filter")
    p.add_argument("--limit", type=int, default=50)
    p.add_argument("--mode", default="by-size",
                   help=f"history mode: {', '.join(HISTORY_MODES)}")
    p.add_argument("--min-bytes", type=int, default=4096,
                   help="biggest: ignore nodes retaining less than this")
    p.add_argument("--include-vm", action="store_true",
                   help="biggest: include VM regions, not only objects")
    p.add_argument("--virtual", action="store_true",
                   help="size VM regions as virtual rather than dirty+compressed")
    p.add_argument("--json", action="store_true")
    p.add_argument("--evidence-dir", type=Path,
                   help="retain command stdout/stderr locally in unique immutable files")
    args = p.parse_args()

    commands = []
    try:
        if args.limit < 1 or args.min_bytes < 0:
            raise ToolError("--limit must be positive and --min-bytes nonnegative")
        if args.target and args.command not in ("objects", "layout", "paths", "diff", "retained", "history"):
            raise ToolError(f"{args.command} does not accept a positional target")
        args.graph = args.graph.expanduser().resolve()
        paths_to_bind = [args.graph]
        if args.command == "diff" and args.target:
            args.target = str(Path(args.target).expanduser().resolve())
            paths_to_bind.append(Path(args.target))
        snapshots = [snapshot_identity(path) for path in paths_to_bind]
        with evidence_session(args.evidence_dir) as commands:
            result, render = _dispatch(args, p)
        if snapshots != [snapshot_identity(path) for path in paths_to_bind]:
            raise ToolError("snapshot changed during query; discard derived results")
        result["snapshots"] = snapshots
        result["commands"] = commands
        result["schemaVersion"] = "1.1"
        result.setdefault("operation", "ok")
        result.setdefault("parseStatus", "recognized")
    except (ToolError, OSError) as exc:
        failure = {"operation": "failed", "parseStatus": "not_attempted_or_incomplete",
                   "error": str(exc), "commands": commands,
                   "evidence": getattr(exc, "evidence", None)}
        if args.json:
            print(json.dumps(failure, indent=2))
        else:
            print(f"error: {exc}", file=sys.stderr)
        return 2

    if args.json:
        print(json.dumps(result, indent=2, default=str))
    else:
        render(result)
        if result.get("parseStatus") != "recognized":
            print(f"Evidence incomplete: {result.get('parseStatus')}", file=sys.stderr)

    if result.get("operation") != "ok" or result.get("parseStatus") != "recognized":
        return 3
    if args.command == "objects" and result["status"] != "ok":
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
