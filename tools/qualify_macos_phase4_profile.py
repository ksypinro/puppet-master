#!/usr/bin/env python3
"""Supplemental K07 native form regression, preserving owned evidence and cleanup."""
import argparse
import hashlib
import json
import time
import subprocess
from pathlib import Path
from check_macos_phase4_gate import current_source_inventory
from qualify_macos_phase4 import validate_scope, pinned_binaries, PACKAGE
from macos_phase4_live import FixtureSession


def run(session):
    session.launch()
    session.observe()
    text = 'K07 owned receipt 😀 e\u0301'
    prepared = session.request('profile.native.prepare', dict(bundle_id=session.bundle,
        pid=session.process.pid, window_title='macOS Driver Fixture', text=text,
        destination='Fixture inbox', allow_foreground=True, allow_replace=True,
        idempotency_key='k07-prepare'))['result']
    before = session.events()
    if any(e['operation'] in {'submit','acceptance'} for e in before):
        raise AssertionError('preparation submitted the draft')
    session.request('profile.native.submit', dict(prepare_token=prepared['prepare_token'],
        allow_foreground=True, idempotency_key='k07-submit'))
    deadline=time.monotonic()+5
    while True:
        result=session.request('profile.native.reconcile',dict(prepare_token=prepared['prepare_token']))['result']
        if result.get('state')=='accepted':break
        if time.monotonic()>=deadline:raise AssertionError('public acceptance did not settle')
        time.sleep(.1)
    events=session.events()
    submits=[e for e in events if e['operation']=='submit']
    acceptance=[e for e in events if e['operation']=='acceptance']
    if len(submits)!=1 or submits[0]['value']!=text or len(acceptance)!=1 or not result['acceptance_id'].endswith(acceptance[0]['value']):
        raise AssertionError('independent application acceptance disagrees with receipt')
    refusal=session.request('profile.native.submit',dict(prepare_token=prepared['prepare_token'],
        allow_foreground=True,idempotency_key='k07-must-not-repeat'),allow_error=True)
    if refusal.get('result',{}).get('code')!='PREPARE_EXPIRED':
        raise AssertionError('used prepare token was accepted again')
    if len([e for e in session.events() if e['operation']=='submit'])!=1:
        raise AssertionError('submission repeated')
    return result


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--run-dir',type=Path,required=True)
    parser.add_argument('--scope-file',type=Path,required=True)
    parser.add_argument('--driver-binary',type=Path,required=True)
    parser.add_argument('--fixture-binary',type=Path,required=True)
    args=parser.parse_args()
    allowed,authorization=validate_scope(args.scope_file,'regression')
    if not allowed:parser.error(authorization)
    driver,fixture=pinned_binaries(args.driver_binary,args.fixture_binary)
    output=args.run_dir.resolve();output.mkdir(mode=0o700,parents=True,exist_ok=False)
    before=current_source_inventory()
    command=['swift','build','--package-path',str(PACKAGE)]
    location=subprocess.run([*command,'--show-bin-path'],capture_output=True,text=True,timeout=30,check=True)
    expected=Path(location.stdout.strip()).resolve()
    if driver.parent!=expected or fixture.parent!=expected:
        parser.error('pinned executables do not match the current source build output directory')
    built=subprocess.run(command,capture_output=True,text=True,timeout=300)
    (output/'build.stdout.txt').write_text(built.stdout)
    (output/'build.stderr.txt').write_text(built.stderr)
    for name in ['build.stdout.txt','build.stderr.txt']:(output/name).chmod(0o600)
    if built.returncode:raise RuntimeError('source build failed; inspect retained logs')
    session=FixtureSession(driver,fixture,output,'K07-native-form')
    report=dict(schema='macos.driver.phase4_profile_regression',schema_version=1,
        authorization_id=authorization,source_hashes_before=before,
        binary_sha256=hashlib.sha256(driver.read_bytes()).hexdigest(),
        fixture_sha256=hashlib.sha256(fixture.read_bytes()).hexdigest(),
        oracle_run_id=session.run_id,fixture_bundle=session.bundle,status='fail')
    try:
        report['acceptance']=run(session);report['status']='pass'
    except Exception as error:
        report['reason']=str(error)
    finally:
        report['cleanup']=session.cleanup()
        report['source_hashes_after']=current_source_inventory()
        report['sources_unchanged']=before==report['source_hashes_after']
        if not report['cleanup']['complete'] or not report['sources_unchanged']:report['status']='fail'
        report['artifacts']=[]
        for path in sorted(output.rglob('*')):
            if path.is_file() and not path.is_symlink():
                path.chmod(0o600)
                report['artifacts'].append(dict(path=str(path.relative_to(output)),sha256=hashlib.sha256(path.read_bytes()).hexdigest()))
        path=output/'profile-regression.json';path.write_text(json.dumps(report,indent=2,sort_keys=True)+'\n');path.chmod(0o600)
    print(json.dumps(dict(report=str(path),status=report['status'],reason=report.get('reason'))))
    return 0 if report['status']=='pass' else 1


if __name__=='__main__':raise SystemExit(main())
