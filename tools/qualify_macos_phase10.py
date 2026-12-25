#!/usr/bin/env python3
"""Run selected owned Phase 10 suites with immutable inputs and retained evidence.

No model calls or host configuration changes. Unselected/environmental coverage is
reported explicitly and prevents this scoped runner from claiming release readiness.
"""
from __future__ import annotations

import argparse
import datetime
import hashlib
import json
import os
import platform
import resource
import socketserver
import subprocess
import sys
import threading
import time
import uuid
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
PACKAGE = ROOT / 'runtime/macos-driver'
SUITES = ('offline', 'native', 'browser', 'resources', 'replacement', 'storage-pressure')
REMAINING = {
    'T07-real-session-transitions': 'Reserved account: permission revocation, lock/logout and sleep/wake.',
    'T09-display-input-configurations': 'Reserved hardware/input configurations and coordinate calibration.',
    'T10-T14-media-content-delivery': 'Recording transition/gap/recovery, temporal video interpretation and additional delivery reliability evidence.',
    'T12-storage-pressure': 'One owned screenshot ENOSPC atomicity case is implemented; multi-operation exhaustion and recovery variants remain unqualified.',
    'T26-native-process-replacement': 'Owned restart/no-dispatch case passes; concurrent replacement, stale-window and target-reuse races remain unqualified.',
    'T32-T38-real-app-matrix': 'Explicit per-app operation recipes and owned scratch documents.',
    'T36-activity-monitor': 'Source-semantic comparison with the selected Activity Monitor view.',
    'O03-observer-overhead': 'Repeated matched baselines, host noise controls and predeclared release limits.',
    'phase9-model-human-gates': 'Phase 9 passed under the user-authorized GPT-6.1-Sol model-review substitution for its text-only scope; human review was not supplied and the original human-only gate remains open.',
    'multi-os-device': 'Additional reserved OS/build/device configurations.',
}


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def sources():
    paths = []
    for folder in ('Sources', 'Schemas', 'Fixtures', 'Tests', 'browser'):
        paths.extend(p for p in (PACKAGE / folder).rglob('*') if p.is_file()
                     and not set(p.parts) & {'node_modules', '__pycache__'})
    paths.extend(ROOT / 'tools' / name for name in (
        'qualify_macos_phase10.py', 'phase10_integrated_smoke.py', 'qualify_macos_offline.py',
        'macos_model_media.py', 'test_macos_model_media.py', 'test_phase10_qualification.py',
        'qualify_macos_replacement.py', 'test_macos_replacement.py',
        'macos_media_derivative.py', 'test_macos_media_derivative.py',
        'qualify_macos_storage_pressure.py', 'test_macos_storage_pressure.py'))
    paths.extend((ROOT / 'evals/macos-driver/harness').glob('*.py'))
    paths.extend((ROOT / 'evals/macos-driver/tests').glob('*.py'))
    paths.append(ROOT / 'skills/macos-driver/SKILL.md')
    return {str(p.relative_to(ROOT)): digest(p) for p in sorted(paths)}


def retained_artifacts(directory):
    # Exclude only the self-referential root manifest. Nested report.json files
    # contain suite verdicts and must be bound just like other evidence.
    return {str(p.relative_to(directory)): {'sha256': digest(p), 'bytes': p.stat().st_size}
            for p in directory.rglob('*')
            if p.is_file() and not p.is_symlink() and p != directory / 'report.json'}


def run_command(command, directory, ceiling):
    before = resource.getrusage(resource.RUSAGE_CHILDREN)
    began = time.monotonic_ns()
    status = 'fail'
    exit_code = None
    with (directory / 'stdout.log').open('w') as stdout, (directory / 'stderr.log').open('w') as stderr:
        try:
            proc = subprocess.run(command, cwd=ROOT, stdout=stdout, stderr=stderr,
                                  timeout=ceiling, check=False)
            exit_code = proc.returncode
            status = 'pass' if exit_code == 0 else 'blocked' if exit_code == 2 else 'fail'
        except subprocess.TimeoutExpired:
            status = 'fail'
    after = resource.getrusage(resource.RUSAGE_CHILDREN)
    return {'verdict': status, 'command': command, 'returncode': exit_code,
            'deadline_seconds': ceiling, 'started_uptime_ns': str(began),
            'finished_uptime_ns': str(time.monotonic_ns()),
            'elapsed_ms': (time.monotonic_ns() - began) / 1e6,
            'child_user_cpu_seconds': after.ru_utime - before.ru_utime,
            'child_system_cpu_seconds': after.ru_stime - before.ru_stime,
            'measurement_scope': 'whole subprocess tree including harness; not observer overhead',
            'stdout_sha256': digest(directory / 'stdout.log'),
            'stderr_sha256': digest(directory / 'stderr.log')}


class Echo(socketserver.BaseRequestHandler):
    def handle(self):
        self.request.settimeout(2)
        data = self.request.recv(4096)
        self.request.sendall(data)


def resources(directory):
    cases = []
    with socketserver.ThreadingTCPServer(('127.0.0.1', 0), Echo) as server:
        server.daemon_threads = True
        thread = threading.Thread(target=server.serve_forever, kwargs={'poll_interval': .05}, daemon=True)
        thread.start()
        try:
            for mode in ('idle', 'cpu', 'memory', 'file', 'network'):
                child = directory / mode
                child.mkdir()
                output = child / 'scratch'
                output.mkdir()
                command = [sys.executable, str(PACKAGE / 'Fixtures/ResourceWorker/worker.py'),
                           '--mode', mode, '--duration', '.5', '--output-dir', str(output)]
                if mode == 'network':
                    command += ['--port', str(server.server_address[1])]
                case = run_command(command, child, 10)
                case['case'] = mode
                if case['verdict'] == 'pass':
                    try:
                        oracle = json.loads((child / 'stdout.log').read_text())
                        if oracle['operations'] <= 0 or not oracle['temporary_file_removed'] or list(output.iterdir()):
                            raise ValueError('resource oracle or cleanup failed')
                        case['oracle'] = oracle
                    except (ValueError, KeyError):
                        case['verdict'] = 'fail'
                cases.append(case)
        finally:
            server.shutdown()
            thread.join(timeout=2)
    return {'verdict': 'pass' if all(c['verdict'] == 'pass' for c in cases) else 'fail',
            'cases': cases, 'loopback_peer_closed': not thread.is_alive(),
            'scope': 'bounded workload execution and cleanup; no disk/network telemetry accuracy claim'}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--suite', choices=SUITES, action='append', required=True)
    parser.add_argument('--run-dir', type=Path, default=ROOT / 'evals/macos-driver/results' /
                        ('phase10-' + uuid.uuid4().hex))
    args = parser.parse_args()
    if platform.system() != 'Darwin':
        parser.error('qualification requires macOS')
    os.umask(0o077)
    directory = args.run_dir.resolve()
    directory.mkdir(mode=0o700, parents=True, exist_ok=False)
    initial = sources()
    report = {'schema': 'macos.driver.phase10.runner', 'version': 1,
              'recorded_at': datetime.datetime.now(datetime.timezone.utc).isoformat(),
              'host': platform.platform(), 'python': platform.python_version(),
              'authority': 'owned synthetic fixtures only; no TCC/display/sleep/account changes',
              'input_sha256': initial, 'cases': [], 'overall_verdict': 'partial',
              'release_ready': False, 'remaining': REMAINING}
    commands = {
        'offline': ([sys.executable, str(ROOT / 'tools/qualify_macos_offline.py'),
                     '--out', str(directory / 'offline/qualification.json')], 180),
        'native': ([sys.executable, str(ROOT / 'tools/phase10_integrated_smoke.py'),
                    '--run-dir', str(directory / 'native/evidence')], 180),
        'browser': ([sys.executable, str(PACKAGE / 'browser/tests/qualification.py'),
                     '--require-native', '--out', str(directory / 'browser/qualification.json')], 2100),
        'replacement': ([sys.executable, str(ROOT / 'tools/qualify_macos_replacement.py'),
                         '--run-dir', str(directory / 'replacement/evidence')], 120),
        'storage-pressure': ([sys.executable, str(ROOT / 'tools/qualify_macos_storage_pressure.py'),
                              '--run-dir', str(directory / 'storage-pressure/evidence')], 180),
    }
    for suite in SUITES:
        if suite not in args.suite:
            report['cases'].append({'case': suite, 'verdict': 'not_run'})
            continue
        child = directory / suite
        child.mkdir()
        try:
            case = resources(child) if suite == 'resources' else run_command(*(
                commands[suite][0], child, commands[suite][1]))
        except Exception as error:
            case = {'verdict': 'fail', 'error_class': type(error).__name__}
        report['cases'].append({'case': suite, **case})
        print(f'{suite}: {case["verdict"]}', flush=True)
        (directory / 'report.json').write_text(json.dumps(report, indent=2) + '\n')
    report['inputs_unchanged'] = initial == sources()
    failures = any(c['verdict'] == 'fail' for c in report['cases']) or not report['inputs_unchanged']
    report['overall_verdict'] = 'fail' if failures else 'partial'
    report['retained_artifacts'] = retained_artifacts(directory)
    (directory / 'report.json').write_text(json.dumps(report, indent=2) + '\n')
    print(json.dumps({'overall_verdict': report['overall_verdict'], 'report': str(directory / 'report.json')}))
    return 1 if failures else 2 if any(c['verdict'] == 'blocked' for c in report['cases']) else 0


if __name__ == '__main__':
    raise SystemExit(main())
