#!/usr/bin/env python3
"""Run the Phase 4 Python suite, refusing an empty discovery result."""
from pathlib import Path
import sys
import unittest


def main() -> int:
    suite = unittest.defaultTestLoader.discover(str(Path(__file__).parent), pattern="test_phase4_*.py")
    count = suite.countTestCases()
    if count == 0:
        sys.stderr.write("Phase 4 Python discovery found zero tests; qualification refused.\n")
        return 2
    result = unittest.TextTestRunner(verbosity=2).run(suite)
    return 0 if result.wasSuccessful() else 1


if __name__ == "__main__":
    raise SystemExit(main())
