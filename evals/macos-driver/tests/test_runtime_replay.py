"""Exercise the built Swift importer with adversarial local evidence, never GUI input."""
import hashlib
import json
import os
import subprocess
import tempfile
import unittest
import zipfile
from pathlib import Path
ROOT=Path(__file__).resolve().parents[3]
BIN=ROOT/'runtime/macos-driver/.build/debug/macos-driver'

class RuntimeReplayTests(unittest.TestCase):
    def setUp(self):
        if not BIN.is_file():self.skipTest('build Swift debug runtime before the native replay qualification suite')
        self.tmp=tempfile.TemporaryDirectory();self.addCleanup(self.tmp.cleanup)
        self.root=Path(self.tmp.name);self.bundle=self.root/'bundle'
        self.env=os.environ|{'MACOS_DRIVER_STATE_DIR':str(self.root/'state')}
        result=self.cli('export','--output-dir',str(self.bundle))
        self.assertEqual(result.returncode,0,result.stdout)
    def cli(self,*args):
        return subprocess.run([str(BIN),*args],env=self.env,capture_output=True,text=True,timeout=15)
    def add_event(self,kind,details):
        manifest=json.loads((self.bundle/'manifest.json').read_text())
        event={'sequence':1,'event_id':'event-1','run_id':'run-1','session_id':'session-1','episode_id':'episode-1',
               'attempt_id':'attempt-1','action_id':'action-1','request_id':'request-1','event_type':kind,
               'timestamp':'2026-09-29T00:00:00Z','monotonic_ns':'1','clock':'fixture-clock','details':details}
        raw=json.dumps([event]).encode();(self.bundle/'events.json').write_bytes(raw)
        manifest.update(events_size_bytes=str(len(raw)),events_sha256=hashlib.sha256(raw).hexdigest(),events_count=1,
            clock_mappings=[{'clock_id':'fixture-clock','source':'journal_event',
                'mapping':'UTC and monotonic timestamp are paired per event only; no cross-session clock conversion'}])
        (self.bundle/'manifest.json').write_text(json.dumps(manifest))
    def test_embedded_command_is_data_and_replay_is_deterministic_without_mutation(self):
        sentinel=self.root/'must-not-exist'
        self.add_event('action.dispatch_possible',json.dumps({'command':'touch '+str(sentinel),'target_id':'stale-tab'}))
        first=self.cli('replay','--bundle-dir',str(self.bundle));second=self.cli('replay','--bundle-dir',str(self.bundle))
        self.assertEqual(first.returncode,0,first.stdout);self.assertEqual(json.loads(first.stdout),json.loads(second.stdout))
        result=json.loads(first.stdout)['result'];self.assertEqual(result['executor'],'absent');self.assertFalse(result['complete'])
        self.assertFalse(sentinel.exists());self.assertEqual(result['actions'][0]['outcome'],'unknown')
    def test_archive_bomb_is_refused_without_extraction(self):
        archive=self.root/'evil.zip'
        with zipfile.ZipFile(archive,'w',compression=zipfile.ZIP_DEFLATED) as z:
            z.writestr('../escape','X'*1048576)
        result=self.cli('replay','--bundle-dir',str(archive));self.assertNotEqual(result.returncode,0)
        self.assertFalse((self.root/'escape').exists())
    def test_symlink_and_forged_manifest_are_refused(self):
        (self.bundle/'events.json').unlink();(self.bundle/'events.json').symlink_to(self.root/'outside')
        (self.root/'outside').write_text('[]')
        self.assertNotEqual(self.cli('replay','--bundle-dir',str(self.bundle)).returncode,0)
    def test_unrecognized_browser_event_does_not_claim_complete_replay(self):
        self.add_event('browser.action.reconciled','{}')
        event_file=self.bundle/'events.json'
        events=json.loads(event_file.read_text())
        events.append(events[0]|{'sequence':2,'event_id':'event-2','event_type':'browser.future_unknown_event'})
        raw=json.dumps(events).encode();event_file.write_bytes(raw)
        manifest_file=self.bundle/'manifest.json';manifest=json.loads(manifest_file.read_text())
        manifest.update(events_count=2,events_size_bytes=str(len(raw)),events_sha256=hashlib.sha256(raw).hexdigest())
        manifest_file.write_text(json.dumps(manifest))
        response=self.cli('replay','--bundle-dir',str(self.bundle))
        self.assertEqual(response.returncode,0,response.stdout)
        result=json.loads(response.stdout)['result'];self.assertFalse(result['complete'])
        self.assertIn('unsupported_browser_event:action-1',result['gaps'])
        self.assertEqual(result['actions'][0]['outcome'],'reconciled_accepted')

    def test_explicit_unknown_outcome_is_a_gap_not_completion(self):
        self.add_event('action.outcome_committed',json.dumps({'dispatch':'may_have_dispatched','outcome':'outcome_unknown','verification':'unknown'}))
        result=self.cli('replay','--bundle-dir',str(self.bundle));self.assertEqual(result.returncode,0,result.stdout)
        replay=json.loads(result.stdout)['result'];self.assertFalse(replay['complete'])
        self.assertIn('action_outcome_unknown:action-1',replay['gaps'])
if __name__=='__main__':unittest.main()
