#!/usr/bin/env python3
"""Run the owned Phase 7 qualification matrix and retain blocked native cases."""
import argparse, datetime, hashlib, json, os, platform, subprocess, sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[3]

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path, default=ROOT/'docs/macos-driver/phase-7-qualification.json')
    parser.add_argument('--require-native', action='store_true')
    args = parser.parse_args()
    cases = []
    cuts = ['before_intent','after_intent','after_dispatch_marker','before_input','after_input','before_response','before_outcome']
    for name, script, overrides in [('core-browsing','core.test.mjs',{}), ('core-browsing-headed','core.test.mjs',{'MACOS_DRIVER_HEADED':'1'}), ('mcp-server','mcp_integration.py',{}), ('browser-headless','integration.py',{}), ('browser-headed','integration.py',{'MACOS_DRIVER_HEADED':'1'})] + [(f'crash-{cut}','integration.py',{'MACOS_DRIVER_BROWSER_FAULT':cut}) for cut in cuts] + [('native-form','native-integration.py',{}),('native-picker-handoff','native-handoff.py',{})]:
        env = dict(os.environ)
        for key in ('MACOS_DRIVER_HEADED','MACOS_DRIVER_BROWSER_FAULT','MACOS_DRIVER_NATIVE_HANDOFF'): env.pop(key,None)
        env.update(overrides)
        try:
            command = ['node','--test',str(HERE/script)] if script.endswith('.mjs') else [sys.executable,str(HERE/script)]
            proc = subprocess.run(command,env=env,text=True,capture_output=True,timeout=180)
            passed = {'summary':[line for line in proc.stdout.splitlines() if line.startswith(('✔','ℹ pass','ℹ fail'))]} if script.endswith('.mjs') else None
            evidence = (passed or json.loads(proc.stdout)) if proc.returncode == 0 else {'stdout':proc.stdout[-4000:],'stderr':proc.stderr[-8000:]}
            verdict = evidence.get('verdict','pass') if proc.returncode == 0 else 'fail'
        except (subprocess.TimeoutExpired,json.JSONDecodeError) as error:
            evidence = {'error':str(error)}; verdict = 'fail'
        cases.append({'case':name,'verdict':verdict,'evidence':evidence})
        print(f'{name}: {verdict}',flush=True)
    sources = {}
    package = ROOT/'runtime/macos-driver'
    for folder in ('Sources','Schemas','Fixtures','Tests','browser'):
        for file in sorted((package/folder).rglob('*')):
            if file.is_file() and not any(part in ('node_modules','__pycache__') for part in file.parts):
                sources[str(file.relative_to(ROOT))] = hashlib.sha256(file.read_bytes()).hexdigest()
    report = {'schema':'macos.driver.phase7.qualification','version':1,'recorded_at':datetime.datetime.now(datetime.timezone.utc).isoformat(),'platform':platform.platform(),'node':subprocess.check_output(['node','--version'],text=True).strip(),'playwright':json.loads((package/'browser/package.json').read_text())['dependencies']['playwright-core'],'route':'borrowed_cdp','ownership':'harness_owned_disposable_profile','cases':cases,'source_sha256':sources}
    report['verdict'] = 'fail' if any(c['verdict']=='fail' for c in cases) else 'blocked' if any(c['verdict'] in ('blocked','not_run') for c in cases) else 'pass'
    args.out.parent.mkdir(parents=True,exist_ok=True)
    args.out.write_text(json.dumps(report,indent=2)+'\n')
    return 1 if report['verdict']=='fail' else 2 if args.require_native and report['verdict']!='pass' else 0

if __name__ == '__main__': raise SystemExit(main())
