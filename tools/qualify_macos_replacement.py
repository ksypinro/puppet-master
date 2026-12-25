#!/usr/bin/env python3
"""Qualify stale native references across replacement of an owned fixture app."""
import argparse
import datetime
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import signal
import subprocess
import tempfile
import time
import uuid

from phase10_integrated_smoke import ROOT, PACKAGE, BINARY, request, DriverRequestFailure


def nodes(elements):
    for element in elements:
        yield element
        yield from nodes(element.get('children', []))


def stale_action(observation):
    buttons = [node for node in nodes(observation['elements']) if node.get('identifier') == 'fixture.apply']
    if len(buttons) != 1:
        raise AssertionError('fixture Apply button must resolve uniquely')
    button = buttons[0]
    process = observation['process']
    return {'schema': 'macos.driver.action_request', 'schema_version': 1,
            'request_id': uuid.uuid4().hex, 'idempotency_key': uuid.uuid4().hex,
            'target': {'pid': process['pid'], 'bundle_id': process['bundle_id'],
                       'process_start_time_ns': process['start_time_ns'],
                       'window_title': observation['window_title'], 'snapshot_id': observation['snapshot_id'],
                       'ref': button['ref'], 'expected_role': button['role'],
                       'expected_title': button['title'], 'expected_identifier': button['identifier']},
            'action': {'kind': 'press'}, 'timeout_ms': 5000, 'allow_foreground': True}


def run(root):
    os.umask(0o077)
    root.mkdir(mode=0o700, parents=True, exist_ok=False)
    report = {'schema': 'macos.driver.native_process_replacement', 'version': 1,
              'recorded_at': datetime.datetime.now(datetime.timezone.utc).isoformat(),
              'verdict': 'fail', 'scope': 'owned fixture restart; no unrelated app or account changes'}
    inputs = [Path(__file__).resolve(), ROOT / 'tools/phase10_integrated_smoke.py',
              BINARY, PACKAGE / '.build/debug/macos-driver-fixture']
    report['input_sha256'] = {str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest() for p in inputs}
    bundle = 'org.puppetmaster.DriverFixture.Replacement.' + uuid.uuid4().hex
    fixture = root / 'ReplacementFixture.app'
    executable = fixture / 'Contents/MacOS/macos-driver-fixture'
    executable.parent.mkdir(parents=True)
    shutil.copy2(inputs[-1], executable)
    with (fixture / 'Contents/Info.plist').open('wb') as out:
        plistlib.dump({'CFBundleIdentifier': bundle, 'CFBundleExecutable': 'macos-driver-fixture',
                      'CFBundleName': 'ReplacementFixture', 'CFBundlePackageType': 'APPL'}, out)

    def owned_apps():
        return [app for app in json.loads(subprocess.check_output([str(BINARY), 'apps', '--json'],
                    text=True, timeout=10))['result'] if app.get('bundle_id') == bundle]

    def stop_owned():
        for app in owned_apps():
            try:os.kill(app['pid'], signal.SIGTERM)
            except ProcessLookupError:pass
        deadline = time.monotonic() + 5
        while owned_apps() and time.monotonic() < deadline:time.sleep(.1)
        if owned_apps():raise AssertionError('owned fixture did not terminate')

    with tempfile.TemporaryDirectory(prefix='macos-replacement-oracle-') as scratch:
        oracle = Path(scratch) / 'oracle.jsonl'
        state = root / 'state'
        state.mkdir(mode=0o700)
        env = os.environ | {'MACOS_DRIVER_STATE_DIR': str(state)}

        def start_owned():
            subprocess.run(['open', '-n', '-a', str(fixture), '--env',
                            f'MACOS_DRIVER_FIXTURE_ORACLE_PATH={oracle}'], check=True, timeout=10)
            deadline = time.monotonic() + 15
            while time.monotonic() < deadline:
                apps = owned_apps()
                if len(apps) == 1:
                    try:
                        return request(BINARY, env, 'ui.observe', {'bundle_id': bundle,
                            'pid': apps[0]['pid'], 'window_title': 'macOS Driver Fixture', 'include_values': True})['result']
                    except DriverRequestFailure as error:
                        if error.code not in {'TARGET_LOST', 'OBSERVATION_UNAVAILABLE'}:raise
                time.sleep(.1)
            raise AssertionError('owned fixture failed to become observable')

        try:
            before = start_owned()
            old_action = stale_action(before)
            baseline = oracle.read_bytes() if oracle.exists() else b''
            stop_owned()
            after = start_owned()
            if before['process']['generation_token'] == after['process']['generation_token']:
                raise AssertionError('fixture generation did not change')
            try:request(BINARY, env, 'ui.action', old_action)
            except DriverRequestFailure as error:
                if error.code != 'TARGET_LOST':raise
                report['refusal'] = error.code
            else:raise AssertionError('old process reference was accepted')
            time.sleep(.3)
            verified = request(BINARY, env, 'ui.observe', {'bundle_id': bundle,
                'pid': after['process']['pid'], 'window_title': 'macOS Driver Fixture', 'include_values': True})['result']
            counter = [node for node in nodes(verified['elements']) if node.get('identifier') == 'fixture.counter']
            if len(counter) != 1 or (counter[0].get('value') or counter[0].get('title')) != 'Counter: 0':
                raise AssertionError('replacement fixture counter changed')
            if (oracle.read_bytes() if oracle.exists() else b'') != baseline:
                raise AssertionError('independent oracle observed a mutation')
            events = request(BINARY, env, 'journal.list', {'limit': 500})['result']
            if any(e.get('event_type') == 'action.dispatch_possible' for e in events):
                raise AssertionError('stale action reached possible-dispatch admission')
            report.update(verdict='pass', old_process=before['process'], new_process=after['process'],
                          new_counter_unchanged=True, independent_oracle_unchanged=True,
                          dispatch_markers=0, source_snapshot_id=before['snapshot_id'])
        except Exception as error:
            report['verdict'] = 'blocked' if getattr(error, 'code', None) == 'PERMISSION_REQUIRED' else 'fail'
            report['failure'] = {'class': type(error).__name__, 'code': getattr(error, 'code', None), 'message': str(error)[:1000]}
        finally:
            try:
                stop_owned()
                report['cleanup'] = {'owned_app_terminated': True}
            except Exception:
                report.update(verdict='fail', cleanup={'owned_app_terminated': False})
            (root / 'oracle.jsonl').write_bytes(oracle.read_bytes() if oracle.exists() else b'')
    report['inputs_unchanged'] = all(hashlib.sha256((ROOT / name).read_bytes()).hexdigest() == value
                                   for name, value in report['input_sha256'].items())
    if not report['inputs_unchanged']:report['verdict'] = 'fail'
    (root / 'report.json').write_text(json.dumps(report, indent=2) + '\n')
    return report


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--run-dir', type=Path, default=ROOT / 'evals/macos-driver/results' / ('native-replacement-' + uuid.uuid4().hex))
    args = parser.parse_args()
    result = run(args.run_dir.resolve())
    print(json.dumps({'verdict': result['verdict'], 'report': str(args.run_dir / 'report.json')}))
    raise SystemExit(0 if result['verdict'] == 'pass' else 2 if result['verdict'] == 'blocked' else 1)
