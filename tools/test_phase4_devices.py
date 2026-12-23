"""Synthetic offline aggregation checks; no live compatibility claims."""
import copy
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
import macos_phase4_devices as d
from macos_phase4_session import save, digest
from macos_phase4_unknowns import REQUIRED_TESTS

HOST = dict(platform='macOS-test', machine='arm64', os_build='TEST', model='Mac-test')


def plan():
    return dict(schema='macos.driver.device_plan', release_id='test-release', configurations=[dict(id='test', host=HOST)])


class DeviceTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(); self.root = Path(self.tmp.name)
        self.addCleanup(self.tmp.cleanup)
        self.sources = {'synthetic': 'a'*64}
        self.addCleanup(patch.stopall)
        patch('check_macos_phase4_gate.current_source_inventory', return_value=self.sources).start()
        # Underlying adapter validators have their own tests; isolate aggregation here.
        self.artifacts = patch('check_macos_phase4_gate.artifact_errors', return_value=[]).start()
        save(self.root/'device-plan.json', plan())
        self.bind = dict(plan_sha256=digest(self.root/'device-plan.json'), configuration_id='test', host=HOST)
        self.reports = []
        for suite in ('offline', 'regression'):
            folder = self.root/suite; folder.mkdir(mode=0o700)
            report = dict(schema='macos.driver.phase4_qualification', schema_version=1, run_id=suite, suite=suite,
                source_hashes_before=self.sources, source_hashes_after=self.sources, sources_unchanged=True,
                cleanup=dict(complete=True), host=HOST, verdict='pass', device_binding_before=self.bind,
                device_binding_after=self.bind, cases=[], execution={}, preflight=dict(scope_valid=True), scope_authorization_id='test')
            if suite == 'offline':
                commands=[]
                for name in ('swiftpm','phase4-python'):
                    stdout=folder/(name+'.out'); stderr=folder/(name+'.err')
                    stdout.write_text('\n'.join("Test Case '-[MacOSDriverTests.%s %s]' passed (0.1 seconds)." % test for test in REQUIRED_TESTS)); stderr.write_text('')
                    stdout.chmod(0o600); stderr.chmod(0o600)
                    commands.append(dict(case_id='offline-'+name+'-suite', exit_code=0, test_count=10, stdout_artifact=stdout.name, stdout_sha256=digest(stdout), stderr_artifact=stderr.name, stderr_sha256=digest(stderr)))
                report['execution']['commands']=commands
            else:
                inputs={}; binaries={}
                for name in ('macos-driver','macos-driver-fixture'):
                    binary=folder/name; binary.write_bytes(b'synthetic binary'); binary.chmod(0o600)
                    inputs['/foreign/build/'+name]=digest(binary); binaries[name]=dict(path=name, sha256=digest(binary))
                report.update(preflight_input_hashes=inputs, postflight_input_hashes=inputs, device_binaries=binaries)
                report['execution']['build_exit_code']=0
                report['cases']=[dict(case_id=c, status='pass') for c in sorted(d.required_cases())]
            path=folder/'phase4-qualification.json'; save(path, report); self.reports.append(path)
        self.manifest=dict(schema='macos.driver.device_campaign', plan_sha256=self.bind['plan_sha256'], scope_sha256='scope', reports=[])
        self.refresh()

    def refresh(self):
        self.manifest['reports']=[dict(path=str(p.relative_to(self.root)), sha256=digest(p)) for p in self.reports]
        p=self.root/'device-manifest.json'
        if p.exists(): p.unlink()
        save(p,self.manifest)

    def alter(self, change, index=1):
        p=self.reports[index]; r=d.load(p); change(r); p.unlink(); save(p,r); self.refresh()

    def test_complete_aggregate_calls_each_oracle(self):
        result=d.validate_campaign(self.root,'scope')
        self.assertEqual(len(result['configurations'][0]['cases']),35)
        self.assertEqual(self.artifacts.call_count,35)

    def test_portable_package_and_import(self):
        with tempfile.TemporaryDirectory() as target:
            target=Path(target); campaign=target/'campaign'; output=target/'imported'; output.mkdir(mode=0o700)
            summary=d.package(self.root/'device-plan.json',self.reports,campaign,'scope')
            record=d.import_case(campaign,output,'scope',Path('/unused'),Path('/unused'))
            self.assertEqual(record['status'],'pass')
            self.assertEqual(d.load(output/d.CASE/'device-summary.json'),summary)
            record['case_id']=d.CASE
            self.assertEqual(d.evidence_errors(record,output/'report.json'),[])

    def test_missing_case(self):
        self.alter(lambda r:r['cases'].pop())
        with self.assertRaises(ValueError):d.validate_campaign(self.root)

    def test_duplicate_and_recursive_cases(self):
        self.alter(lambda r:r['cases'].append(dict(case_id=d.CASE,status='pass')))
        with self.assertRaises(ValueError):d.validate_campaign(self.root)

    def test_failed_underlying_oracle(self):
        self.artifacts.return_value=['independent oracle failed']
        with self.assertRaises(ValueError):d.validate_campaign(self.root)

    def test_stale_sources(self):
        self.alter(lambda r:r.update(source_hashes_after={'old':'x'}))
        with self.assertRaises(ValueError):d.validate_campaign(self.root)

    def test_changed_environment(self):
        self.alter(lambda r:r.update(device_binding_after=dict(self.bind,configuration_id='other')))
        with self.assertRaises(ValueError):d.validate_campaign(self.root)

    def test_missing_offline_proof(self):
        self.reports.pop(0);self.refresh()
        with self.assertRaises(ValueError):d.validate_campaign(self.root)

    def test_tampered_binary(self):
        (self.root/'regression/macos-driver').write_bytes(b'changed')
        with self.assertRaises(ValueError):d.validate_campaign(self.root)

    def test_scope_and_report_hash(self):
        with self.assertRaises(ValueError):d.validate_campaign(self.root,'wrong')
        self.reports[1].write_text('{}')
        with self.assertRaises(ValueError):d.validate_campaign(self.root)

    def test_plan_rejects_empty_duplicate_and_unknown_fields(self):
        for p in (dict(plan(),configurations=[]),dict(plan(),configurations=plan()['configurations']*2),dict(plan(),exclusions=['all'])):
            with self.assertRaises(ValueError):d.validate_plan(p)

    def test_path_containment(self):
        for name in ('../outside','/tmp/outside'):
            with self.assertRaises(ValueError):d.contained(self.root,name)
        (self.root/'link').symlink_to(self.reports[0])
        with self.assertRaises(ValueError):d.contained(self.root,'link')

    def test_binding_checks_actual_host(self):
        with patch.object(d,'host_identity',return_value=HOST):
            self.assertEqual(d.binding(self.root/'device-plan.json','test'),self.bind)
        with patch.object(d,'host_identity',return_value=dict(HOST,os_build='other')):
            with self.assertRaises(ValueError):d.binding(self.root/'device-plan.json','test')

    def test_missing_campaign_never_launches_fixture(self):
        from macos_phase4_live import run_cases
        row=dict(case_id=d.CASE, owner_module='K08',required=True,status='deferred')
        with patch('macos_phase4_live.FixtureSession.launch',side_effect=AssertionError('must not launch')):
            records,_=run_cases(Path('/no-driver'),Path('/no-fixture'),[row],self.root,{d.CASE})
        self.assertEqual(records[0]['status'],'blocked')


if __name__=='__main__':unittest.main()
