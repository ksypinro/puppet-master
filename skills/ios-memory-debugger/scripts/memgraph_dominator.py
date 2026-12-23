#!/usr/bin/env python3
"""Dominator-tree, whole-graph and allocator analysis over a captured memgraph.

Imported by memgraph_query.py; not a command on its own.

WHAT A DOMINATOR TREE GIVES YOU

`leaks --dominatorTree` appears inside the installed help's description of
`--groupByType`, but its text grammar is not a stable machine interface. Validate
that grammar before using a parsed tree.

From the tool's own output header:

    In a dominator tree a node(X) can be a descendant of node(Y) only if all
    paths of owning references from root nodes to node(X) go through node(Y).
    Each line shows:
      1. The total count of allocations for this node and all descendants.
      2. The total size of allocations for this node and all descendants.

Line 2 is scanner-dominated size, often displayed in rounded units. This is a
structural query; recorded allocation stacks are not a prerequisite.

It is still a conservative scanner's view. Report "N bytes dominated by this node
in this capture", never "freeing this frees N bytes".
"""

from __future__ import annotations

import re
import sys
from decimal import Decimal
from pathlib import Path
from typing import Any, Dict, List, Optional

sys.path.insert(0, str(Path(__file__).resolve().parent))
from memgraph_util import (ToolError, checked_output, command_evidence,
                          require_graph, run)  # noqa: E402

# `   + ! 3 (160K) retainedCache --> <NSMutableArray 0x…> [48]`
# The indent carries the nesting and MUST NOT be stripped: `+ ! ` and `+ !   `
# are different depths distinguished only by trailing spaces.
DOM_LINE = re.compile(
    r"^(?P<indent>[ +!|:]*?)(?P<count>[\d,]+) \((?P<size>[\d.,]+\s*(?:bytes?|[KMGT]B?))\)\s*(?P<rest>.*)$", re.I)
DOM_UNSIZED = re.compile(r"^(?P<indent>[ +!|:]*?)(?P<count>[\d,]+) (?P<rest>VM: .+)$")
SIZE = re.compile(r"^(\d+(?:\.\d+)?)\s*(bytes?|KB?|MB?|GB?|TB?)$", re.I)
NODE = re.compile(r"<(?P<class>.+?) (?P<addr>0x[0-9a-f]+)>(?:\s*\[(?P<bytes>\d+)\])?", re.I)
REF = re.compile(r"^(?P<ref>.+?)\s+-->\s+")
VM_ROW = re.compile(r"^VM:\s+(?P<region>\S+)")

_MULT = {"byte": 1, "bytes": 1, "k": 1024, "kb": 1024,
         "m": 1024**2, "mb": 1024**2, "g": 1024**3, "gb": 1024**3,
         "t": 1024**4, "tb": 1024**4}


def parse_size(text: str) -> Optional[int]:
    m = SIZE.match(text.strip().replace(",", ""))
    if not m:
        return None
    unit = m.group(2).lower()
    return int(Decimal(m.group(1)) * _MULT[unit])


def _size_approximate(text: Optional[str]) -> Optional[bool]:
    """Scaled reader output is rounded; conversion does not recover exact bytes."""
    if text is None:
        return None
    m = SIZE.match(text.strip().replace(",", ""))
    return m.group(2).lower() not in ("byte", "bytes") if m else None


def _bound(limit: int) -> None:
    if limit < 0:
        raise ToolError("limit must be non-negative")


def _selection(matched: int, limit: int) -> Dict[str, Any]:
    return {"matched": matched, "returned": min(matched, limit), "limit": limit,
            "truncated": matched > limit, "continuationSupported": False}


def _dominator_rows(graph: Path, virtual: bool = False) -> List[Dict[str, Any]]:
    """Production parser entry point retained for independent regression tests."""
    return _dominator_result(graph, virtual)[0]


def _dominator_result(graph: Path, virtual: bool = False):
    argv = ["leaks", "--dominatorTree"]
    if virtual:
        # Sizes VM regions as virtual rather than dirty+compressed. On one
        # fixture this moved the total from 978 K to 72.3 M -- a different
        # accounting domain, not a more accurate number.
        argv.append("--virtual")
    result = run(argv + [str(graph)], timeout=900)
    body = checked_output(result, accepted=(0, 1))
    start = body.find("<< TOTAL >>")
    if start < 0:
        raise ToolError("no dominator tree in output; the graph may be unreadable")
    start_line = body.count("\n", 0, body.rfind("\n", 0, start) + 1)
    body = body[body.rfind("\n", 0, start) + 1:]

    rows: List[Dict[str, Any]] = []
    stack: List[tuple] = []          # (indent_width, row_index)
    for number, line in enumerate(body.splitlines(), start_line + 1):
        if not line.strip():
            continue
        m = DOM_LINE.match(line) or DOM_UNSIZED.match(line)
        if not m:
            # Apple's Submap description can continue on an unindented region
            # line. It is part of the previous node, never another tree row.
            if (rows and rows[-1]["vmRegion"] == "Submap" and
                    re.match(r"^\S+\s+0x[0-9a-f]+-0x[0-9a-f]+ \[V=", line, re.I)):
                rows[-1].setdefault("descriptionContinuations", []).append(
                    {"line": number, "text": line})
                continue
            raise ToolError(f"unrecognized dominator row at stdout line {number}; "
                            "cannot safely reconstruct tree nesting")
        width = len(m.group("indent"))
        rest = m.group("rest")

        while stack and stack[-1][0] >= width:
            stack.pop()
        parent = stack[-1][1] if stack else None

        node = NODE.search(rest)
        ref = REF.match(rest)
        vm = VM_ROW.match(rest)

        size_text = m.groupdict().get("size")
        rows.append({
            "index": len(rows),
            "depth": len(stack),
            "parent": parent,
            "count": int(m.group("count").replace(",", "")),
            "retainedBytes": parse_size(size_text) if size_text else None,
            "retainedSizeText": size_text,
            "retainedBytesApproximate": _size_approximate(size_text),
            "referenceName": ref.group("ref").strip() if ref else None,
            "class": node.group("class") if node else None,
            "address": node.group("addr").lower() if node else None,
            "ownBytes": int(node.group("bytes")) if (node and node.group("bytes")) else None,
            "vmRegion": vm.group("region") if vm else None,
            "isTotal": "<< TOTAL >>" in rest,
            "text": rest.strip(),
            "evidenceLine": number,
        })
        stack.append((width, len(rows) - 1))
    totals = [r for r in rows if r["isTotal"]]
    if len(totals) != 1 or not rows[0]["isTotal"]:
        raise ToolError("missing or ambiguous parsed dominator total")
    if len(rows) == 1 and totals[0]["count"] > 0:
        raise ToolError("non-empty dominator total without any parsed descendants")
    if any(r["parent"] is None for r in rows[1:]):
        raise ToolError("dominator row outside the parsed total; unsupported nesting")
    return rows, {"operation": "ok", "parseStatus": "recognized",
                  "command": command_evidence(result),
                  "sizeAccounting": "virtual" if virtual else "dirty+compressed-purgeable",
                  "unknownSizeRows": sum(r["retainedBytes"] is None for r in rows)}


# --------------------------------------------------------------------------
# retained
# --------------------------------------------------------------------------

def retained(graph: Path, address: Optional[str] = None,
             virtual: bool = False, limit: int = 25) -> Dict[str, Any]:
    """Scanner-dominated allocations, not a prediction of reclaimed memory."""
    _bound(limit)
    require_graph(graph)
    rows, metadata = _dominator_result(graph, virtual)
    total = next((r for r in rows if r["isTotal"]), None)

    if address:
        if not re.fullmatch(r"0x[0-9a-f]+", address, re.I):
            raise ToolError("address must be hexadecimal, selected from this snapshot")
        address = address.lower()
        hits = [r for r in rows if r["address"] == address]
        if not hits:
            return {**metadata, "address": address, "found": False, "total": total,
                    "detail": (f"{address} was not found among parsed scanner dominator "
                               "nodes. This does not establish that the allocation is "
                               "absent from all accounting domains.")}
        best = max(hits, key=lambda r: r["retainedBytes"] or 0)
        children = [r for r in rows if r["parent"] == best["index"]]
        chain, cur = [], best
        while cur["parent"] is not None:
            cur = rows[cur["parent"]]
            chain.append(cur)
        return {
            **metadata,
            "address": address, "found": True, "node": best,
            "children": sorted(children, key=lambda r: r["retainedBytes"] or 0,
                               reverse=True)[:limit],
            "ownerChain": list(reversed(chain)),
            "chainKind": "dominator-ancestors-not-necessarily-direct-owners",
            "selection": _selection(len(children), limit),
            "total": total,
            "note": ("`retainedBytes` is the total for this node and everything it "
                     "dominates, from a conservative scanner. Report it as "
                     "'dominated in this capture', not as guaranteed reclaimable. "
                     "Scaled values are approximate; preserve retainedSizeText."),
        }

    roots = [r for r in rows if r["depth"] == 1]
    return {
        **metadata,
        "address": None, "found": True, "total": total,
        "roots": sorted(roots, key=lambda r: r["retainedBytes"] or 0,
                        reverse=True)[:limit],
        "rowCount": len(rows),
        "selection": _selection(len(roots), limit),
        "note": "Top-level dominators, ranked by what each retains.",
    }


# --------------------------------------------------------------------------
# biggest -- ownership-ranked, not class-ranked
# --------------------------------------------------------------------------

def biggest(graph: Path, limit: int = 25, min_bytes: int = 4096,
            virtual: bool = False, include_vm: bool = False) -> Dict[str, Any]:
    """Rank nodes by estimated scanner-dominated bytes without pruning ties.

    `heap -sortBySize` ranks by class total, which answers "what type is
    numerous". This answers "which single object is holding the memory", which
    is the actionable question when something is too big.
    """
    _bound(limit)
    if min_bytes < 0:
        raise ToolError("min_bytes must be non-negative")
    require_graph(graph)
    rows, metadata = _dominator_result(graph, virtual)
    total = next((r for r in rows if r["isTotal"]), None)

    children_of: Dict[Optional[int], List[Dict[str, Any]]] = {}
    for r in rows:
        children_of.setdefault(r["parent"], []).append(r)

    ranked = []
    for r in rows:
        if r["isTotal"] or r["retainedBytes"] is None or r["retainedBytes"] < min_bytes:
            continue
        # VM regions are containers, not owners anyone can act on. At real-app
        # scale they dominate the ranking and bury the objects, so they are
        # excluded unless asked for.
        if r["vmRegion"] and not include_vm:
            continue
        # Equal displayed totals can be rounding, and filtered parents must
        # never suppress visible children. Preserve all qualifying nodes.
        own = r["ownBytes"] or 0
        ranked.append({**r, "amplification": (
            round((r["retainedBytes"] or 0) / own, 1) if own else None),
            "amplificationApproximate": r["retainedBytesApproximate"] if own else None,
            "childCount": len(children_of.get(r["index"], []))})

    ranked.sort(key=lambda r: r["retainedBytes"] or 0, reverse=True)
    return {
        **metadata,
        "total": total,
        "nodes": ranked[:limit],
        "consideredRows": len(rows),
        "minBytes": min_bytes,
        "includesVMRegions": include_vm,
        "selection": _selection(len(ranked), limit),
        "unknownSizeRowsExcluded": metadata["unknownSizeRows"],
        "thresholdUsesApproximateSizes": any(r["retainedBytesApproximate"] for r in rows),
        "note": ("Ranked by retained bytes, not by class total. `amplification` "
                 "is retained / own size -- a small object with high "
                 "amplification dominates much more than its allocation size. "
                 "Scaled totals and derived ratios are approximate; ranking and "
                 "threshold decisions near rounded ties are uncertain."),
    }


# --------------------------------------------------------------------------
# graph -- bulk edge extraction with honest coverage
# --------------------------------------------------------------------------

OWNERSHIP = re.compile(r"\b__(?:strong|weak(?:_\w+)?|unsafe_unretained|unowned(?:_\w+)?)\b")
SCANNING = re.compile(r"^SCANNING <(?P<class>.+?) (?P<addr>0x[0-9a-f]+)> \[(?P<bytes>\d+)\]", re.I)


def graph_edges(graph: Path, limit: int = 0) -> Dict[str, Any]:
    """Extract the reference graph, and report how much of it is unknown.

    An unfiltered `leaks --debug=layout` supplies allocations in bulk. This
    parser covers recognized allocation layouts, not VM/thread root adjacency.
    Repeated LAYOUT/CONTENTS display lines are deduplicated as evidence for one
    edge; their original labels and source lines remain attached.
    """
    _bound(limit)
    require_graph(graph)
    result = run(["leaks", "--debug=layout", str(graph)], timeout=1800)
    out = checked_output(result, accepted=(0, 1))
    nodes: Dict[str, Dict[str, Any]] = {}
    edges: List[Dict[str, Any]] = []
    edge_by_key: Dict[tuple, Dict[str, Any]] = {}
    unresolved = duplicate = malformed_scanning = 0
    omitted_scanning: Dict[str, int] = {}
    current: Optional[str] = None
    section = None

    for number, line in enumerate(out.splitlines(), 1):
        s = SCANNING.match(line)
        if s:
            current = s.group("addr").lower()
            section = None
            nodes.setdefault(current, {"class": s.group("class"),
                                       "bytes": int(s.group("bytes"))})
            continue
        if line.startswith("SCANNING"):
            category = ("vm-regions" if line.startswith("SCANNING VM:") else
                        "threads" if re.match(r"SCANNING Thread \d+\b", line) else
                        "synthetic-roots" if line in (
                            "SCANNING Kernel Pointers Into User Space",
                            "SCANNING <autoreleasepool boundary>",
                            "SCANNING <Swift Task Owned>") else None)
            if category:
                omitted_scanning[category] = omitted_scanning.get(category, 0) + 1
            else:
                malformed_scanning += 1
            current, section = None, None
            continue
        if line.startswith("REFERENCES TO THIS:"):
            section = "incoming"
        elif line.startswith("LAYOUT OF "):
            section = "layout"
        elif line.startswith("CONTENTS:"):
            section = "contents"
        if not current or "-->" not in line or section not in ("layout", "contents"):
            continue
        lhs, rhs = line.split("-->", 1)
        target = NODE.search(rhs)
        if not target:
            unresolved += 1
            continue
        own = OWNERSHIP.search(lhs)
        label = own.group(0) if own else None
        kind = ("strong" if label == "__strong" else "weak" if label and
                label.startswith("__weak") else "unowned" if label and
                label.startswith("__unowned") else "unsafe_unretained"
                if label == "__unsafe_unretained" else "unknown")
        off = re.search(r"^\s*\+?(\d+):", lhs)
        # CONTENTS appends the pointer-slot address; strip it before selecting
        # the final field token. Swift fields need not start with an underscore.
        field_text = re.sub(r"\s+0x[0-9a-f]+\s*$", "", lhs, flags=re.I)
        field = re.search(r"\b([A-Za-z_$][\w.$]*)\s*$", field_text)
        key = (current, target.group("addr").lower(),
               int(off.group(1)) if off else ("unlocated-line", number), kind)
        evidence = {"line": number, "section": section, "label": lhs.strip(),
                    "raw": line.strip()}
        into = re.search(r"(\d+)\s+bytes into", rhs)
        if key in edge_by_key:
            duplicate += 1
            existing = edge_by_key[key]
            existing["evidence"].append(evidence)
            if "bytes into" in rhs:
                existing["interiorPointer"] = True
                if into:
                    existing["interiorOffset"] = int(into.group(1))
            continue
        edge = {
            "from": current, "to": target.group("addr").lower(),
            "offset": int(off.group(1)) if off else None,
            "ownership": label,
            "ownershipKind": kind,
            "classificationSource": "reader-type-label" if own else "untyped-reader-pointer",
            "field": field.group(1) if field else None,
            "interiorPointer": "bytes into" in rhs,
            "interiorOffset": int(into.group(1)) if into else None,
            "evidence": [evidence],
        }
        edges.append(edge)
        edge_by_key[key] = edge

    if not nodes:
        raise ToolError("bulk layout output contains no recognized SCANNING allocations; "
                        "an empty graph cannot be established")
    if malformed_scanning:
        raise ToolError("unrecognized SCANNING allocation header; graph parsing incomplete")

    with_out = {e["from"] for e in edges}
    by_own: Dict[str, int] = {}
    for e in edges:
        by_own[e["ownership"] or "(unnamed offset)"] = \
            by_own.get(e["ownership"] or "(unnamed offset)", 0) + 1

    coverage = len(with_out) / len(nodes) if nodes else 0
    return {
        "operation": "ok", "parseStatus": "partial" if unresolved else "recognized",
        "command": command_evidence(result),
        "nodes": len(nodes),
        "edges": len(edges),
        "nodesWithKnownOutgoing": len(with_out),
        "coverage": round(coverage, 4),
        "byOwnership": by_own,
        "interiorPointers": sum(e["interiorPointer"] for e in edges),
        "unresolvedTargets": unresolved,
        "duplicateDisplayEdges": duplicate,
        "edgeSample": edges[:limit],
        "selection": _selection(len(edges), limit),
        "coverageLimits": {"completeAdjacency": False, "includesIncomingSections": False,
                           "omittedScanningCategories": omitted_scanning,
                           "ratioMeaning": "fraction of scanned nodes with parsed outgoing edges, not edge completeness",
                           "unresolvedTargetLines": unresolved},
        "note": (f"{len(nodes) - len(with_out)} node(s) show no outgoing edges. "
                 f"A node with no layout and a node with no pointers are "
                 f"INDISTINGUISHABLE here, so this graph is a lower bound. Do "
                 f"not compute dominators or exact retained size from it -- use "
                 f"`retained`, which uses the scanner's own dominator tree."),
    }


# --------------------------------------------------------------------------
# zones -- fragmentation versus retention
# --------------------------------------------------------------------------

ZONE = re.compile(r"^Zone (?P<zone>\S+): Overall size: (?P<cap>[\d.,]+\s*\w*); "
                  r"(?P<nodes>[\d,]+) nodes malloced for (?P<live>[\d.,]+\s*\w*) "
                  r"\((?P<pct>[\d.]+)% of capacity\)")


def zones(graph: Path) -> Dict[str, Any]:
    """Allocator capacity versus live payload.

    Low utilisation is a signal, not proof of fragmentation, churn, or resident
    waste. Keep allocator capacity separate from physical footprint.
    """
    require_graph(graph)
    result = run(["heap", "-z", str(graph)], timeout=600)
    out = checked_output(result)
    found = []
    malformed = 0
    for number, line in enumerate(out.splitlines(), 1):
        m = ZONE.match(line.strip())
        if m:
            capacity = m.group("cap")
            live = m.group("live")
            # `heap -z` uses unitless integers for byte-sized quantities.
            cap_size = capacity if re.search(r"[A-Za-z]", capacity) else capacity + " bytes"
            live_size = live if re.search(r"[A-Za-z]", live) else live + " bytes"
            if parse_size(cap_size) is None or parse_size(live_size) is None:
                raise ToolError("unrecognized allocator size unit")
            found.append({
                "zone": m.group("zone"),
                "capacity": parse_size(cap_size), "capacityText": capacity,
                "capacityApproximate": _size_approximate(cap_size),
                "nodes": int(m.group("nodes").replace(",", "")),
                "liveBytes": parse_size(live_size), "liveText": live,
                "liveBytesApproximate": _size_approximate(live_size),
                "utilisationPercent": float(m.group("pct")),
                "evidenceLine": number,
            })
        elif "Overall size:" in line:
            malformed += 1
    declared = re.search(r"^Process \d+:\s*(\d+) zones?\b", out, re.M)
    if malformed or (not found and not (declared and declared.group(1) == "0")):
        raise ToolError("no complete recognized allocator-zone inventory; no utilisation conclusion")
    if declared and int(declared.group(1)) != len(found):
        raise ToolError("allocator-zone count does not match parsed inventory")
    low = [z for z in found if z["utilisationPercent"] <= 25]
    return {
        "operation": "ok", "parseStatus": "recognized", "command": command_evidence(result),
        "zones": found,
        "lowUtilisation": low,
        "lowUtilisationThresholdPercent": 25,
        "note": ("Low live-payload/capacity utilisation is a signal for further "
                 "allocator and VM investigation, not proof of fragmentation, churn, "
                 "or resident waste. Retention can coexist."
                 if low else
                 "No parsed zone is at or below the 25% utilisation threshold. "
                 "This is not an overall memory-health finding." if found else
                 "The reader explicitly reported zero zones; allocator utilisation is unavailable."),
    }


# --------------------------------------------------------------------------
# history
# --------------------------------------------------------------------------

HISTORY_MODES = {
    "by-size": ["-allBySize"],
    "by-count": ["-allByCount"],
    "events": ["-allEvents"],
    "call-tree": ["-callTree"],
    "peak": ["-highWaterMark", "-callTree"],
}


def history(graph: Path, mode: str = "by-size", limit: int = 30,
            address: Optional[str] = None) -> Dict[str, Any]:
    """Allocation provenance. Requires the target to have run with logging.

    `peak` additionally requires FULL MallocStackLogging -- lite records current
    allocations only, with no history to find a high-water mark in.
    """
    _bound(limit)
    require_graph(graph)
    if mode not in HISTORY_MODES:
        raise ToolError(f"mode must be one of: {', '.join(HISTORY_MODES)}")

    if address:
        if mode != "by-size":
            raise ToolError("address-specific history cannot be combined with an aggregate --mode")
        if not re.fullmatch(r"0x[0-9a-f]+", address, re.I):
            raise ToolError("address must be hexadecimal, selected from this snapshot")
        address = address.lower()
    args = ["-fullStacks", address] if address else HISTORY_MODES[mode]
    result = run(["malloc_history", str(graph)] + args, timeout=900)
    out = checked_output(result)
    if not re.search(r"^malloc_history Report Version:", out, re.M):
        raise ToolError("unrecognized malloc_history output; allocation records are unknown")

    peak = None
    m = re.search(r"High water mark of allocated heap \+ VM memory:\s*(.+?)\s*"
                  r"at malloc stack log record index\s*(\d+)", out)
    if m:
        peak = {"highWaterMark": m.group(1).strip(), "recordIndex": int(m.group(2))}
    fp = re.search(r"Physical footprint \(peak\):\s*(\S+)", out)

    raw_lines = out.splitlines()
    numbered = [(i, line) for i, line in enumerate(raw_lines, 1) if line.strip()]
    header_end = next((i + 1 for i, (_, line) in enumerate(numbered)
                       if line.startswith("----")), 1)
    body = numbered[header_end:]
    record = re.compile(r"^(?:\d[\d,]* calls? for [\d,]+ bytes:|"
                        r"(?:VM_)?(?:ALLOC|DEALLOC|FREE|REALLOC)\s+0x)")
    records = [line for _, line in body if record.match(line)]
    has_call_tree = bool(re.search(r"^Call graph:\s*$", out, re.M) and
                         any(DOM_LINE.match(line) for _, line in body))
    unavailable = re.search(r"(?:no (?:allocation history|stack (?:logs?|records?)|"
                            r"malloc stack logging information)|"
                            r"MallocStackLogging was not enabled)", out, re.I)
    available = bool(records or has_call_tree or peak)
    if not available and not unavailable:
        raise ToolError("malloc_history completed without recognized records or an explicit "
                        "history-unavailable result; no absence conclusion is supported")
    # A report may include current-allocation stacks without freed-allocation
    # history. Never derive either capability from the container's magic bytes.
    full_history = True if (peak or (mode == "events" and records)) else None
    if unavailable and not available:
        full_history = False
    sample = []
    sample_numbers = []
    clipped = False
    remaining = 65536
    for number, line in body[:limit]:
        data = line.encode("utf-8")
        take = min(4096, remaining)
        if take <= 0:
            clipped = True
            break
        if len(data) > take:
            clipped = True
        value = data[:take].decode("utf-8", errors="ignore")
        sample.append(value)
        sample_numbers.append(number)
        remaining -= len(value.encode("utf-8"))
    selection = _selection(len(body), limit)
    selection.update({"returned": len(sample), "truncated": clipped or len(sample) < len(body),
                      "byteLimit": 65536, "lineByteLimit": 4096,
                      "bytesReturned": 65536 - remaining})

    return {
        "mode": "address" if address else mode,
        "address": address,
        "operation": "ok", "parseStatus": "recognized",
        "parseScope": "report markers and bounded raw records; not normalized event/frame details",
        "command": command_evidence(result),
        "exit": result["exit"],
        "hasAllocationHistory": full_history,
        "allocationRecordsAvailable": available,
        "historyStatus": "observed" if full_history else "unavailable" if full_history is False else "unknown",
        "lines": len(raw_lines),
        "highWaterMark": peak,
        "physicalFootprintPeak": fp.group(1) if fp else None,
        "sample": sample,
        "sampleLineNumbers": sample_numbers,
        "selection": selection,
        "note": ("Recorded allocation evidence is available for this query. "
                 "This is a bounded raw extract, not a complete event parser or "
                 "proof that logging covered the whole process lifetime."
                 if available else
                 "The reader explicitly reports unavailable history for this query. "
                 "That is a capability limitation, not proof of no allocations."),
        "peakNote": ("Physical footprint peak and heap+VM high-water mark are "
                     "different quantities measured differently. Never "
                     "substitute one for the other."),
    }
