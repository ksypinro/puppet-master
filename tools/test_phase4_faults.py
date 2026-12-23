import json
import tempfile
import unittest
from pathlib import Path
from macos_phase4_faults import POINTS, ordered_points, await_barrier, release_barrier

class FaultTests(unittest.TestCase):
    def test_seed_reproduces_every_ordering_without_sleep_races(self):
        self.assertEqual(ordered_points(42), ordered_points(42))
        self.assertEqual(set(ordered_points(42)), set(POINTS))
        self.assertNotEqual(ordered_points(1), ordered_points(2))
    def test_acknowledgment_and_release_are_identity_bound(self):
        with tempfile.TemporaryDirectory() as root:
            root = Path(root); nonce = 'n'*32
            for point in POINTS:
                ack = root / (point+'.'+nonce+'.entered')
                ack.write_text(json.dumps(dict(point=point, nonce=nonce, action_id='a'))); ack.chmod(0o600)
                self.assertEqual(await_barrier(root, point, nonce)['action_id'], 'a')
                release_barrier(root, point, nonce)
                with self.assertRaises(FileExistsError): release_barrier(root, point, nonce)
            with self.assertRaises(TimeoutError): await_barrier(root, 'before_call', 'x'*32, .01)

class IndependentFixtureBarrierTests(unittest.TestCase):
    def test_fixture_ack_protocol_is_separate_from_driver_nonce_protocol(self):
        from macos_phase4_faults import await_fixture_barrier, release_fixture_barrier
        with tempfile.TemporaryDirectory() as root:
            root=Path(root); point='after_apply_commit'
            ack=root/(point+'.entered'); ack.write_text(point+'\n'); ack.chmod(0o600)
            self.assertEqual(await_fixture_barrier(root,'apply','after'),point)
            release_fixture_barrier(root,point)
            self.assertTrue((root/(point+'.release')).exists())
