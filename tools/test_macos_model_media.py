"""Offline transport and oracle checks; these tests never invoke a real model."""
import hashlib
import json
from pathlib import Path
import struct
import subprocess
import tempfile
import unittest
from types import SimpleNamespace
from unittest.mock import patch
import zlib

import macos_model_media as media
import phase10_integrated_smoke as smoke


def png():
    def chunk(kind, data):
        return struct.pack('>I', len(data)) + kind + data + struct.pack('>I', zlib.crc32(kind + data) & 0xffffffff)
    return b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', 1, 1, 8, 2, 0, 0, 0)) + chunk(b'IDAT', zlib.compress(b'\x00\xff\x00\x00')) + chunk(b'IEND', b'')


class MediaTests(unittest.TestCase):
    def setUp(self):
        self.scratch = tempfile.TemporaryDirectory()
        self.addCleanup(self.scratch.cleanup)
        self.path = Path(self.scratch.name) / 'image.png'
        self.path.write_bytes(png())
        self.artifact = {'artifact_id': 'image-1', 'mime_type': 'image/png', 'width': 1, 'height': 1,
                         'sha256': hashlib.sha256(png()).hexdigest()}
        self.host = SimpleNamespace(binary='/fixture/codex', model='gpt-6-luna', effort='low',
                                    catalog={}, overrides=['features.shell_tool=false'])

    def invoke(self, events, code=0):
        def fake(command, **kwargs):
            if command[0] == 'git':
                return subprocess.CompletedProcess(command, 0)
            self.assertEqual(Path(command[command.index('--image') + 1]).read_bytes(), png())
            self.assertNotIn('OPENROUTER_API_KEY', kwargs['env'])
            self.assertEqual(kwargs['input'], media.PROMPT)
            self.assertIn('read-only', command)
            self.assertIn('features.shell_tool=false', command)
            return subprocess.CompletedProcess(command, code, '\n'.join(json.dumps(e) for e in events), 'private diagnostic')
        with patch.object(media.subprocess, 'run', side_effect=fake):
            return media.inspect_draft(self.path, self.artifact, host=self.host)

    def success_events(self, response=None):
        return [{'type': 'thread.started', 'thread_id': 'request-1'},
                {'type': 'item.completed', 'item': {'type': 'reasoning', 'text': 'private reasoning'}},
                {'type': 'item.completed', 'item': {'type': 'agent_message', 'text': json.dumps(
                    response or {'readable': True, 'draft_text': 'fixture'})}},
                {'type': 'turn.completed', 'usage': {'input_tokens': 10, 'output_tokens': 2}}]

    def test_attachment_bytes_and_receipt(self):
        response, receipt = self.invoke(self.success_events())
        self.assertTrue(receipt['delivered'])
        self.assertEqual(receipt['provider_request_id'], 'request-1')
        self.assertEqual(receipt['sha256'], self.artifact['sha256'])
        self.assertNotIn('private reasoning', json.dumps(receipt))
        self.assertIsNone(receipt['cost_usd'])

    def test_rejects_hash_or_dimensions_before_host_call(self):
        for field, value in [('sha256', 'bad'), ('width', 2), ('mime_type', 'video/mp4')]:
            with self.subTest(field=field), patch.object(media.subprocess, 'run') as run:
                with self.assertRaises(ValueError):
                    media.inspect_draft(self.path, self.artifact | {field: value}, host=self.host)
                run.assert_not_called()

    def test_symlink_rejected(self):
        link = self.path.with_name('link.png')
        link.symlink_to(self.path)
        with self.assertRaises(OSError):media.inspect_draft(link, self.artifact, host=self.host)

    def test_transport_failure_is_not_delivery(self):
        with self.assertRaises(media.HostError) as error:self.invoke([], code=1)
        self.assertFalse(error.exception.receipt['delivered'])
        self.assertEqual(error.exception.receipt['status'], 'delivery_unknown')
        self.assertNotIn('private diagnostic', json.dumps(error.exception.receipt))

    def test_tool_invocation_is_rejected(self):
        with self.assertRaises(media.HostError):
            self.invoke([{'type': 'item.started', 'item': {'type': 'command_execution'}}])

    def test_completed_transport_does_not_imply_valid_response(self):
        with self.assertRaises(media.HostError) as error:
            self.invoke(self.success_events({'readable': False, 'draft_text': 'invented'}))
        self.assertTrue(error.exception.receipt['delivered'])
        self.assertNotIn('response', error.exception.receipt)

    def test_independent_oracle_rejects_wrong_content_and_retains_receipt(self):
        output = self.path.with_name('receipt.json')
        with patch.object(media, 'inspect_draft', return_value=(
                {'readable': True, 'draft_text': 'wrong'}, {'delivered': True})), self.assertRaises(AssertionError):
            smoke.qualify_model_image(self.path, self.artifact, 'expected', output)
        self.assertFalse(json.loads(output.read_text())['independent_oracle']['exact_match'])


if __name__ == '__main__':
    unittest.main()
