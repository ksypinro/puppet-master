#!/usr/bin/env python3
"""Run one owned native-fixture UI/capture/telemetry/journal/replay workflow."""
from __future__ import annotations

import argparse
import datetime
import hashlib
import json
import os
import plistlib
import secrets
import shutil
import signal
import subprocess
import sys
import time
import tempfile
import uuid
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
PACKAGE = ROOT / 'runtime/macos-driver'
BINARY = PACKAGE / '.build/debug/macos-driver'
_ACTIVE_RESULT = None
sys.path.insert(0, str(PACKAGE / 'browser/tests'))
from integration import DriverRequestFailure


def request(binary, env, operation, payload):
    envelope = {"schema": "macos.driver.request", "schema_version": 1,
                "request_id": payload['request_id'] if operation == 'ui.action' else str(uuid.uuid4()),
                "operation": operation, "payload": payload}
    began = time.monotonic_ns()
    proc = subprocess.run([str(binary), "request", "--stdin"], input=json.dumps(envelope),
                          text=True, capture_output=True, env=env, timeout=90)
    evidence = {"request": envelope, "stdout": proc.stdout, "stderr": proc.stderr,
                "returncode": proc.returncode, "started_uptime_ns": str(began),
                "finished_uptime_ns": str(time.monotonic_ns())}
    with (Path(env["MACOS_DRIVER_STATE_DIR"]).parent / "requests.jsonl").open("a") as output:
        output.write(json.dumps(evidence) + "\n")
    response = json.loads(proc.stdout)
    if proc.returncode:
        raise DriverRequestFailure("Driver request failed", response.get("result", {}).get("code"))
    return response


def validate_media(receipt, path, bundle, pid, generation):
    if (receipt.get("bundle_id"), receipt.get("pid"), receipt.get("process_start_time_ns")) != (bundle, pid, generation):
        raise AssertionError("capture target identity changed")
    if receipt.get("sha256") != hashlib.sha256(path.read_bytes()).hexdigest():
        raise AssertionError("capture hash does not match retained bytes")
    if min(receipt["width"], receipt["height"], path.stat().st_size) <= 0:
        raise AssertionError("empty capture")
    if int(receipt["capture_finished_uptime_ns"]) < int(receipt["capture_started_uptime_ns"]):
        raise AssertionError("capture clock reversed")


def decode_recording(path, requested_ms):
    probe, decoder = shutil.which('ffprobe'), shutil.which('ffmpeg')
    if not probe or not decoder:
        raise DriverRequestFailure('Independent video decoding requires ffprobe and ffmpeg', 'DECODER_UNAVAILABLE')
    metadata = json.loads(subprocess.check_output([
        probe, '-v', 'error', '-count_frames', '-show_streams', '-show_format',
        '-of', 'json', str(path)], text=True, timeout=30))
    video = [stream for stream in metadata['streams'] if stream['codec_type'] == 'video']
    if len(video) != 1 or any(stream['codec_type'] == 'audio' for stream in metadata['streams']):
        raise AssertionError('expected exactly one video track and no audio')
    duration = float(metadata['format']['duration'])
    if int(video[0].get('nb_read_frames', '0')) < 1 or not requested_ms / 2000 <= duration <= requested_ms / 1000 + 2:
        raise AssertionError('decoded frames or duration outside declared bounds')
    decoded = subprocess.run([decoder, '-v', 'error', '-xerror', '-i', str(path),
                              '-map', '0:v:0', '-f', 'null', '-'],
                             text=True, capture_output=True, timeout=30)
    if decoded.returncode:
        raise AssertionError('independent full-stream video decoding failed')
    return {'verdict': 'pass', 'decoded_frames': int(video[0]['nb_read_frames']),
            'duration_seconds': duration, 'audio_tracks': 0,
            'duration_bounds_seconds': [requested_ms / 2000, requested_ms / 1000 + 2],
            'decoder': subprocess.check_output([decoder, '-version'], text=True).splitlines()[0],
            'metadata': metadata, 'scope': 'decodability and track/duration assertions; no visual-content oracle'}


def qualify_model_image(path, artifact, expected, output):
    from macos_model_media import inspect_draft
    from host import HostError
    try:
        response, receipt = inspect_draft(path, artifact)
    except HostError as error:
        output.write_text(json.dumps(error.receipt or {'status': 'host_unavailable'}, indent=2) + '\n')
        raise DriverRequestFailure('Model image transport unavailable; receipt retained', 'MODEL_MEDIA_UNAVAILABLE') from None
    receipt['independent_oracle'] = {
        'expected_text_sha256': hashlib.sha256(expected.encode()).hexdigest(),
        'exact_match': response['readable'] and response['draft_text'] == expected,
        'oracle_in_model_prompt': False,
    }
    output.write_text(json.dumps(receipt, indent=2) + '\n')
    if not receipt['independent_oracle']['exact_match']:
        raise AssertionError('model did not read the exact random marker from delivered pixels')
    return {'verdict': 'pass', 'receipt_path': str(output), 'artifact_id': artifact['artifact_id'],
            'sha256': artifact['sha256'], 'exact_marker_match': True,
            'scope': 'single image read; no native video or temporal comprehension claim'}


def extract_first_frame(video, recording, output):
    from host import validate_png
    decoder, probe = shutil.which('ffmpeg'), shutil.which('ffprobe')
    if not decoder or not probe:
        raise DriverRequestFailure('Frame extraction requires ffmpeg and ffprobe', 'DECODER_UNAVAILABLE')
    source_hash = hashlib.sha256(video.read_bytes()).hexdigest()
    if source_hash != recording['sha256']:
        raise AssertionError('video bytes changed before frame extraction')
    metadata = json.loads(subprocess.check_output([
        probe, '-v', 'error', '-select_streams', 'v:0', '-show_frames',
        '-show_entries', 'frame=best_effort_timestamp_time', '-of', 'json', str(video)],
        text=True, timeout=30))
    pts = metadata['frames'][0]['best_effort_timestamp_time']
    subprocess.run([decoder, '-v', 'error', '-xerror', '-n', '-i', str(video),
                    '-map', '0:v:0', '-frames:v', '1', '-pix_fmt', 'rgb24', str(output)],
                   check=True, capture_output=True, timeout=30)
    data = output.read_bytes()
    dimensions = validate_png(data)
    if hashlib.sha256(video.read_bytes()).hexdigest() != source_hash:
        raise AssertionError('video bytes changed during frame extraction')
    return {'artifact_id': uuid.uuid4().hex, 'mime_type': 'image/png', 'path': str(output),
            'sha256': hashlib.sha256(data).hexdigest(), **dimensions,
            'parent_artifact_id': recording['artifact_id'], 'parent_sha256': source_hash,
            'transform': {'type': 'decoded_video_frame', 'video_stream_index': 0,
                          'decoded_frame_index': 0, 'presentation_seconds': pts,
                          'pixel_format': 'rgb24', 'spatial_resize': False}}


def _run_integrated(root, recording_ms, model_media=False):
    global _ACTIVE_RESULT
    doctor = json.loads(subprocess.check_output([str(BINARY), 'doctor'], text=True))['result']
    if not doctor['accessibility_trusted']:
        raise DriverRequestFailure('Accessibility trust is unavailable', 'ACCESSIBILITY_PERMISSION_REQUIRED')
    fixture = root / 'DriverFixture.app'
    executable = fixture / 'Contents/MacOS/macos-driver-fixture'
    executable.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(PACKAGE / '.build/debug/macos-driver-fixture', executable)
    bundle = 'org.puppetmaster.DriverFixture.Phase10.' + uuid.uuid4().hex
    with (fixture / 'Contents/Info.plist').open('wb') as out:
        plistlib.dump({'CFBundleIdentifier': bundle, 'CFBundleExecutable': 'macos-driver-fixture',
                       'CFBundleName': 'DriverFixture', 'CFBundlePackageType': 'APPL'}, out)
    result = {'schema': 'macos.driver.phase10.integrated_smoke', 'version': 2,
              'recorded_at': datetime.datetime.now(datetime.timezone.utc).isoformat(),
              'host': {'os_version': doctor['os_version'], 'architecture': doctor['architecture'],
                       'gui_session': doctor['gui_session']},
              'fixture': 'owned SwiftUI native fixture', 'task_content': 'synthetic only',
              'capabilities': {}, 'stages': [], 'verdict': 'fail'}
    _ACTIVE_RESULT = result
    app_pid = None
    state = root / 'state'
    state.mkdir(mode=0o700)
    oracle_directory = tempfile.TemporaryDirectory(prefix='phase10-oracle-')
    oracle = Path(oracle_directory.name) / 'oracle.jsonl'
    env = os.environ | {'MACOS_DRIVER_BROWSER_CONSENT': 'deny', 'MACOS_DRIVER_STATE_DIR': str(state),
                        'MACOS_DRIVER_FIXTURE_ORACLE_PATH': str(oracle)}
    subprocess.run(['open', '-n', '-a', str(fixture), '--env',
                    f'MACOS_DRIVER_FIXTURE_ORACLE_PATH={oracle}'], check=True)

    def owned_apps():
        rows = json.loads(subprocess.check_output([str(BINARY), 'apps', '--json'], text=True))['result']
        return [app for app in rows if app.get('bundle_id') == bundle]

    try:
        deadline = time.monotonic() + 15
        observation = None
        while time.monotonic() < deadline:
            matches = owned_apps()
            if len(matches) == 1:
                app_pid = matches[0]['pid']
                try:
                    observation = request(BINARY, env, 'ui.observe',
                        {'bundle_id': bundle, 'pid': app_pid,
                         'window_title': 'macOS Driver Fixture', 'include_values': True})['result']
                    break
                except AssertionError:
                    pass
            time.sleep(.2)
        if observation is None:
            raise RuntimeError('owned fixture window did not become observable')
        process = observation['process']
        generation = process['start_time_ns']
        result['fixture_build_sha256'] = hashlib.sha256(executable.read_bytes()).hexdigest()
        result['stages'].append('unique owned fixture window observed')

        screenshot = root / 'fixture.png'
        began = time.monotonic()
        capture = request(BINARY, env, 'capture.screenshot',
            {'bundle_id': bundle, 'pid': app_pid, 'window_title': observation['window_title'],
             'output_path': str(screenshot)})['result']
        validate_media(capture, screenshot, bundle, app_pid, generation)
        result['capabilities']['window_screenshot'] = {
            'verdict': 'pass', 'sha256': capture['sha256'], 'bytes': screenshot.stat().st_size,
            'width': capture['width'], 'height': capture['height'],
            'window_bound': capture['bundle_id'] == bundle and capture['pid'] == app_pid,
            'duration_ms': round((time.monotonic() - began) * 1000)}
        result['stages'].append('window-scoped screenshot captured and receipt journaled')

        if recording_ms:
            video = root / 'fixture.mp4'
            recording = request(BINARY, env, 'capture.recording', {
                'bundle_id': bundle, 'pid': app_pid, 'window_title': observation['window_title'],
                'output_path': str(video), 'duration_ms': recording_ms})['result']
            validate_media(recording, video, bundle, app_pid, generation)
            if recording.get('duration_ms', 0) <= 0:
                raise AssertionError('recording has no positive media duration')
            result['capabilities']['window_recording'] = {
                'verdict': 'pass', 'receipt': recording, 'bytes': video.stat().st_size,
                'independent_decode': decode_recording(video, recording_ms),
                'scope': 'finalization and independent full-stream decode; visual transition and model delivery remain unqualified'}
        else:
            result['capabilities']['window_recording'] = {'verdict': 'not_run'}

        began = time.monotonic()
        draft_text = 'Media marker ' + secrets.token_hex(6) if model_media else 'Phase 10 synthetic integrated fixture receipt'
        prepared = request(BINARY, env, 'profile.native.prepare', {
            'bundle_id': bundle, 'pid': app_pid, 'window_title': observation['window_title'],
            'text': draft_text, 'destination': 'Fixture inbox',
            'allow_foreground': True, 'allow_replace': True, 'idempotency_key': 'phase10-native-prepare'
        })['result']
        if oracle.exists() and oracle.read_text().strip():
            raise AssertionError('draft preparation produced a submission')
        if model_media:
            # Only the owned fixture is captured. The random marker stays out of
            # the model prompt; the parent checks the returned visible text.
            image_path = root / 'model-fixture.png'
            image_receipt = request(BINARY, env, 'capture.screenshot', {
                'bundle_id': bundle, 'pid': app_pid, 'window_title': observation['window_title'],
                'output_path': str(image_path)})['result']
            validate_media(image_receipt, image_path, bundle, app_pid, generation)
            result['capabilities']['model_image_delivery'] = qualify_model_image(
                image_path, image_receipt, draft_text, root / 'model-image-receipt.json')
            if recording_ms:
                media_video = root / 'model-fixture.mp4'
                video_receipt = request(BINARY, env, 'capture.recording', {
                    'bundle_id': bundle, 'pid': app_pid, 'window_title': observation['window_title'],
                    'output_path': str(media_video), 'duration_ms': recording_ms})['result']
                validate_media(video_receipt, media_video, bundle, app_pid, generation)
                decoded = decode_recording(media_video, recording_ms)
                frame_path = root / 'model-frame.png'
                frame_receipt = extract_first_frame(media_video, video_receipt, frame_path)
                (root / 'model-frame-provenance.json').write_text(json.dumps(frame_receipt, indent=2) + '\n')
                from macos_media_derivative import derive_png
                preview = root / 'model-frame-preview.png'
                preview_receipt = derive_png(frame_path, frame_receipt, preview,
                                            frame_receipt['width'] * 2, frame_receipt['height'] * 2)
                (root / 'model-frame-preview-provenance.json').write_text(json.dumps(preview_receipt, indent=2) + '\n')
                result['capabilities']['model_recording_frame_delivery'] = qualify_model_image(
                    preview, preview_receipt, draft_text, root / 'model-frame-receipt.json') | {
                        'frame_provenance': frame_receipt, 'preview_provenance': preview_receipt,
                        'independent_video_decode': decoded}
            # Media calls can exceed the preparation TTL. Refresh the reversible
            # draft and receipt binding with a new key before the single submit.
            prepared = request(BINARY, env, 'profile.native.prepare', {
                'bundle_id': bundle, 'pid': app_pid, 'window_title': observation['window_title'],
                'text': draft_text, 'destination': 'Fixture inbox', 'allow_foreground': True,
                'allow_replace': True, 'idempotency_key': 'phase10-native-prepare-after-media'})['result']
        submitted = request(BINARY, env, 'profile.native.submit', {
            'prepare_token': prepared['prepare_token'], 'allow_foreground': True,
            'idempotency_key': 'phase10-native-submit'})['result']
        accepted = None
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline:
            accepted = request(BINARY, env, 'profile.native.reconcile',
                               {'prepare_token': prepared['prepare_token']})['result']
            if accepted.get('state') == 'accepted':
                break
            time.sleep(.1)
        ledger = [json.loads(line) for line in oracle.read_text().splitlines()] if oracle.exists() else []
        commits = [row for row in ledger if row.get('operation') == 'submit']
        if accepted is None or accepted.get('state') != 'accepted' or len(commits) != 1:
            raise AssertionError('independent native fixture oracle did not confirm exactly one accepted submission')
        if not any(accepted['acceptance_id'].endswith(row.get('value', ''))
                   for row in ledger if row.get('operation') == 'acceptance'):
            raise AssertionError('receipt does not match the independent fixture oracle')
        result['capabilities']['native_submit'] = {
            'verdict': 'pass', 'independent_commit_count': len(commits),
            'accepted': True, 'duration_ms': round((time.monotonic() - began) * 1000)}
        result['stages'].append('single synthetic native submission reconciled to independent oracle')

        began = time.monotonic()
        proc_metrics = request(BINARY, env, 'process.sample', {
            'bundle_id': bundle, 'pid': app_pid, 'process_start_time_ns': generation})['result']
        metrics_identity = proc_metrics.get('process', {})
        identity_matched = (metrics_identity.get('pid') == app_pid
                            and metrics_identity.get('start_time_ns') == generation
                            and metrics_identity.get('bundle_id') == bundle)
        if not identity_matched:
            raise AssertionError('process metrics did not preserve fixture process identity')
        result['capabilities']['process_metrics'] = {
            'verdict': 'pass', 'identity_matched': identity_matched,
            'available_fields': sorted(k for k, v in proc_metrics.items() if v is not None),
            'duration_ms': round((time.monotonic() - began) * 1000)}
        began = time.monotonic()
        host_metrics = request(BINARY, env, 'system.sample', {'interval_ms': 250})['result']
        result['capabilities']['host_metrics'] = {
            'verdict': 'pass', 'source_fields': sorted(host_metrics),
            'duration_ms': round((time.monotonic() - began) * 1000)}
        result['stages'].append('process identity-bound and host telemetry sampled')
        try:
            request(BINARY, env, 'process.sample', {
                'bundle_id': bundle, 'pid': app_pid, 'process_start_time_ns': str(int(generation) + 1)})
        except DriverRequestFailure as error:
            if error.code != 'TARGET_LOST':
                raise
        else:
            raise AssertionError('stale process generation was accepted')
        result['capabilities']['stale_process_generation'] = {
            'verdict': 'pass', 'scope': 'injected mismatched identity; not live process replacement'}

        events = request(BINARY, env, 'journal.list', {'limit': 500})['result']
        replay = request(BINARY, env, 'journal.replay', {'limit': 500})['result']
        bundle_dir = root / 'evidence-bundle'
        export = request(BINARY, env, 'evidence.export', {'output_dir': str(bundle_dir)})['result']
        imported = request(BINARY, env, 'evidence.replay', {'bundle_dir': str(bundle_dir)})['result']
        if not (len(events) == len(replay['events']) == len(imported['events']) > 0):
            raise AssertionError('journal replay event counts differ')
        if imported.get('executor') != 'absent' or not export.get('manifest_sha256'):
            raise AssertionError('import executor or export integrity receipt invalid')
        result['capabilities']['journal_replay'] = {
            'verdict': 'pass', 'live_events': len(events), 'live_replay_events': len(replay['events']),
            'bundle_replay_events': len(imported['events']),
            'bundle_sha256': export.get('manifest_sha256'),
            'executor_absent_on_import': imported.get('executor') == 'absent'}
        result['stages'].append('journal exported and both live and imported evidence replayed')
        result['verdict'] = 'pass'
    finally:
        for app in owned_apps():
            try:
                os.kill(app['pid'], signal.SIGTERM)
            except ProcessLookupError:
                pass
        deadline = time.monotonic() + 5
        while owned_apps() and time.monotonic() < deadline:
            time.sleep(.1)
        if oracle.exists():
            shutil.copy2(oracle, root / 'oracle.jsonl')
        oracle_directory.cleanup()
        result['cleanup'] = {'owned_app_terminated': not owned_apps(),
                             'evidence_retained': str(root)}
        if not result['cleanup']['owned_app_terminated']:
            result['verdict'] = 'fail'
            raise RuntimeError('owned fixture cleanup incomplete')
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--run-dir', type=Path, default=ROOT / 'evals/macos-driver/results' /
                        ('phase10-native-' + uuid.uuid4().hex))
    parser.add_argument('--recording-ms', type=int, default=1000)
    parser.add_argument('--model-media', action='store_true',
                        help='Send owned synthetic screenshot and decoded frame to GPT-6-Luna low through Codex CLI')
    args = parser.parse_args()
    if args.recording_ms != 0 and not 250 <= args.recording_ms <= 60000:
        parser.error('recording-ms must be 0 (skip) or 250..60000')
    root = args.run_dir.resolve()
    root.mkdir(mode=0o700, parents=True, exist_ok=False)
    os.umask(0o077)
    inputs = [BINARY, PACKAGE / '.build/debug/macos-driver-fixture', Path(__file__).resolve()]
    if args.model_media:
        inputs += [ROOT / 'tools/macos_model_media.py', ROOT / 'tools/macos_media_derivative.py']
        inputs += sorted((ROOT / 'evals/macos-driver/harness').glob('*.py'))
    hashes = {str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest() for p in inputs}
    try:
        record = _run_integrated(root, args.recording_ms, args.model_media)
    except Exception as error:
        record = _ACTIVE_RESULT or {'schema': 'macos.driver.phase10.integrated_smoke', 'version': 2,
                                    'recorded_at': datetime.datetime.now(datetime.timezone.utc).isoformat(),
                                    'scope': 'owned synthetic native fixture; no real app content'}
        record['verdict'] = 'blocked' if getattr(error, 'code', None) in {
            'CAPTURE_UNAVAILABLE', 'ACCESSIBILITY_PERMISSION_REQUIRED', 'DECODER_UNAVAILABLE', 'MODEL_MEDIA_UNAVAILABLE'} else 'fail'
        record['failure'] = {'error_class': type(error).__name__, 'error_code': getattr(error, 'code', None), 'message': str(error)[:1000]}
    record['input_sha256'] = hashes
    record['inputs_unchanged'] = all(hashlib.sha256((ROOT / name).read_bytes()).hexdigest() == digest
                                     for name, digest in hashes.items())
    if not record['inputs_unchanged']:
        record['verdict'] = 'fail'
    output = root / 'report.json'
    output.write_text(json.dumps(record, indent=2) + '\n')
    print(json.dumps({'verdict': record['verdict'], 'output': str(output)}))
    return 0 if record['verdict'] == 'pass' else 2 if record['verdict'] == 'blocked' else 1


if __name__ == '__main__':
    raise SystemExit(main())
