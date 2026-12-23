import json
import hashlib
from unittest.mock import patch
import check_macos_phase4_gate as gate
from pathlib import Path
import tempfile
import unittest
from macos_phase4_unknowns import CONTRACT_ID, REQUIRED_TESTS, safety_test_errors, target_exit_errors


class ExpectedUnknownContractTests(unittest.TestCase):
    def log(self):
        return '\n'.join(f"Test Case '-[MacOSDriverTests.{suite} {method}]' passed (0.001 seconds)." for suite,method in REQUIRED_TESTS)

    def test_requires_every_named_pass_exactly_once(self):
        self.assertEqual(safety_test_errors(self.log()), [])
        self.assertTrue(safety_test_errors('\n'.join(self.log().splitlines()[1:])))
        self.assertTrue(safety_test_errors(self.log().replace('passed (','started (')))
        self.assertTrue(safety_test_errors(self.log()+'\n'+self.log().splitlines()[0]))
        self.assertTrue(safety_test_errors(self.log().replace('passed (','failed (',1)))

    def test_unknown_and_operator_disposition_never_substitute_for_live_zero_dispatch(self):
        with tempfile.TemporaryDirectory() as root:
            root=Path(root);path=root/'drag-trace.json'
            case=dict(case_id='A01-OP-standard_drag',artifacts=[dict(path=path.name,sha256='validated_by_outer_gate')])
            target=dict(variant='target_exit',qualification_contract=CONTRACT_ID,cut='after_preparation_before_first_unit',
                post_dispatch_coverage='required_offline',retried=False,target_returncode=-15,
                receipt=dict(dispatch='not_dispatched',outcome='refused',emitted_units=0,cleanup='complete',verification='unverified'))
            path.write_text(json.dumps([target]))
            self.assertEqual(target_exit_errors(case,root/'report.json'),[])
            for change in [dict(receipt=dict(target['receipt'],outcome='unknown')),
                           dict(receipt=dict(target['receipt'],dispatch='dispatched',emitted_units=2)),
                           dict(receipt=dict(target['receipt'],cleanup='unresolved')),
                           dict(cut='after_down'),dict(qualification_contract='operator_abandoned'),
                           dict(retried=True),dict(target_returncode=None)]:
                path.write_text(json.dumps([dict(target,**change)]))
                self.assertTrue(target_exit_errors(case,root/'report.json'),change)

    def test_gate_requires_current_clean_integrity_bound_offline_proof(self):
        with tempfile.TemporaryDirectory() as root:
            root=Path(root); report_path=root/'report.json'; output=root/'gate.json'
            inventory={'source.swift':'current'}
            for defect in [None,'stale','cleanup','missing_test','tampered','failed']:
                commands=[]
                for case_id,stem in [('offline-swiftpm-suite','swift'),('offline-phase4-python-suite','python')]:
                    text=self.log() if stem=='swift' else 'Ran 1 test'
                    if defect=='missing_test' and stem=='swift': text='\n'.join(text.splitlines()[1:])
                    stdout=root/(stem+'.stdout');stderr=root/(stem+'.stderr')
                    stdout.write_text(text);stderr.write_text('');stdout.chmod(0o600);stderr.chmod(0o600)
                    commands.append(dict(case_id=case_id,exit_code=0,test_count=6 if stem=='swift' else 1,
                        stdout_artifact=stdout.name,stderr_artifact=stderr.name,
                        stdout_sha256=hashlib.sha256(stdout.read_bytes()).hexdigest(),
                        stderr_sha256=hashlib.sha256(stderr.read_bytes()).hexdigest()))
                if defect=='tampered': (root/'swift.stdout').write_text('tampered')
                hashes={'source.swift':'old'} if defect=='stale' else inventory
                report=dict(schema='macos.driver.phase4_qualification',schema_version=1,suite='offline',
                    verdict='fail' if defect=='failed' else 'pass',cases=[],source_hashes_before=hashes,source_hashes_after=hashes,
                    sources_unchanged=True,cleanup=dict(complete=defect!='cleanup'),host=dict(platform='test',machine='test'),
                    execution=dict(commands=commands))
                report_path.write_text(json.dumps(report));report_path.chmod(0o600)
                with patch.object(gate,'current_source_inventory',return_value=inventory),patch('sys.stdout'):
                    gate.main(['--report',str(report_path),'--output',str(output)])
                verdict=json.loads(output.read_text())
                self.assertEqual(verdict['expected_unknown_safety']['status'],
                    'qualified_offline' if defect is None else 'missing_current_evidence',defect)
                self.assertEqual(verdict['required_cases_passed'],0)
                self.assertFalse(verdict['phase4_complete'])
                self.assertFalse(verdict['expected_unknown_safety']['runtime_fences_affected'])

    def test_live_drag_cannot_pass_without_offline_companion(self):
        with tempfile.TemporaryDirectory() as root:
            root=Path(root);inputs={};inventory={'source.swift':'current'}
            for name in ['macos-driver','macos-driver-fixture']:
                binary=root/name;binary.write_text('build');inputs[str(binary)]=gate.digest(binary)
            report=dict(schema='macos.driver.phase4_qualification',schema_version=1,suite='regression',verdict='pass',
                cases=[dict(case_id=case_id,status='pass') for case_id in
                    ('A01-OP-standard_drag','A01-NEG-crash_after_possible_dispatch','A01-NEG-cleanup_after_cancel')],source_hashes_before=inventory,
                source_hashes_after=inventory,sources_unchanged=True,cleanup=dict(complete=True),
                host=dict(platform='test',machine='test'),preflight_input_hashes=inputs,postflight_input_hashes=inputs,
                execution=dict(build_exit_code=0))
            path=root/'report.json';path.write_text(json.dumps(report));path.chmod(0o600)
            output=root/'gate.json'
            with patch.object(gate,'current_source_inventory',return_value=inventory), \
                 patch.object(gate,'artifact_errors',return_value=[]),patch('sys.stdout'):
                gate.main(['--report',str(path),'--output',str(output)])
            result=json.loads(output.read_text())
            self.assertEqual(result['required_cases_passed'],0)
            for case_id in ('A01-OP-standard_drag','A01-NEG-crash_after_possible_dispatch','A01-NEG-cleanup_after_cancel'):
                self.assertEqual(result['case_status'][case_id],'missing_offline_safety_evidence')
            self.assertFalse(result['native_route_qualified'])

    def test_trace_is_bounded_and_mandatory_only_for_paired_row(self):
        with tempfile.TemporaryDirectory() as root:
            root=Path(root)
            self.assertEqual(target_exit_errors(dict(case_id='A01-OP-press'),root/'report.json'),[])
            self.assertTrue(target_exit_errors(dict(case_id='A01-OP-standard_drag'),root/'report.json'))
            case=dict(case_id='A01-OP-standard_drag',artifacts=[dict(path='../drag-trace.json')])
            self.assertTrue(target_exit_errors(case,root/'report.json'))

if __name__ == '__main__': unittest.main()
