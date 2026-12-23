import json
import sqlite3
from contextlib import closing
import tempfile
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path
from unittest import mock

import check_macos_phase4_gate as gate
import macos_phase4_live as live
import qualify_macos_phase4 as runner
import run_macos_phase4_python_tests as python_suite


def setUpModule():
    """Keep session journals out of the real Application Support directory."""
    root = tempfile.TemporaryDirectory()
    unittest.addModuleCleanup(root.cleanup)
    patcher = mock.patch.object(live, 'JOURNAL_ROOT', Path(root.name) / 'j')
    patcher.start()
    unittest.addModuleCleanup(patcher.stop)


class Phase4RunnerTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)

    def test_readiness_preflight_keeps_unknown_lock_and_fence_distinct(self):
        row = {'case_id':'A01-OP-press'}
        doctor = {'result': {'native_session': {'ready':False,'blockers':['lock_state_unavailable']}, 'mutation_admission':'clear'}}
        self.assertIn('lock_state_unavailable', runner.readiness_error(doctor,[row]))
        doctor['result']['native_session'] = {'ready':True,'blockers':[]}
        doctor['result']['mutation_admission'] = 'JOURNAL_RECOVERY_REQUIRED'
        self.assertIn('JOURNAL_RECOVERY_REQUIRED', runner.readiness_error(doctor,[row]))
        self.assertIsNone(runner.readiness_error(doctor,[{'case_id':'A01-OP-observe_resolve'}]))
        self.assertIsNotNone(runner.readiness_error({},[row]))

    def test_malformed_readiness_report_stays_a_diagnostic(self):
        for value in (None, [], {'result':None}, {'result':{'native_session':None}},
                      {'result':{'native_session':{'ready':False,'blockers':None}}},
                      {'result':{'native_session':{'ready':1,'blockers':[]}}}):
            self.assertIsInstance(runner.readiness_error(value,[{'case_id':'A01-OP-press'}]),str)

    def test_observe_preserves_session_error_without_retry_or_input(self):
        session = live.FixtureSession.__new__(live.FixtureSession)
        session.process = mock.Mock(pid=123); session.bundle='owned-fixture'
        session.request = mock.Mock(return_value={'result':{'code':'SESSION_NOT_READY','message':'lock_state_unavailable'}})
        with self.assertRaisesRegex(live.CaseBlocked,'SESSION_NOT_READY.*lock_state_unavailable'):
            session.observe()
        session.request.assert_called_once()

    def event(self, sequence=1, **values):
        return {"schema": "macos.driver.fixture_oracle", "schema_version": 1,
                "run_id": "run", "case_id": "case", "instance_id": "instance",
                "sequence": sequence, "operation": "apply", "value": "1", **values}

    def test_oracle_rejects_truncation_wrong_run_and_duplicate_sequence(self):
        path = self.root / "oracle.jsonl"
        for data in (b"", b'{"partial":', (json.dumps(self.event(run_id="other")) + "\n").encode(),
                     ((json.dumps(self.event()) + "\n") * 2).encode()):
            path.write_bytes(data)
            with self.assertRaises(live.OracleIncomplete):
                live.read_oracle(path, "run", "case")
        path.write_text(json.dumps(self.event()) + "\n")
        self.assertEqual(len(live.read_oracle(path, "run", "case")), 1)

    def test_oracle_detects_duplicate_and_wrong_target_effect(self):
        for events in ([self.event(operation="other")], [self.event(), self.event(2)], []):
            with self.assertRaises(AssertionError):
                live.assert_effect(events, 0, "apply", "1")
        live.assert_effect([self.event()], 0, "apply", "1")

    def test_driver_environment_never_inherits_fixture_oracle_or_barriers(self):
        with mock.patch.dict("os.environ", {"MACOS_DRIVER_FIXTURE_ORACLE_PATH": "private",
                                           "MACOS_DRIVER_FIXTURE_BARRIER_DIR": "private"}):
            environment = live.driver_environment(self.root / "journal")
        self.assertFalse(any(key.startswith("MACOS_DRIVER_FIXTURE_") for key in environment))

    def test_owned_fixture_launch_is_independent_of_invoking_shell_session(self):
        fixture = self.root / "fixture"
        fixture.write_bytes(b"synthetic binary; never executed")
        scratch = self.root / "scratch"
        scratch.mkdir()
        with mock.patch.object(live.tempfile, "mkdtemp", return_value=str(scratch)):
            session = live.FixtureSession(Path("driver"), fixture, self.root, "case")
        process = mock.Mock()
        process.poll.return_value = 0
        try:
            with mock.patch.object(live.subprocess, "Popen", return_value=process) as spawn:
                with self.assertRaises(live.CaseBlocked):
                    session.launch()
            self.assertTrue(spawn.call_args.kwargs["start_new_session"])
            self.assertIs(session.process, process)
        finally:
            for stream in session.owned_files:
                stream.close()

    def test_scope_rejects_bad_expiry_and_reopened_identifiers(self):
        path = self.root / "scope.json"
        scope = {"schema": "macos.driver.phase4_scope", "authorization_id": "human-scope",
                 "allowed_suites": ["semantic"],
                 "expires_at": (datetime.now(timezone.utc) + timedelta(days=1)).isoformat()}
        path.write_text(json.dumps(scope)); path.chmod(0o600)
        self.assertTrue(runner.validate_scope(path, "semantic")[0])
        for change in ({"expires_at": 123}, {"reopened_deferred_case_ids": "all"},
                       {"allowed_suites": ["semantic", "semantic"]}, {"input_source_ids": "US"}):
            path.write_text(json.dumps({**scope, **change}))
            self.assertFalse(runner.validate_scope(path, "semantic")[0])

    def test_empty_python_discovery_is_an_error(self):
        with mock.patch.object(unittest.defaultTestLoader, "discover", return_value=unittest.TestSuite()), \
                mock.patch("sys.stderr"):
            self.assertEqual(python_suite.main(), 2)

    def test_deferred_and_unimplemented_cases_launch_no_fixture(self):
        rows = [{"case_id": "deferred", "status": "deferred", "required": True, "owner_module": "K08"},
                {"case_id": "missing", "status": "not_run", "required": True, "owner_module": "K03"}]
        with mock.patch.object(live.FixtureSession, "launch", side_effect=AssertionError("unexpected launch")):
            records, cleanup = live.run_cases(Path("driver"), Path("fixture"), rows, self.root, set())
        self.assertEqual([row["status"] for row in records], ["deferred", "blocked"])
        self.assertTrue(cleanup["complete"])

    def test_fault_cases_require_explicit_instrumented_build(self):
        row={'case_id':'A01-OP-reconcile','status':'not_run','required':True,'owner_module':'D05','operation':'reconcile'}
        with mock.patch.object(live.FixtureSession,'launch',side_effect=AssertionError('unexpected launch')):
            records,cleanup=live.run_cases(Path('driver'),Path('fixture'),[row],self.root,set())
        self.assertEqual(records[0]['status'],'blocked')
        self.assertIn('fault-injection',records[0]['reason'])
        self.assertTrue(cleanup['complete'])

    def test_case_selector_cannot_escape_suite_authorization(self):
        rows = [{"case_id": "A01-OP-press", "operation": "press"},
                {"case_id": "A01-OP-foreground_move_click", "operation": "foreground_move_click"}]
        with self.assertRaises(ValueError):
            runner.selected_cases(rows, "semantic", ["A01-OP-foreground_move_click"])
        self.assertEqual(len(runner.selected_cases(rows, "regression", None)), 2)
        self.assertEqual(runner.selected_cases(rows, "semantic", None), rows[:1])

    def test_gate_rejects_a_report_hashing_only_a_source_subset(self):
        report_path = self.root / "report.json"
        report_path.write_text(json.dumps({"schema": "macos.driver.phase4_qualification", "schema_version": 1,
            "suite": "offline", "verdict": "pass", "cases": [], "source_hashes_before": {"subset": "hash"},
            "source_hashes_after": {"subset": "hash"}, "sources_unchanged": True,
            "cleanup": {"complete": True}, "host": {"platform": "test", "machine": "test"}}))
        report_path.chmod(0o600)
        output = self.root / "ledger.json"
        with mock.patch.object(gate, "current_source_inventory", return_value={"required-runtime-file": "hash"}), mock.patch("sys.stdout"):
            gate.main(["--report", str(report_path), "--output", str(output)])
        ledger = json.loads(output.read_text())
        self.assertFalse(ledger["phase4_complete"])
        self.assertTrue(any("current source inventory" in error for error in ledger["errors"]))

    def test_cleanup_failure_overrides_an_otherwise_passing_case(self):
        row = {"case_id": "A01-OP-press", "status": "not_run", "required": True, "owner_module": "E02"}
        owned = self.root / "owned-scratch"
        owned.mkdir()
        with mock.patch.object(live, "execute_case"), \
                mock.patch.object(live.tempfile, "mkdtemp", return_value=str(owned)), \
                mock.patch.object(live.FixtureSession, "cleanup", return_value={"complete": False, "owned_resources": []}):
            records, cleanup = live.run_cases(Path("driver"), Path("fixture"), [row], self.root, set())
        self.assertEqual(records[0]["status"], "fail")
        self.assertFalse(cleanup["complete"])


if __name__ == "__main__":
    unittest.main()

class RunnerVerdictTests(unittest.TestCase):
    def test_all_executor_verdicts_and_cleanup_fail_closed(self):
        import subprocess
        outcomes = [(None, 'pass'), (live.CaseBlocked('permission'), 'blocked'),
                    (live.CaseUnsupported('mode'), 'unsupported'), (live.OracleIncomplete('missing'), 'inconclusive'),
                    (ValueError('partial JSON'), 'inconclusive'), (AssertionError('duplicate effect'), 'fail'),
                    (subprocess.TimeoutExpired('driver', 1), 'inconclusive')]
        for error, expected in outcomes:
            with self.subTest(expected=expected), tempfile.TemporaryDirectory() as root:
                root = Path(root)
                row = dict(case_id='A01-OP-press', status='not_run', required=True, owner_module='E02')
                with mock.patch.object(live.tempfile, 'mkdtemp', return_value=str(root/'owned-scratch')), \
                     mock.patch.object(live, 'execute_case', side_effect=error), \
                     mock.patch.object(live.FixtureSession, 'cleanup', return_value=dict(complete=True, owned_resources=[])):
                    records, cleanup = live.run_cases(Path('driver'), Path('fixture'), [row], root, set(), seed=42)
                self.assertEqual(records[0]['status'], expected)
                self.assertTrue(cleanup['complete'])

class CleanupFenceTests(unittest.TestCase):
    def testUnresolvedJournalPreservesServiceAndAppForPublicRecovery(self):
        with tempfile.TemporaryDirectory() as scratch:
            root = Path(scratch); case = root / 'case'; case.mkdir()
            session = live.FixtureSession(Path('driver'), Path('fixture'), case, 'case')
            self.addCleanup(lambda: __import__('shutil').rmtree(session.scratch, ignore_errors=True))
            journal = session.journal
            with closing(sqlite3.connect(journal / 'journal.sqlite')) as db:
                db.execute('CREATE TABLE native_action_runs(stage TEXT, report_json TEXT)')
                db.execute('INSERT INTO native_action_runs VALUES (?,?)', ('uncertain', json.dumps({'cleanup':'not_required'})))
                db.commit()
            session.process = mock.Mock(); session.service_started = True
            with mock.patch.object(session, 'request') as request:
                result = session.cleanup()
            self.assertFalse(result['complete'])
            request.assert_not_called()
            session.process.terminate.assert_not_called()
            self.assertTrue(session.scratch.exists())
            self.assertTrue((journal / 'journal.sqlite').exists())
            self.assertEqual(json.loads((case/'cleanup.json').read_text()), result)

    def testPrimaryFailureSurvivesCleanupFailure(self):
        with tempfile.TemporaryDirectory() as scratch:
            root=Path(scratch); owned=root/'owned'; owned.mkdir()
            rows=[dict(case_id='A01-OP-press',status='not_run',required=True,owner_module='E02')]
            with mock.patch.object(live,'execute_case',side_effect=live.CaseBlocked('DRAFT_UNVERIFIED')), \
                 mock.patch.object(live.tempfile,'mkdtemp',return_value=str(owned)), \
                 mock.patch.object(live.FixtureSession,'cleanup',return_value=dict(complete=False,owned_resources=[],errors=['unresolved receipt'])):
                records, _ = live.run_cases(Path('driver'),Path('fixture'),rows,root,set())
            self.assertEqual(records[0]['execution_result'], dict(status='blocked',reason='DRAFT_UNVERIFIED'))
            self.assertIn('DRAFT_UNVERIFIED',records[0]['reason'])
            self.assertEqual(records[0]['cleanup_errors'],['unresolved receipt'])

    def testUnresolvedCleanupStopsNextCaseInsteadOfChoosingAnotherDirectory(self):
        with tempfile.TemporaryDirectory() as scratch:
            root=Path(scratch);owned=root/'owned';owned.mkdir()
            rows=[{'case_id':case,'status':'not_run','required':True,'owner_module':'E02'}
                  for case in ['A01-OP-press','A01-OP-replace']]
            with mock.patch.object(live,'execute_case') as execute, \
                 mock.patch.object(live.tempfile,'mkdtemp',return_value=str(owned)), \
                 mock.patch.object(live.FixtureSession,'cleanup',return_value={'complete':False,'owned_resources':[]}):
                records,cleanup=live.run_cases(Path('driver'),Path('fixture'),rows,root,set())
            self.assertEqual(execute.call_count,1)
            self.assertEqual([r['status'] for r in records],['fail','blocked'])
            self.assertIn('earlier unresolved',records[1]['reason'])
            self.assertFalse(cleanup['complete'])

class PinnedBinaryTests(unittest.TestCase):
    def testLiveRunsRequireBothExplicitExecutablesAndCanonicalNames(self):
        for driver,fixture in [(None,None),(Path('relative'),Path('/fixture')),(Path('/driver'),None)]:
            with self.assertRaises(ValueError):runner.pinned_binaries(driver,fixture)
        with tempfile.TemporaryDirectory() as scratch:
            root=Path(scratch);driver=root/'macos-driver';fixture=root/'macos-driver-fixture'
            for path in [driver,fixture]:path.write_bytes(b'fake test binary');path.chmod(0o700)
            self.assertEqual(runner.pinned_binaries(driver,fixture),(driver.resolve(),fixture.resolve()))
            fixture.chmod(0o600)
            with self.assertRaises(ValueError):runner.pinned_binaries(driver,fixture)
