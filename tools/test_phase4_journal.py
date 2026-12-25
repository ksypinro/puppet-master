"""Journal placement: it must survive temporary-file cleanup and never be silently lost."""
import json
import os
import shutil
import sqlite3
import tempfile
import unittest
from contextlib import closing
from pathlib import Path
from unittest import mock

import macos_phase4_live as live
import macos_phase4_session as lab
from macos_phase4_finder import journal_clear


class JournalPlacementTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.default_root = live.JOURNAL_ROOT
        self.use_root(self.root / 'j')

    def use_root(self, path):
        patcher = mock.patch.object(live, 'JOURNAL_ROOT', path)
        patcher.start()
        self.addCleanup(patcher.stop)

    def session(self, name='case'):
        case = self.root / name
        case.mkdir()
        session = live.FixtureSession(Path('/driver'), Path('/fixture'), case, name)
        self.addCleanup(shutil.rmtree, session.scratch, ignore_errors=True)
        return session

    def record(self, session, stage, cleanup):
        with closing(sqlite3.connect(session.journal / 'journal.sqlite')) as db:
            db.execute('CREATE TABLE native_action_runs(stage TEXT, report_json TEXT)')
            db.execute('INSERT INTO native_action_runs VALUES (?,?)', (stage, json.dumps({'cleanup': cleanup})))
            db.commit()

    def test_default_root_is_durable_and_leaves_room_for_driver_sockets(self):
        self.assertTrue(self.default_root.is_relative_to(Path.home() / 'Library/Application Support/PuppetMaster'))
        for temporary in {Path(tempfile.gettempdir()), Path(tempfile.gettempdir()).resolve(), Path('/tmp'), Path('/var/folders')}:
            self.assertFalse(self.default_root.is_relative_to(temporary))
        source = (Path(live.__file__).parents[1] / 'runtime/macos-driver/Sources/MacOSDriver/NativeServiceLifecycle.swift').read_text()
        self.assertIn('controlName = "native-control.sock"', source)

    def test_driver_uses_the_durable_journal_and_the_manifest_names_it(self):
        first, second = self.session('one'), self.session('two')
        self.assertNotEqual(first.journal, second.journal)
        self.assertEqual(first.environment['MACOS_DRIVER_STATE_DIR'], str(first.journal))
        self.assertEqual(first.journal.parent, live.JOURNAL_ROOT)
        self.assertFalse(first.journal.is_relative_to(first.scratch))
        self.assertEqual(first.journal.stat().st_mode & 0o777, 0o700)
        self.assertEqual(json.loads((first.case_dir / 'owned-resources.json').read_text())['journal'], str(first.journal))

    def test_unresolved_journal_survives_loss_of_the_scratch_directory(self):
        session = self.session()
        self.record(session, 'uncertain', 'complete')
        shutil.rmtree(session.scratch)
        result = session.cleanup()
        self.assertFalse(result['complete'])
        self.assertFalse(journal_clear(session.journal))
        self.assertTrue((session.journal / 'journal.sqlite').exists())
        self.assertIn({'path': str(session.journal), 'retained': True}, result['owned_resources'])

    def test_resolved_cleanup_removes_only_this_sessions_journal(self):
        session, other = self.session('one'), self.session('two')
        self.record(session, 'terminal', 'complete')
        result = session.cleanup()
        self.assertTrue(result['complete'], result['errors'])
        self.assertFalse(session.journal.exists())
        self.assertFalse(session.scratch.exists())
        self.assertTrue(other.journal.exists())

    def test_missing_journal_is_unknown_not_clear(self):
        session = self.session()
        session.process = mock.Mock()
        session.journal.rmdir()
        self.assertFalse(journal_clear(session.journal))
        result = session.cleanup()
        self.assertFalse(result['complete'])
        self.assertIn('missing', result['errors'][0])
        session.process.terminate.assert_not_called()
        self.assertTrue(session.scratch.exists())

    def test_unusable_root_blocks_the_case_before_launch(self):
        shared = self.root / 'shared'
        shared.mkdir()
        shared.chmod(0o755)
        link = self.root / 'link'
        link.symlink_to(self.root)
        occupied = self.root / 'file'
        occupied.write_text('')
        row = dict(case_id='A01-OP-press', status='not_run', required=True, owner_module='E02')
        for index, path in enumerate([shared, link, occupied, self.root / ('x' * 90)]):
            with self.subTest(path=path.name):
                self.use_root(path)
                with self.assertRaises(live.CaseBlocked):
                    live.new_journal()
                output = self.root / f'out{index}'
                output.mkdir()
                with mock.patch.object(live, 'execute_case') as execute:
                    records, cleanup = live.run_cases(Path('/driver'), Path('/fixture'), [dict(row)], output, set())
                self.assertEqual(records[0]['status'], 'blocked')
                self.assertIn('journal', records[0]['reason'])
                execute.assert_not_called()
        self.assertFalse((self.root / ('x' * 90)).exists())

    def test_lab_checkpoint_restores_only_the_original_journal(self):
        session = self.session()
        state = dict(run_id=session.run_id, bundle=session.bundle, scratch=str(session.scratch), journal=str(session.journal),
                     calls=3, service_started=False, process=None)
        restored = lab.reconstruct(Path('/driver'), Path('/fixture'), session.case_dir, state)
        self.assertEqual(restored.journal, session.journal)
        self.assertEqual(restored.environment['MACOS_DRIVER_STATE_DIR'], str(session.journal))
        with self.assertRaises(ValueError):
            lab.reconstruct(Path('/driver'), Path('/fixture'), session.case_dir, dict(state, journal=str(live.new_journal())))
        session.journal.rmdir()
        with self.assertRaises(ValueError):
            lab.reconstruct(Path('/driver'), Path('/fixture'), session.case_dir, state)


if __name__ == '__main__':
    unittest.main()
