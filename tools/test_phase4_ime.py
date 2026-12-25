import copy
import json
import tempfile
from pathlib import Path
import unittest
from unittest import mock
from macos_phase4_ime import CASE, VARIANTS, MARKED, utf16_range, state, validate_variant, evidence_errors
from macos_phase4_live import run_cases, SUPPORTED_CASES
from macos_phase4_variants import REQUIRED_VARIANTS


def put(path,data):
    path.write_text(json.dumps(data));path.chmod(0o600)


def fixture(root,variant):
    root.mkdir(mode=0o700);events=[]
    def event(kind,text='Draft',marked=False,source='ime',selection=None):
        value=dict(event=kind,command_id=str(len(events)),text=text,input_source=source,has_marked=marked,
            marked=dict(location=0,length=len(text.encode('utf-16-le'))//2) if marked else None,
            selection=selection or dict(location=0,length=0),focused=True)
        e=dict(schema='macos.driver.fixture_oracle',schema_version=1,run_id='run',case_id=CASE,
            instance_id='editor',control_instance_id='control',control_id='fixture.text-view',sequence=len(events)+1,
            operation='composition',value=json.dumps(value))
        events.append(e);return e
    before=event('snapshot',source='US');before['value']=json.dumps(dict(json.loads(before['value']),focused=False))
    if variant in MARKED:
        event('marked','候',True)
        if variant=='candidate_commit':event('marked','候補',True)
    text='A😀Z' if variant=='unicode_selection' else '候補'
    selection=dict(location=1,length=2) if variant=='unicode_selection' else dict(location=0,length=0)
    active=event('snapshot',text,variant in MARKED,selection=selection)
    after=event('snapshot',text,variant in MARKED,selection=selection)
    finaltext='Draft' if variant=='ime_cancel' else text
    event('cancelOperation:' if variant=='ime_cancel' else 'insert',finaltext)
    finished=event('snapshot',finaltext,selection=selection)
    recipe=dict(source='ime',final_source='ime',expected_text=finaltext,expected_selection=selection)
    node=dict(ref=dict(element_token='editor'),attributes=[dict(name='AXIdentifier',availability='available',value=dict(type='string',value='fixture.text-view'))])
    observation=dict(coverage=dict(verdict='unique'),nodes=[node])
    receipt=dict(dispatch='not_dispatched',emitted_units=0,outcome='refused',error_code='INVALID_REQUEST')
    entries={}
    for n,(phase,snap) in enumerate([('before',before),('active',active),('finished',finished)],1):
        e=dict(phase=phase,snapshot=snap,observation=observation,observation_request=n)
        put(root/f'driver-{n:03d}.request.json',dict(operation='native.observe',payload={}))
        put(root/f'driver-{n:03d}.stdout.json',dict(result=observation))
        if phase=='active':e.update(after=after,receipt=receipt,action_request=4)
        if phase=='finished':e.update(run_id='run',cleanup=dict(complete=True))
        entries[phase]=e;put(root/(phase+'.json'),e)
    payload=dict(kind='insert',ref=node['ref'],range_start=selection['location'],range_length=selection['length'],
        delivery=dict(delivery='semantic_ax',allow_foreground=True),text=dict(mode='insert',mechanism='unicode_text',text='IME-QUALIFICATION-MUST-NOT-INSERT',expected_current=text))
    put(root/'driver-004.request.json',dict(operation='native.action',payload=payload));put(root/'driver-004.stdout.json',dict(result=receipt))
    oracle=root/'ime-oracle.jsonl';oracle.write_text(''.join(json.dumps(e)+'\n' for e in events));oracle.chmod(0o600)
    return entries,recipe


class IMETests(unittest.TestCase):
    def test_all_six_variants(self):
        self.assertIn(CASE,SUPPORTED_CASES);self.assertEqual(VARIANTS,REQUIRED_VARIANTS[CASE])
        with tempfile.TemporaryDirectory() as d:
            for v in VARIANTS:
                root=Path(d)/v;_,recipe=fixture(root,v);validate_variant(root,v,recipe)

    def test_utf16_boundaries_and_negative_ranges(self):
        utf16_range('A😀e\u0301שלום',dict(location=1,length=2))
        for selection in [dict(location=2,length=0),dict(location=-1,length=0),dict(location=True,length=0),dict(location=1,length=1),dict(location=0,length=99)]:
            with self.assertRaises((ValueError,UnicodeError)):utf16_range('A😀Z',selection)

    def test_missing_identity_focus_and_marked_state_fail(self):
        with tempfile.TemporaryDirectory() as d:
            e,_=fixture(Path(d)/'v','ime_commit');base=json.loads(e['active']['snapshot']['value'])
            for key,value in [('input_source',None),('focused',False),('has_marked',None),('marked',None)]:
                bad=copy.deepcopy(e['active']['snapshot']);bad['value']=json.dumps(dict(base,**{key:value}))
                with self.assertRaises((ValueError,TypeError)):state(bad)

    def test_missing_callbacks_candidates_and_source_change_fail(self):
        with tempfile.TemporaryDirectory() as d:
            for v in ('ime_commit','ime_cancel','candidate_commit','input_source_changed'):
                root=Path(d)/v;e,r=fixture(root,v)
                # Keep snapshots raw-bound, but remove semantic callback evidence.
                p=root/'ime-oracle.jsonl';events=[json.loads(x) for x in p.read_text().splitlines()]
                if v=='input_source_changed':r['source']='US'
                else:
                    for row in events:
                        val=json.loads(row['value'])
                        if val['event']!='snapshot':val['event']='sample';row['value']=json.dumps(val)
                    p.write_text(''.join(json.dumps(x)+'\n' for x in events))
                with self.assertRaises(ValueError):validate_variant(root,v,r)

    def test_false_success_dispatch_mutation_and_changed_cleanup_fail(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d)/'v';entries,r=fixture(root,'ime_commit')
            for field,value in [('dispatch','dispatched'),('emitted_units',1),('outcome','completed'),('error_code','POLICY_DENIED')]:
                a=copy.deepcopy(entries['active']);a['receipt'][field]=value;put(root/'active.json',a)
                with self.assertRaises((ValueError,AssertionError)):validate_variant(root,'ime_commit',r)
            put(root/'active.json',entries['active'])
            f=copy.deepcopy(entries['finished']);f['cleanup']['complete']=False;put(root/'finished.json',f)
            with self.assertRaises(ValueError):validate_variant(root,'ime_commit',r)

    def test_exact_request_receiver_and_oracle_binding(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d)/'v';entries,r=fixture(root,'unicode_selection');p=root/'driver-004.request.json';original=json.loads(p.read_text())
            for field,value in [('kind','replace'),('range_start',2),('ref',dict(element_token='wrong')),('text',dict(mechanism='selected_text'))]:
                bad=copy.deepcopy(original);bad['payload'][field]=value;put(p,bad)
                with self.assertRaises(ValueError):validate_variant(root,'unicode_selection',r)
            put(p,original);bad=copy.deepcopy(entries['active']);bad['snapshot']['sequence']=999;put(root/'active.json',bad)
            with self.assertRaises(ValueError):validate_variant(root,'unicode_selection',r)

    def test_final_text_and_selection_are_declared_not_inferred(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d)/'v';_,r=fixture(root,'ime_commit')
            for key,value in [('expected_text','wrong'),('expected_selection',dict(location=1,length=0)),('final_source','wrong')]:
                with self.assertRaises(ValueError):validate_variant(root,'ime_commit',dict(r,**{key:value}))

    def test_no_campaign_never_launches_fixture(self):
        with tempfile.TemporaryDirectory() as d,mock.patch('macos_phase4_live.FixtureSession') as launch:
            result,_=run_cases(Path('/driver'),Path('/fixture'),[dict(case_id=CASE,owner_module='K08',required=True,status='deferred')],Path(d),{CASE})
            self.assertEqual(result[0]['status'],'blocked');launch.assert_not_called()
        self.assertTrue(evidence_errors(dict(case_id=CASE,artifacts=[]),Path('/tmp/report.json')))
        self.assertEqual(evidence_errors(dict(case_id='other'),Path('/tmp/report.json')),[])

if __name__=='__main__':unittest.main()
