# Validation and qualification

Run the portable regression suite from the repository root:

```sh
python3 -B -m unittest discover -s skills/ios-memory-debugger/scripts -p 'test_*.py' -v
```

Set `MEMGRAPH_TEST_GRAPH=<ABSOLUTE_GRAPH_PATH>` for the same discovery command
to include the optional native reader check instead of skipping it.

It covers target binding, non-capturing probes, single-attempt capture evidence,
process disappearance/replacement, incomplete footprint recordings, reader
errors/timeouts/signals/output limits, real-format incoming references and full
class labels, production dominator parsing/ranking, graph coverage, zones, and
history. Capture/target tests mock processes; subprocess-runner tests use owned
short-lived Python children, not application targets.

For an existing authorized graph on a compatible Mac:

```sh
python3 -B skills/ios-memory-debugger/scripts/test_selftest.py --graph <GRAPH> -v
python3 -B skills/ios-memory-debugger/scripts/memgraph_query.py summary <GRAPH> --json --evidence-dir <OWNED_DIR>
python3 -B skills/ios-memory-debugger/scripts/memgraph_query.py classes <GRAPH> --json --evidence-dir <OWNED_DIR>
```

In the research workspace, the optional owned fixture is
`.research/memory-graph-2026-09-13/qualification-approved/after.memgraph`.
It is not bundled with an installed skill. Its oracle is four leaks totaling
82,032 bytes. Node `0x1030a1b10` has one incoming strong `_peer` reference;
`NSConcreteMutableData (Bytes Storage)` and `NSConcreteMutableData` are distinct
groups. Its `retainedCache` array is `0x1030a19a0`. These addresses belong only
to this fixture.

Use these oracles to test native `layout`, `paths`, `objects`, `retained`,
`biggest`, `graph`, `zones`, `history`, and before/after `diff` results.
An absent selected address must never become a clean zero-root explanation:
native rejection produces failure; explicit recognized not-found/unavailable
results must keep their limited meaning. Preserve exits, stderr, parse status,
graph hash, and macOS/Xcode versions with any qualification result.

Passing portable tests is not live qualification. The saved fixture establishes
selected native offline behavior only on the reader version actually tested.
Historical app-scale timings do not qualify revised collectors or parsers.
Before claiming live Simulator support, run an authorized known-target capture
and verify identity, checkpoint, artifact, and final app state. Qualify Sparrow
lifecycle/intent scenarios separately. Device support requires a real signed
test run or supplied graph with provenance; it is not established here.

## Verification record — 2026-09-15

On macOS 26.5.1 (25F80), Xcode 27.0 (27A5194q):

- All 113 tests passed with the optional saved-graph check enabled.
- All 16 end-to-end native CLI assertions passed: before/after summaries,
  class/object inventory, incoming typed/untyped references, zero-root versus
  invalid-address handling, retained/cache ranking, bounded bulk graph, zones,
  address/event/peak history, and bounded snapshot differences.
- Bulk graph parsing explicitly returned partial evidence for one unresolved
  target (888 scanned allocations, 558 deduplicated edges). Exit 3 was the
  expected outcome, not a test failure or completeness claim.
- An independent offline investigation recovered the fixture cycle and
  allocation origins. No live Sparrow, Simulator, or device capture was run.
- Python 3.9 syntax, local reference links, and diff whitespace checks passed.
  The standard skill validator lacked PyYAML in the available Python runtimes;
  frontmatter was checked with Ruby YAML and the applicable key/name rules.

These results qualify the tested assertions, not every scenario or toolchain.
