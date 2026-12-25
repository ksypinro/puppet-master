import copy
import json
from pathlib import Path
import tempfile
from types import SimpleNamespace
import unittest
from unittest import mock
from macos_phase4_finder import CASE, VARIANTS, FinderSession, tree, unchanged_windows, check_transition, journal_clear, evidence_errors, require_conflict
import macos_phase4_live as live
from macos_phase4_live import APP_CASES, CaseBlocked, FixtureSession
from macos_phase4_variants import REQUIRED_VARIANTS


def setUpModule():
    """Keep session journals out of the real Application Support directory."""
    root = tempfile.TemporaryDirectory()
    unittest.addModuleCleanup(root.cleanup)
    patcher = mock.patch.object(live, 'JOURNAL_ROOT', Path(root.name) / 'j')
    patcher.start()
    unittest.addModuleCleanup(patcher.stop)


class FinderTests(unittest.TestCase):
    def test_oracle_records_identity_bytes_and_refuses_symlinks(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d);(root/'sentinel').write_bytes(b'original')
            baseline=tree(root);(root/'.DS_Store').write_bytes(b'metadata')
            self.assertEqual(tree(root),baseline)
            (root/'sentinel').write_bytes(b'changed');self.assertNotEqual(tree(root),baseline)
            (root/'link').symlink_to(root/'sentinel')
            with self.assertRaises(AssertionError):tree(root)

    def test_rename_requires_exact_identity_and_unchanged_sentinels(self):
        before={'old':dict(kind='directory',inode=1,device=2),'sentinel':dict(sha256='abc')}
        after={'new':before['old'],'sentinel':before['sentinel']}
        check_transition(before,after,'old','new')
        for bad in [dict(after,new=dict(kind='directory',inode=3,device=2)),{'new':before['old']},dict(after,old=before['old'])]:
            with self.assertRaises(AssertionError):check_transition(before,bad,'old','new')

    def test_existing_window_metadata_is_preserved_except_focus(self):
        w=dict(id=1,title='User',document='file:///user',bounds=[0,0,100,100],focused=True)
        before=dict(windows=[w]);after=dict(windows=[dict(w,focused=False),dict(id=2,title='Owned')])
        unchanged_windows(before,after,{2})
        for change in [dict(w,title='Changed'),dict(w,id=3),dict(w,bounds=[1,0,100,100])]:
            with self.assertRaises(CaseBlocked):unchanged_windows(before,dict(windows=[change]),set())
        with self.assertRaises(CaseBlocked):unchanged_windows(before,dict(windows=[]),set())
        with self.assertRaises(CaseBlocked):unchanged_windows(before,after,set())

    def session(self,root):
        case=root/'case';case.mkdir()
        return FinderSession(root/'driver',root/'fixture',case,CASE)

    def test_cleanup_never_passes_shared_process_to_base(self):
        with tempfile.TemporaryDirectory() as d:
            s=self.session(Path(d));shared=mock.Mock();s.process=shared
            with mock.patch.object(FixtureSession,'cleanup',autospec=True,side_effect=lambda obj:dict(complete=obj.process is None)) as base:
                self.assertTrue(s.cleanup()['complete']);base.assert_called_once_with(s)
            shared.terminate.assert_not_called();shared.wait.assert_not_called()
            import shutil;shutil.rmtree(s.scratch)

    def test_uncertain_journal_preserves_owned_window_and_process(self):
        import sqlite3, shutil
        with tempfile.TemporaryDirectory() as d:
            s=self.session(Path(d));s.process=mock.Mock();s.owned={7}
            db=s.journal/'journal.sqlite'
            with sqlite3.connect(db) as c:
                c.execute('CREATE TABLE native_action_runs(stage,report_json)')
                c.execute('INSERT INTO native_action_runs VALUES (?,?)',('uncertain','{"cleanup":"complete"}'))
            self.assertFalse(journal_clear(s.journal))
            with mock.patch.object(s,'close_owned') as close, mock.patch.object(FixtureSession,'cleanup') as base:
                result=s.cleanup();self.assertFalse(result['complete']);close.assert_not_called();base.assert_not_called()
            s.process.terminate.assert_not_called();self.assertTrue(db.exists());shutil.rmtree(s.scratch)

    def test_failed_owned_close_retains_resources_without_base_cleanup(self):
        import shutil
        with tempfile.TemporaryDirectory() as d:
            s=self.session(Path(d));s.owned={7};s.process=mock.Mock()
            with mock.patch.object(s,'close_owned',side_effect=CaseBlocked('focus changed')),mock.patch.object(FixtureSession,'cleanup') as base:
                self.assertFalse(s.cleanup()['complete']);base.assert_not_called()
            s.process.terminate.assert_not_called();shutil.rmtree(s.scratch)

    def test_variants_registered_and_missing_evidence_refuses(self):
        self.assertIn(CASE,APP_CASES);self.assertEqual(REQUIRED_VARIANTS[CASE],VARIANTS)
        self.assertTrue(evidence_errors(dict(case_id=CASE,artifacts=[]),Path('/tmp/report.json')))
        self.assertEqual(evidence_errors(dict(case_id='other'),Path('/tmp/report.json')),[])

    def test_changed_generation_stops_before_probe(self):
        import shutil
        with tempfile.TemporaryDirectory() as d:
            root=Path(d);s=self.session(root);s.probe=root/'probe';s.probe.write_bytes(b'fake')
            s.identity=dict(pid=5,generation_token='old');s.process=SimpleNamespace(pid=5)
            with mock.patch.object(s,'apps',return_value=[dict(pid=5,generation_token='new')]),mock.patch('macos_phase4_finder.subprocess.run') as run:
                with self.assertRaises(CaseBlocked):s.inventory()
                run.assert_not_called()
            shutil.rmtree(s.scratch)

    def test_conflict_requires_a_real_modal_unique_button_and_expected_text(self):
        nodes=[dict(role='AXSheet'),dict(role='AXStaticText',AXValue='occupied is already taken'),dict(role='AXButton',AXTitle='OK')]
        require_conflict(dict(nodes=nodes))
        for bad in [nodes[1:],nodes[:-1],nodes+[nodes[-1]],nodes[:1]+[dict(role='AXStaticText',AXValue='Other error')]+nodes[2:]]:
            with self.assertRaises(CaseBlocked):require_conflict(dict(nodes=bad))

    def test_owned_path_and_duplicate_window_titles_refuse_before_driver_observation(self):
        import shutil
        with tempfile.TemporaryDirectory() as d:
            s=self.session(Path(d));s.owned={7};s.before=dict(windows=[])
            w=dict(id=7,title='Folder',document=Path('/elsewhere').as_uri(),focused=True)
            with mock.patch.object(s,'inventory',return_value=dict(windows=[w])),mock.patch.object(s,'observe') as observe:
                with self.assertRaises(CaseBlocked):s.current()
                observe.assert_not_called()
            user=dict(id=8,title='Folder',document='file:///user',focused=False)
            s.before=dict(windows=[user]);w['document']=(s.root/'left').as_uri()
            with mock.patch.object(s,'inventory',return_value=dict(windows=[user,w])),mock.patch.object(s,'observe') as observe:
                with self.assertRaises(CaseBlocked):s.current()
                observe.assert_not_called()
            shutil.rmtree(s.scratch)

    def fixture(self,root):
        def put(name,data): (root/name).write_text(json.dumps(data))
        def directory(i):return dict(kind='directory',inode=i,device=1)
        def inv(path=None,dialog=False):
            windows=[]
            if path:
                nodes=[dict(role='AXSheet'),dict(role='AXStaticText',AXValue='The name occupied is already taken'),dict(role='AXButton',AXTitle='OK')] if dialog else []
                windows=[dict(id=7,title=Path(path).name,document=Path(path).as_uri(),bounds=[0,0,100,100],nodes=nodes,focused=True)]
            return dict(schema='macos.driver.finder_oracle',pid=5,launch_time=12,complete=True,windows=windows)
        baseline=inv();current=inv('/scratch/left')
        state={'.':directory(1),'left':directory(2),'right':directory(3)}
        for side,i in [('left',4),('right',5)]:
            state[side+'/occupied']=directory(i);state[side+'/sentinel.bin']=dict(kind='file',inode=i+10,device=1,size=1,sha256='a'*64)
        setup=dict(root='/scratch',owned_window=7,tree=copy.deepcopy(state),before=baseline,after=current)
        snapshots=[];trace=[];probes=[];serial=0
        def snap(label,path,dialog=False):
            observation=inv(path,dialog);snapshots.append(dict(label=label,tree=copy.deepcopy(state),window=observation));probes.append(observation)
        def call(kind,**fields):
            nonlocal serial
            serial+=1;r=dict(outcome='completed',dispatch='dispatched',emitted_units=1,cleanup='complete')
            c=dict(kind=kind,fields=fields,receipt=r,request_number=serial);trace.append(c)
            put(f'driver-{serial:03d}.request.json',dict(operation='native.action',payload=dict(kind=kind,**fields)))
            put(f'driver-{serial:03d}.stdout.json',dict(result=r))
        snap('setup','/scratch/left')
        def key(k,mods=()):call('hotkey' if mods else 'key',key=k,**({'modifiers':list(mods)} if mods else {}))
        def replace(old,new):call('replace',text=dict(mode='replace',mechanism='accessibility_value',expected_current=old,text=new))
        for side,i in [('left',20),('right',21)]:
            if side=='right':key('physical:5',('command','shift'));replace('','/scratch/right');key('return')
            key('physical:45',('command','shift'))
            snap(side+'-before-create','/scratch/'+side)
            state[side+'/untitled folder']=directory(i);snap(side+'-new-folder','/scratch/'+side)
            state[side+'/created']=state.pop(side+'/untitled folder');snap(side+'-created','/scratch/'+side)
            replace('untitled folder','created');key('return');key('return')
            state[side+'/renamed']=state.pop(side+'/created');snap(side+'-renamed','/scratch/'+side)
            replace('created','renamed');key('return');key('return');replace('renamed','occupied');key('return')
            snap(side+'-conflict-dialog','/scratch/'+side,True);call('press');key('escape');key('down',('command',))
            snap(side+'-conflict-cancelled','/scratch/'+side);snap(side+'-opened','/scratch/'+side+'/renamed')
        snap('final','/scratch/right/renamed')
        e=dict(schema='macos.driver.finder_qualification',root='/scratch',snapshots=snapshots,trace=copy.deepcopy(trace))
        call('hotkey',key='physical:13',modifiers=['command'])
        put('shared-app.json',dict(bundle_id='com.apple.finder',pid=5,generation_token='finder-generation'))
        put('finder-setup.json',setup);put('finder-evidence.json',e)
        put('finder-window-cleanup.json',dict(before=baseline,after=baseline,trace=trace))
        for i,observation in enumerate([baseline,current,*probes]):
            put(f'finder-oracle-{i:03d}.json',dict(executable_sha256='a'*64,observation=observation))
        return dict(case_id=CASE,artifacts=[dict(path=p.name) for p in root.iterdir()]),e

    def test_gate_reconstructs_workflow_and_rejects_tampering(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d);case,e=self.fixture(root);report=root/'report.json'
            self.assertEqual(evidence_errors(case,report),[])
            for mutation in ('inode','sentinel','path','dialog','trace','order'):
                bad=copy.deepcopy(e)
                if mutation=='inode':bad['snapshots'][4]['tree']['left/renamed']['inode']=999
                if mutation=='sentinel':bad['snapshots'][-1]['tree']['left/sentinel.bin']['sha256']='b'*64
                if mutation=='path':bad['snapshots'][7]['window']['windows'][0]['document']='file:///wrong'
                if mutation=='dialog':bad['snapshots'][5]['window']['windows'][0]['nodes']=[]
                if mutation=='trace':bad['trace'][0]['receipt']['outcome']='unknown'
                if mutation=='order':bad['snapshots'].reverse()
                (root/'finder-evidence.json').write_text(json.dumps(bad))
                self.assertTrue(evidence_errors(case,report),mutation)
            (root/'finder-evidence.json').write_text(json.dumps(e))
            (root/'driver-001.stdout.json').write_text(json.dumps(dict(result=dict(outcome='unknown'))))
            self.assertTrue(evidence_errors(case,report))

if __name__=='__main__':unittest.main()
