import hashlib
import json
from pathlib import Path
import tempfile
import unittest
from unittest import mock
import check_macos_phase4_gate as gate
from check_macos_phase4_gate import artifact_errors

class GateOracleIdentityTests(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory();self.addCleanup(self.temp.cleanup)
        self.root=Path(self.temp.name);self.oracle=self.root/'oracle.jsonl'
        self.event=dict(schema='macos.driver.fixture_oracle',schema_version=1,sequence=1,
                        run_id='run',case_id='A01-OP-press',instance_id='window',operation='apply',value='1')
    def record(self,event=None):
        self.oracle.write_text(json.dumps(event or self.event)+'\n');self.oracle.chmod(0o600)
        return dict(case_id='A01-OP-press',oracle_independent=True,oracle_run_id='run',fixture_bundle='ai.puppetmaster.phase4.run-owned',
                    artifacts=[dict(path='oracle.jsonl',sha256=hashlib.sha256(self.oracle.read_bytes()).hexdigest())])
    def testIntegrityBoundOracleStillNeedsCorrectRunAndCaseIdentity(self):
        self.assertEqual(artifact_errors(self.record(),self.root/'report.json'),[])
        for changes in [dict(run_id='other'),dict(case_id='other'),dict(sequence=True),dict(schema_version=True),dict(truncated=True)]:
            record=self.record(dict(self.event,**changes))
            self.assertTrue(artifact_errors(record,self.root/'report.json'))
    def testMissingIdentityAndUnsafePermissionsRemainInvalid(self):
        record=self.record();record.pop('oracle_run_id')
        self.assertTrue(artifact_errors(record,self.root/'report.json'))
        record=self.record();self.oracle.chmod(0o644)
        self.assertTrue(artifact_errors(record,self.root/'report.json'))
    def testChangedOracleBytesNeverInheritPass(self):
        record=self.record();self.oracle.write_text('{}\n')
        errors=artifact_errors(record,self.root/'report.json')
        self.assertTrue(any('hash mismatch' in e for e in errors))
        self.assertTrue(any('malformed' in e for e in errors))

    def testStaleOrUncleanReportsCannotIncrementCurrentPassCount(self):
        inventory = {'source.swift': 'current'}
        inputs = {}
        for name in ['macos-driver', 'macos-driver-fixture']:
            binary = self.root / name; binary.write_bytes(b'fixture build')
            inputs[str(binary)] = gate.digest(binary)
        path = self.root / 'report.json'; output = self.root / 'gate.json'
        for stale, clean, expected in [(False, True, 1), (True, True, 0), (False, False, 0)]:
            with self.subTest(stale=stale, clean=clean):
                hashes = {'source.swift': 'old'} if stale else inventory
                report = dict(schema='macos.driver.phase4_qualification',schema_version=1,suite='semantic',
                    verdict='pass',cases=[dict(case_id='A01-OP-press',status='pass')],
                    source_hashes_before=hashes,source_hashes_after=hashes,sources_unchanged=True,
                    cleanup=dict(complete=clean),host=dict(platform='test',machine='test'),
                    preflight_input_hashes=inputs,postflight_input_hashes=inputs,execution=dict(build_exit_code=0))
                path.write_text(json.dumps(report)); path.chmod(0o600)
                with mock.patch.object(gate,'current_source_inventory',return_value=inventory), \
                     mock.patch.object(gate,'artifact_errors',return_value=[]), mock.patch('sys.stdout'):
                    gate.main(['--report',str(path),'--output',str(output)])
                ledger = json.loads(output.read_text())
                self.assertEqual(ledger['required_cases_passed'],expected)
                self.assertEqual(ledger['case_status']['A01-OP-press'],'pass' if expected else 'invalid_evidence')
