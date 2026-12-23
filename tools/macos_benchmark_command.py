#!/usr/bin/env python3
"""One command per isolated accounting process; no aggregate concurrent-child deltas."""
import argparse
import json
import os
from pathlib import Path
import resource
import subprocess
import time


def main():
    p=argparse.ArgumentParser();p.add_argument('--output',type=Path,required=True);p.add_argument('command',nargs=argparse.REMAINDER)
    a=p.parse_args();command=a.command[1:] if a.command[:1]==['--'] else a.command
    if not command:raise ValueError('command required')
    # x mode prevents a resumed collector overwriting original command evidence.
    with a.output.open('x') as f:
        os.chmod(a.output,0o600);start=time.monotonic_ns()
        proc=subprocess.run(command,capture_output=True,text=True,timeout=45)
        end=time.monotonic_ns();usage=resource.getrusage(resource.RUSAGE_CHILDREN);wrapper=resource.getrusage(resource.RUSAGE_SELF)
        json.dump(dict(command=command,started_ns=start,finished_ns=end,exit_code=proc.returncode,
            stdout=proc.stdout,stderr=proc.stderr,child_user_seconds=usage.ru_utime,child_system_seconds=usage.ru_stime,
            child_max_rss_bytes=usage.ru_maxrss,wrapper_cpu_seconds=wrapper.ru_utime+wrapper.ru_stime,wrapper_max_rss_bytes=wrapper.ru_maxrss,accounting='Darwin waited command tree; excludes detached processes and OS encoder services'),f)
        f.write('\n')
    return proc.returncode

if __name__=='__main__':raise SystemExit(main())
