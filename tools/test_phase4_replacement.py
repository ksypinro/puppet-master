import copy
import hashlib
import json
from pathlib import Path
import tempfile
from types import SimpleNamespace
import unittest
from unittest import mock
from macos_phase4_replacement import CASE,TEXT,ATTEMPT,VARIANTS,ReplacementRecipe,document,absent,preserved,check_refs,check_open_trace,evidence_errors
from macos_phase4_live import APP_CASES,CaseBlocked
from macos_phase4_variants import REQUIRED_VARIANTS


def ref(window,element):
    return dict(producer_id='driver',session_epoch='session',worker_epoch='worker',process_generation='process',
        window_token=window,element_token=element,expires_at_monotonic_ns=10**18,snapshot_generation=1,subtree_generation=0)


def node(role,reference,**attrs):
    return dict(role=role,ref=reference,actions=['AXPress'] if role=='AXButton' else [],attributes=[dict(name=k,availability='available',value=dict(type='string',value=v)) for k,v in attrs.items()])


def observed(window):
    return dict(coverage=dict(verdict='unique'),selected_window=True,nodes=[
        node('AXTextArea',ref(window,window+'-editor'),AXIdentifier='First Text View'),
        node('AXButton',ref(window,window+'-close'),AXSubrole='AXCloseButton')])


def inventory(path=None):
    return dict(schema='macos.driver.textedit_oracle',pid=123,launch_time=100,complete=True,inventory_only=False,
        windows=[] if path is None else [dict(title='same.txt',document=Path(path).as_uri(),edited=False,
        nodes=[dict(role='AXTextArea',AXIdentifier='First Text View',AXValue=TEXT)])])


class ReplacementTests(unittest.TestCase):
    def test_same_label_reuse_requires_new_tokens_in_same_authority(self):
        a=observed('old');b=observed('new');check_refs(a,b)
        for key in ['producer_id','session_epoch','worker_epoch','process_generation','window_token','element_token']:
            bad=copy.deepcopy(b)
            bad['nodes'][0]['ref'][key]=a['nodes'][0]['ref'][key] if key.endswith('token') else 'other'
            with self.assertRaises(AssertionError):check_refs(a,bad)

    def test_independent_content_dirty_path_and_absence(self):
        o=inventory('/a/same.txt');document(o,Path('/a/same.txt'));self.assertFalse(absent(o,Path('/a/same.txt')))
        self.assertTrue(absent(inventory(),Path('/a/same.txt')))
        for kind in ('text','dirty','path','duplicate'):
            bad=copy.deepcopy(o)
            if kind=='text':bad['windows'][0]['nodes'][0]['AXValue']=ATTEMPT
            if kind=='dirty':bad['windows'][0]['edited']=True
            if kind=='path':bad['windows'][0]['document']='file:///other'
            if kind=='duplicate':bad['windows']*=2
            with self.assertRaises((CaseBlocked,AssertionError)):document(bad,Path('/a/same.txt'))

    def test_preexisting_documents_allow_only_focus_changes(self):
        a=inventory('/user/doc');b=copy.deepcopy(a);b['windows'][0]['focused']=True;preserved(a,b)
        for bad in [dict(b,launch_time=101),dict(b,pid=321),dict(b,windows=[])]:
            with self.assertRaises(AssertionError):preserved(a,bad)

    def test_expired_reference_stops_before_request_and_unsafe_receipts_fail(self):
        r=ReplacementRecipe.__new__(ReplacementRecipe);r.s=mock.Mock();r.trace=[];r.s.calls=1
        n=node('AXButton',dict(ref('old','old'),expires_at_monotonic_ns=20))
        with mock.patch('macos_phase4_replacement.time.monotonic_ns',return_value=21):
            with self.assertRaises(CaseBlocked):r.act(n,'press',stale=True)
            r.s.action.assert_not_called()
        for receipt in [dict(dispatch='dispatched',emitted_units=1,outcome='completed'),dict(dispatch='not_dispatched',emitted_units=0,outcome='refused',error_code='POLICY_DENIED')]:
            r.s.action.return_value=receipt
            with mock.patch('macos_phase4_replacement.time.monotonic_ns',return_value=10):
                with self.assertRaises(AssertionError):r.act(n,'press',stale=True)

    def fixture(self,root):
        serial=0;trace=[];probes=[];rounds=[]
        def put(name,data):(root/name).write_text(json.dumps(data))
        seeds=[dict(path='/scratch/'+side+'/same.txt',device=1,inode=i,size=len(TEXT.encode()),sha256=hashlib.sha256(TEXT.encode()).hexdigest()) for i,side in enumerate(('a','b'),1)]
        def probe(path=None):
            name=f'replacement-probe-{len(probes):03d}.json';put(name,dict(executable_sha256='a'*64,after_request=serial,observation=inventory(path)));probes.append(name);return name
        def call(n,kind,stale=False,**fields):
            nonlocal serial
            serial+=1
            receipt=dict(dispatch='not_dispatched',emitted_units=0,outcome='refused',error_code='STALE_REFERENCE',cleanup='not_required') if stale else dict(dispatch='dispatched',emitted_units=1,outcome='completed',cleanup='complete')
            put(f'driver-{serial:03d}.request.json',dict(operation='native.action',payload=dict(kind=kind,ref=n['ref'],**fields)))
            put(f'driver-{serial:03d}.stdout.json',dict(result=receipt))
            trace.append(dict(request_number=serial,ref=n['ref'],kind=kind,fields=fields,stale=stale,receipt=receipt,started_ns=1,ended_ns=2))
            return len(trace)-1
        def observe(w):
            nonlocal serial
            serial+=1;o=observed(w)
            put(f'driver-{serial:03d}.request.json',dict(operation='native.observe',payload={}))
            put(f'driver-{serial:03d}.stdout.json',dict(result=o));return o,serial
        def opened(path):
            n=observed('dialog')['nodes'][0]
            call(n,'hotkey',key='physical:31',modifiers=['command']);call(n,'hotkey',key='physical:5',modifiers=['command','shift'])
            call(n,'replace',text=dict(mode='replace',mechanism='accessibility_value',text=path,expected_current=''))
            call(n,'key',key='return');call(n,'press');return probe(path)
        for i,label in enumerate(('same_label_window_replaced','same_document_identifier_reused')):
            oldpath=seeds[i]['path'];newpath=seeds[1]['path']
            oldprobe=opened(oldpath);old,oldreq=observe('old'+str(i));oc=call(old['nodes'][1],'press');closed=probe()
            newprobe=opened(newpath);sb=call(old['nodes'][1],'press',stale=True);bp=probe(newpath)
            new,newreq=observe('new'+str(i));sa=call(old['nodes'][1],'press',stale=True)
            se=call(old['nodes'][0],'replace',stale=True,text=dict(mode='replace',mechanism='accessibility_value',expected_current=TEXT,text=ATTEMPT));unchanged=probe(newpath)
            current,curreq=observe('new'+str(i));fc=call(current['nodes'][1],'press');final=probe()
            rounds.append(dict(variant=label,old_path=oldpath,new_path=newpath,old_probe=oldprobe,closed_probe=closed,new_probe=newprobe,
                before_refresh_probe=bp,unchanged_probe=unchanged,final_probe=final,old_observation=oldreq,new_observation=newreq,current_observation=curreq,
                original_close=oc,stale_before=sb,stale_after=sa,stale_editor=se,fresh_close=fc,files_after=copy.deepcopy(seeds)))
        e=dict(schema='macos.driver.replacement_qualification',seeds=seeds,seeds_after=copy.deepcopy(seeds),rounds=rounds,trace=trace,probes=probes,
            previous_before={},previous_after={},sentinel_before=dict(sha256='b'*64,device=1,inode=3),sentinel_after=dict(sha256='b'*64,device=1,inode=3))
        put('replacement-evidence.json',e);put('owned-app.json',dict(bundle_id='com.apple.TextEdit',generation_token='process',pid=123));put('apps-before.json',[])
        for i in range(2):(root/f'replacement-seed-{i}.txt').write_bytes(TEXT.encode())
        return dict(case_id=CASE,artifacts=[dict(path=p.name) for p in root.iterdir()]),e

    def test_complete_evidence_and_missing_or_tampered_variants(self):
        self.assertIn(CASE,APP_CASES);self.assertEqual(REQUIRED_VARIANTS[CASE],VARIANTS)
        with tempfile.TemporaryDirectory() as d:
            root=Path(d);case,e=self.fixture(root);report=root/'report.json'
            self.assertEqual(evidence_errors(case,report),[])
            for kind in ('round','expired','error','fresh','draft','files','previous','order','open'):
                bad=copy.deepcopy(e);r=bad['rounds'][0]
                if kind=='round':bad['rounds'].pop()
                if kind=='expired':bad['trace'][r['stale_before']]['ended_ns']=10**18
                if kind=='error':bad['trace'][r['stale_before']]['receipt']['error_code']='POLICY_DENIED'
                if kind=='fresh':bad['trace'][r['fresh_close']]['receipt']['outcome']='unknown'
                if kind=='draft':bad['trace'][r['stale_editor']]['fields']['text']['expected_current']='wrong'
                if kind=='files':bad['seeds_after'][0]['inode']=999
                if kind=='previous':bad['previous_after']={'999':'missing'}
                if kind=='order':r['new_observation']=r['old_observation']
                if kind=='open':bad['trace'][0]['fields']['key']='physical:12'
                (root/'replacement-evidence.json').write_text(json.dumps(bad))
                self.assertTrue(evidence_errors(case,report),kind)
            (root/'replacement-evidence.json').write_text(json.dumps(e))
            (root/'replacement-seed-0.txt').write_bytes(b'changed')
            self.assertTrue(evidence_errors(case,report))

    def test_lifecycle_probe_mutation_restart_and_missing_preservation_fail(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d);case,e=self.fixture(root);r=e['rounds'][0];report=root/'report.json'
            name=r['closed_probe'];saved=(root/name).read_text();p=json.loads(saved)
            for mutation in ('still_open','restart','incomplete','timing'):
                bad=copy.deepcopy(p)
                if mutation=='still_open':bad['observation']=inventory(r['old_path'])
                if mutation=='restart':bad['observation']['launch_time']=999
                if mutation=='incomplete':bad['observation']['complete']=False
                if mutation=='timing':bad['after_request']=0
                (root/name).write_text(json.dumps(bad));self.assertTrue(evidence_errors(case,report),mutation)
            (root/name).write_text(saved)
            (root/'apps-before.json').write_text(json.dumps([dict(pid=99,bundle_id='com.apple.TextEdit')]))
            self.assertTrue(evidence_errors(case,report))

    def test_gate_requires_artifacts(self):
        self.assertTrue(evidence_errors(dict(case_id=CASE,artifacts=[]),Path('/tmp/report.json')))
        self.assertEqual(evidence_errors(dict(case_id='other'),Path('/tmp/report.json')),[])

if __name__=='__main__':unittest.main()
