"""Offline synthetic campaigns: never launch a driver, app, or session probe."""
import copy
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest import mock
import macos_phase4_session as session
from macos_phase4_live import SUPPORTED_CASES, run_cases
from macos_phase4_variants import REQUIRED_VARIANTS


def write(path, value):
    path.write_text(json.dumps(value));path.chmod(0o600)


def campaign_variant(root, variant):
    root.mkdir(mode=0o700)
    sample=dict(schema='macos.driver.session_probe',uid=os.getuid(),security_session=1,
                on_console=True,login_done=True,locked=False,uptime=100)
    observation=dict(coverage=dict(verdict='unique'),nodes=[])
    stale=dict(dispatch='not_dispatched',emitted_units=0,outcome='refused',error_code='STALE_REFERENCE',
               message='Permission/session gap invalidated this action',action_id='action')
    before=dict(phase='before',sample=sample,doctor=dict(result=dict(accessibility_trusted=True)),
                started=1,finished=2,observation=observation,old_node=dict(ref=dict(window_token='old')))
    restored=copy.deepcopy(before);restored.update(phase='restored',started=5,finished=6,
        stale=stale,fresh_node=dict(ref=dict(window_token='new')),cleanup=dict(complete=True),oracle_run_id='run')
    restored['sample']['uptime']=110
    entries={'before':before,'restored':restored}
    if variant=='missing_accessibility':
        before['doctor']['result']['accessibility_trusted']=False
        before['observation']=dict(code='SESSION_NOT_READY')
        del restored['stale']
    if variant in ('revoked_accessibility','lock_unlock'):
        blocked=copy.deepcopy(before);blocked.update(phase='blocked',started=3,finished=4,
            observation=dict(code='SESSION_NOT_READY'),stale=stale,
            cancel=dict(code='CANCEL_NOT_APPLICABLE'),cancel_seconds=.01)
        if variant=='revoked_accessibility':blocked['doctor']['result']['accessibility_trusted']=False
        else:blocked['sample']['locked']=True
        entries['blocked']=blocked
    if variant=='logout_login':restored['sample']['security_session']=2
    serial=0
    for entry in entries.values():
        entry['requests']=[]
        for key,operation in [('observation','native.observe'),('stale','native.action'),('cancel','native.action.cancel')]:
            if key not in entry:continue
            serial+=1;entry['requests'].append(serial)
            payload={} if key=='observation' else dict(kind='press',ref=before['old_node']['ref']) if key=='stale' else dict(action_id='action')
            write(root/f'driver-{serial:03d}.request.json',dict(operation=operation,payload=payload))
            write(root/f'driver-{serial:03d}.stdout.json',dict(result=entry[key]))
        write(root/(entry['phase']+'.json'),entry)
    oracle=dict(schema='macos.driver.fixture_oracle',schema_version=1,run_id='run',case_id=session.CASE,
                sequence=1,instance_id='instance',operation='instance')
    for name in ['transition-oracle.jsonl']+(['before-logout-oracle.jsonl'] if variant=='logout_login' else []):
        (root/name).write_text(json.dumps(oracle)+'\n');(root/name).chmod(0o600)
    if variant in ('lock_unlock','sleep_wake','logout_login'):
        events={'lock_unlock':['locked','unlocked'],'sleep_wake':['will_sleep','did_wake'],
                'logout_login':['will_logout_or_poweroff']}[variant]
        names=['start']+events+([] if variant=='logout_login' else ['stopped'])
        records=[dict(sample,instance='watch',sequence=i+1,event=e,time=1.5+i) for i,e in enumerate(names)]
        (root/'session-watch.jsonl').write_text(''.join(json.dumps(x)+'\n' for x in records))
        (root/'session-watch.jsonl').chmod(0o600)
    return entries


class SessionTests(unittest.TestCase):
    def test_all_five_complete_variants(self):
        self.assertIn(session.CASE,SUPPORTED_CASES)
        self.assertEqual(set(REQUIRED_VARIANTS[session.CASE]),session.VARIANTS)
        with tempfile.TemporaryDirectory() as d:
            for v in session.VARIANTS:
                root=Path(d)/v;campaign_variant(root,v);session.validate_variant(root,v)

    def test_readiness_refuses_unknown_lock_and_bad_session(self):
        self.assertFalse(session.ready(dict(on_console=True,login_done=True,locked=None,security_session=1)))
        self.assertFalse(session.ready(dict(on_console=True,login_done=True,locked=False,security_session=-1)))

    def test_missing_permission_requires_explicit_denial(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d)/'v';e=campaign_variant(root,'missing_accessibility')
            for o in ({},{'code':'OTHER'},{'code':'SESSION_NOT_READY','nodes':[{}]}):
                bad=copy.deepcopy(e['before']);bad['observation']=o;write(root/'before.json',bad)
                with self.assertRaises(ValueError):session.validate_variant(root,'missing_accessibility')

    def test_stale_dispatch_causality_and_new_authority_required(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d)/'v';e=campaign_variant(root,'sleep_wake')
            for field,value in [('dispatch','dispatched'),('emitted_units',1),('outcome','unknown'),('error_code','OTHER'),('message','expired reference')]:
                bad=copy.deepcopy(e['restored']);bad['stale'][field]=value;write(root/'restored.json',bad)
                with self.assertRaises((ValueError,AssertionError)):session.validate_variant(root,'sleep_wake')
            bad=copy.deepcopy(e['restored']);bad['fresh_node']=e['before']['old_node'];write(root/'restored.json',bad)
            with self.assertRaises(ValueError):session.validate_variant(root,'sleep_wake')

    def test_bounded_terminal_cancel_and_blocked_state(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d)/'v';e=campaign_variant(root,'revoked_accessibility')
            for kind in ('slow','empty','not_revoked','order'):
                bad=copy.deepcopy(e['blocked'])
                if kind=='slow':bad['cancel_seconds']=.251
                if kind=='empty':bad['cancel']={}
                if kind=='not_revoked':bad['doctor']['result']['accessibility_trusted']=True
                if kind=='order':bad['started']=0
                write(root/'blocked.json',bad)
                with self.assertRaises(ValueError):session.validate_variant(root,'revoked_accessibility')

    def test_watch_identity_events_order_and_coverage(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d)/'v';campaign_variant(root,'sleep_wake');p=root/'session-watch.jsonl'
            original=[json.loads(x) for x in p.read_text().splitlines()]
            for kind in ('identity','sequence','event','order','time','expired','session'):
                bad=copy.deepcopy(original)
                if kind=='identity':bad[1]['instance']='other'
                if kind=='sequence':bad[1]['sequence']=9
                if kind=='event':bad[1]['event']='sample'
                if kind=='order':bad[1]['event'],bad[2]['event']=bad[2]['event'],bad[1]['event']
                if kind=='time':bad[1]['time']=99
                if kind=='expired':bad[-1]['event']='expired'
                if kind=='session':bad[1]['security_session']=9
                p.write_text(''.join(json.dumps(x)+'\n' for x in bad))
                with self.assertRaises(ValueError):session.validate_variant(root,'sleep_wake')

    def test_logout_requires_session_replacement_without_reboot(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d)/'v';e=campaign_variant(root,'logout_login')
            for key,value in [('security_session',1),('uptime',1)]:
                bad=copy.deepcopy(e['restored']);bad['sample'][key]=value;write(root/'restored.json',bad)
                with self.assertRaises(ValueError):session.validate_variant(root,'logout_login')

    def test_effect_cleanup_and_raw_request_binding(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d)/'v';e=campaign_variant(root,'sleep_wake')
            bad=copy.deepcopy(e['restored']);bad['cleanup']['complete']=False;write(root/'restored.json',bad)
            with self.assertRaises(ValueError):session.validate_variant(root,'sleep_wake')
            write(root/'restored.json',e['restored'])
            n=e['restored']['requests'][-1];p=root/f'driver-{n:03d}.request.json';raw=json.loads(p.read_text())
            raw['payload']['ref']['window_token']='other';write(p,raw)
            with self.assertRaises(ValueError):session.validate_variant(root,'sleep_wake')
            raw['payload']['ref']['window_token']='old';write(p,raw)
            p=root/'transition-oracle.jsonl';p.write_text(p.read_text().replace('"operation": "instance"','"operation": "apply"'))
            with self.assertRaises(ValueError):session.validate_variant(root,'sleep_wake')

    def test_private_exclusive_checkpoints_prevent_replay(self):
        with tempfile.TemporaryDirectory() as d:
            p=Path(d)/'intent.json';session.save(p,dict(original=True))
            with self.assertRaises(FileExistsError):session.save(p,dict(original=False))
            self.assertEqual(session.load(p),dict(original=True))
            p.chmod(0o644)
            with self.assertRaises(ValueError):session.load(p)

    def test_reserved_scope_requires_disposable_same_uid_and_reopening(self):
        valid=dict(reopened_deferred_case_ids=[session.CASE],reserved_session=dict(disposable=True,uid=os.getuid(),environment_id='lab'))
        with tempfile.TemporaryDirectory() as d, mock.patch('qualify_macos_phase4.validate_scope',return_value=(True,'')):
            p=Path(d)/'scope';write(p,valid);self.assertEqual(session.scope_check(p),valid)
            for field,value in [('disposable',False),('uid',-1),('environment_id','')]:
                bad=copy.deepcopy(valid);bad['reserved_session'][field]=value;write(p,bad)
                with self.assertRaises(ValueError):session.scope_check(p)
            bad=copy.deepcopy(valid);bad['reopened_deferred_case_ids']=[];write(p,bad)
            with self.assertRaises(ValueError):session.scope_check(p)

    def test_logout_relaunch_preserves_bundle_and_refuses_live_process(self):
        from types import SimpleNamespace
        with tempfile.TemporaryDirectory() as d:
            root=Path(d);app=root/'Phase4Fixture.app';app.mkdir();(app/'identity').write_text('original')
            (root/'fixture.stdout').write_text('original log')
            process=mock.Mock();process.poll.return_value=None
            owned=SimpleNamespace(scratch=root,case_dir=root,process=process)
            with self.assertRaises(session.CaseBlocked):session.prepare_relaunch(owned)
            self.assertTrue(app.exists());process.poll.return_value=0;session.prepare_relaunch(owned)
            self.assertFalse(app.exists())
            self.assertEqual((root/'Phase4Fixture-before-logout.app/identity').read_text(),'original')
            self.assertEqual((root/'before-logout-fixture.stdout').read_text(),'original log')
            with self.assertRaises(session.CaseBlocked):session.prepare_relaunch(owned)

    def test_missing_campaign_blocks_without_launch(self):
        with tempfile.TemporaryDirectory() as d, mock.patch('macos_phase4_live.FixtureSession') as fixture:
            records,cleanup=run_cases(Path('/driver'),Path('/fixture'),
                [dict(case_id=session.CASE,owner_module='K08',required=True,status='deferred')],Path(d),{session.CASE})
            self.assertEqual(records[0]['status'],'blocked');fixture.assert_not_called()

    def test_gate_refuses_missing_campaign(self):
        self.assertTrue(session.evidence_errors(dict(case_id=session.CASE,artifacts=[]),Path('/tmp/report.json')))
        self.assertEqual(session.evidence_errors(dict(case_id='other'),Path('/tmp/report.json')),[])

if __name__=='__main__':unittest.main()
