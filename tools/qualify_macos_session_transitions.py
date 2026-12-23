#!/usr/bin/env python3
"""Collect one explicitly authorized reserved-session checkpoint; never cause a transition."""
import argparse
import json
from pathlib import Path
import subprocess
from macos_phase4_session import capture,VARIANTS,scope_check


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--campaign',type=Path,required=True)
    p.add_argument('--scope-file',type=Path,required=True)
    p.add_argument('--driver-binary',type=Path,required=True)
    p.add_argument('--fixture-binary',type=Path,required=True)
    p.add_argument('--variant',choices=sorted(VARIANTS),required=True)
    p.add_argument('--phase',choices=['before','blocked','restored'],required=True)
    a=p.parse_args();scope_check(a.scope_file.absolute())
    package=Path(__file__).resolve().parents[1]/'runtime/macos-driver'
    command=['swift','build','--package-path',str(package)]
    location=subprocess.run(command+['--show-bin-path'],capture_output=True,text=True,check=True,timeout=30)
    expected=Path(location.stdout.strip()).resolve()
    if a.driver_binary.resolve()!=expected/'macos-driver' or a.fixture_binary.resolve()!=expected/'macos-driver-fixture':
        raise ValueError('pinned binaries must match the source-bound default build')
    subprocess.run(command,check=True,timeout=180)
    print(json.dumps(capture(a.campaign.absolute(),a.scope_file.absolute(),a.driver_binary.resolve(),a.fixture_binary.resolve(),a.variant,a.phase)))
    return 0

if __name__=='__main__':raise SystemExit(main())
