#!/usr/bin/env python3
"""Package existing OS/device evidence offline; never launch tests or change devices."""
import argparse
from pathlib import Path
from macos_phase4_devices import CASE, package
from macos_phase4_session import digest, load
from qualify_macos_phase4 import validate_scope


def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--plan', type=Path, required=True)
    p.add_argument('--report', type=Path, action='append', required=True)
    p.add_argument('--campaign', type=Path, required=True)
    p.add_argument('--scope-file', type=Path, required=True)
    a = p.parse_args(argv)
    valid, reason = validate_scope(a.scope_file, 'environment')
    if not valid: p.error(reason)
    scope = load(a.scope_file)
    if CASE not in scope.get('reopened_deferred_case_ids', []): p.error('OS/device coverage import must be explicitly reopened')
    try:
        print(package(a.plan, a.report, a.campaign, digest(a.scope_file)))
    except (OSError, ValueError, KeyError, TypeError, AssertionError) as error:
        p.error(str(error))
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
