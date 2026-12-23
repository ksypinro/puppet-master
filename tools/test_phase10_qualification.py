"""Offline assertions for the Phase 10 evidence runner."""
import hashlib
import json
import tempfile
import unittest
from types import SimpleNamespace
from pathlib import Path
from unittest.mock import patch

import phase10_integrated_smoke as smoke
import qualify_macos_phase10 as runner


class QualificationTests(unittest.TestCase):
    def setUp(self):
        self.scratch = tempfile.TemporaryDirectory()
        self.addCleanup(self.scratch.cleanup)
        self.path = Path(self.scratch.name) / 'image.png'
        self.path.write_bytes(b'fixture')
        self.receipt = {'bundle_id': 'fixture', 'pid': 10, 'process_start_time_ns': '20',
                        'sha256': hashlib.sha256(b'fixture').hexdigest(), 'width': 1, 'height': 1,
                        'capture_started_uptime_ns': '1', 'capture_finished_uptime_ns': '2'}

    def test_media_identity_and_hash(self):
        smoke.validate_media(self.receipt, self.path, 'fixture', 10, '20')
        for key, value in [('pid', 11), ('sha256', 'wrong'), ('width', 0),
                           ('capture_finished_uptime_ns', '0')]:
            with self.subTest(field=key), self.assertRaises(AssertionError):
                smoke.validate_media(self.receipt | {key: value}, self.path, 'fixture', 10, '20')

    def test_action_request_preserves_inner_request_id(self):
        env = {'MACOS_DRIVER_STATE_DIR': str(Path(self.scratch.name) / 'state')}
        with patch.object(smoke.subprocess, 'run', return_value=SimpleNamespace(
                returncode=0, stdout='{"result":{}}', stderr='')) as call:
            smoke.request(Path('/fixture/driver'), env, 'ui.action', {'request_id': 'action-1'})
        envelope = json.loads(call.call_args.kwargs['input'])
        self.assertEqual(envelope['request_id'], envelope['payload']['request_id'])

    def test_decode_requires_available_decoder(self):
        with patch.object(smoke.shutil, 'which', return_value=None):
            with self.assertRaises(smoke.DriverRequestFailure) as error:
                smoke.decode_recording(self.path, 1000)
            self.assertEqual(error.exception.code, 'DECODER_UNAVAILABLE')

    def test_decoder_rejects_audio_empty_and_bad_duration(self):
        base = {'streams': [{'codec_type': 'video', 'nb_read_frames': '3'}],
                'format': {'duration': '1'}}
        variants = [base | {'streams': base['streams'] + [{'codec_type': 'audio'}]},
                    base | {'streams': [{'codec_type': 'video', 'nb_read_frames': '0'}]},
                    base | {'format': {'duration': '50'}}]
        for metadata in variants:
            with self.subTest(metadata=metadata), patch.object(smoke.shutil, 'which', return_value='/tool'), \
                    patch.object(smoke.subprocess, 'check_output', return_value=json.dumps(metadata)), \
                    self.assertRaises(AssertionError):
                smoke.decode_recording(self.path, 1000)

    def test_command_failure_preserves_logs(self):
        result = runner.run_command(['/usr/bin/false'], Path(self.scratch.name), 2)
        self.assertEqual(result['verdict'], 'fail')
        self.assertEqual(result['returncode'], 1)
        self.assertTrue((Path(self.scratch.name) / 'stderr.log').exists())

    def test_unrun_matrix_cannot_be_empty(self):
        self.assertIn('phase9-model-human-gates', runner.REMAINING)
        self.assertIn('T07-real-session-transitions', runner.REMAINING)
        self.assertIn('storage-pressure', runner.SUITES)
        self.assertIn('T12-storage-pressure', runner.REMAINING)

    def test_nested_reports_are_hash_bound(self):
        root = Path(self.scratch.name)
        (root / 'report.json').write_text('{}')
        (root / 'native').mkdir()
        nested = root / 'native/report.json'
        nested.write_text('{"verdict":"pass"}')
        artifacts = runner.retained_artifacts(root)
        self.assertNotIn('report.json', artifacts)
        self.assertEqual(artifacts['native/report.json']['sha256'], hashlib.sha256(nested.read_bytes()).hexdigest())


if __name__ == '__main__':
    unittest.main()
