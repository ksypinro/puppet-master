#!/usr/bin/env python3
"""Owned headed native picker cancellation and browser handback qualification."""
import json, os, subprocess
from integration import BINARY, run

def main():
    doctor=json.loads(subprocess.check_output([str(BINARY),'doctor'],text=True))['result']
    if not doctor['accessibility_trusted']:
        print(json.dumps({'case':'native-picker-handoff','verdict':'blocked','reason':'runtime_accessibility_permission_required','executed':False}))
        return
    os.environ['MACOS_DRIVER_HEADED']='1'
    os.environ['MACOS_DRIVER_NATIVE_HANDOFF']='1'
    run()

if __name__=='__main__':main()
