"""Synthetic T36 evidence only: no Activity Monitor, workloads, or probes launched."""
import copy
import json
import os
import platform
from pathlib import Path
import tempfile
import unittest
from unittest import mock
import macos_phase4_activity as activity
from macos_phase4_live import run_cases, SUPPORTED_CASES
from macos_phase4_variants import REQUIRED_VARIANTS

IDENTITY=dict(pid=123,bundle_id='owned.fixture',start_time_ns='100',generation_token='owned.fixture:123:100')
MONITOR=dict(pid=456,bundle_id=activity.BUNDLE,start_time_ns='200',generation_token='monitor:456:200')


def put(path,data):
    path.write_text(json.dumps(data));path.chmod(0o600)


def probe(view='CPU',value='100.0',pid=123):
    nodes=[]
    def node(role,parent=None,**fields):
        n=dict(token=len(nodes),role=role,parent=parent,**fields);nodes.append(n);return n['token']
    root=node('AXApplication');node('AXRadioButton',root,AXTitle=view,AXValue=1)
    node('AXMenuItem',root,AXTitle=activity.REFRESH,AXMenuItemMarkChar='✓')
    node('AXTextField',root,AXSubrole='AXSearchField',AXValue='Phase4Fixture')
    table=node('AXOutline',root)
    for label in ['PID','Process Name','% CPU' if view=='CPU' else 'Memory']:
        col=node('AXColumn',table);node('AXButton',col,AXTitle=label)
    row=node('AXRow',table)
    for v in [str(pid),'Phase4Fixture',value]:
        cell=node('AXCell',row);node('AXStaticText',cell,AXValue=v)
    return dict(schema='macos.driver.activity_monitor_probe',pid=456,bundle_id=activity.BUNDLE,
                launch_time=1,complete=True,nodes=nodes,started_ns='0',finished_ns='1')


def metric(total):
    return dict(result=dict(process=copy.deepcopy(IDENTITY),
        cpu=dict(user_ns=str(total),system_ns='0',clock='nanoseconds_since_process_start',cumulative=True),
        memory=dict(resident_bytes=str(50*1024*1024),page_size_bytes='16384',source='proc_pidinfo_PROC_PIDTASKINFO',resident_semantics='instantaneous')))


def pair(start=3_000_000_000,mode='cpu_one'):
    percent=1 if mode=='idle' else 100
    args=['process','--bundle-id',IDENTITY['bundle_id'],'--pid','123','--process-start-time-ns','100']
    before=dict(started_ns=start,finished_ns=start+10_000_000,response=metric(1_000_000_000),exit_code=0,args=args)
    after=dict(started_ns=start+2_000_000_000,finished_ns=start+2_010_000_000,
               response=metric(1_000_000_000+percent*20_000_000),exit_code=0,args=args)
    p=probe('Memory' if mode=='memory' else 'CPU','65 MB' if mode=='memory' else str(percent))
    p.update(started_ns=str(start+20_000_000),finished_ns=str(start+200_000_000))
    observation=dict(coverage=dict(verdict='unique'),nodes=[dict(token='row',role='AXRow',attributes=[]),
        dict(token='pid',role='AXStaticText',parent_token='row',attributes=[dict(name='AXValue',availability='available',value=dict(type='string',value='123'))]),
        dict(token='name',role='AXStaticText',parent_token='row',attributes=[dict(name='AXValue',availability='available',value=dict(type='string',value='Phase4Fixture'))])])
    return dict(before=before,after=after,probe=p,observation=observation,observation_request=1)


def campaign(root):
    manifest=dict(schema='macos.driver.activity_campaign',source_hashes={},host=platform.platform(),scope_sha256='scope',
        reserved_session=dict(disposable=True,uid=os.getuid(),environment_id='lab'),
        configuration=dict(locale='en_US',refresh_label=activity.REFRESH,filter='Phase4Fixture'))
    put(root/'manifest.json',manifest);put(root/'before.json',dict(run_id='run',session=dict(process=IDENTITY)))
    events=[];serial=0
    for phase,mode in enumerate(activity.MODES):
        start=(phase*30+1)*1_000_000_000;end=start+20_000_000_000
        for op,at in [('resource_started',start),('resource_finished',end)]:
            for w in range(2 if mode=='cpu_two' else 1):
                value=dict(mode=mode,command_id=mode,worker=w,workers=2 if mode=='cpu_two' else 1,
                    allocation_bytes=32*1024*1024 if mode=='memory' else 0,iterations='100' if op.endswith('finished') else '0',pid=123)
                events.append(dict(schema='macos.driver.fixture_oracle',schema_version=1,run_id='run',case_id=activity.CASE,
                    sequence=len(events)+1,instance_id='fixture',control_id='fixture.resource',monotonic_ns=at,operation=op,value=json.dumps(value)))
        entry=dict(phase=mode,identity_before=IDENTITY,identity_after=dict(IDENTITY,active=False),
                   monitor_identity=MONITOR,monitor_identity_after=dict(MONITOR,active=True),command_id=mode,pairs=[])
        for i in range(3):
            p=pair(start+3_000_000_000+i*3_000_000_000,mode);serial+=1;p['observation_request']=serial
            put(root/f'{mode}-{i}-before.json',p['before']);put(root/f'{mode}-{i}-after.json',p['after']);put(root/f'{mode}-{i}-ui.json',p['probe'])
            put(root/f'driver-{serial:03d}.request.json',dict(operation='native.observe',payload=dict(bundle_id=activity.BUNDLE,pid=456)))
            put(root/f'driver-{serial:03d}.stdout.json',dict(result=p['observation']));entry['pairs'].append(p)
        put(root/(mode+'.json'),entry)
    p=root/'activity-oracle.jsonl';p.write_text(''.join(json.dumps(e)+'\n' for e in events));p.chmod(0o600)
    refusal=dict(args=['process','--bundle-id',IDENTITY['bundle_id'],'--pid','123','--process-start-time-ns','0'],response=dict(result=dict(code='TARGET_LOST')))
    put(root/'identity-refusal.json',refusal);put(root/'finished.json',dict(identity_refusal=refusal,cleanup=dict(complete=True)))


class ActivityTests(unittest.TestCase):
    def test_complete_campaign_and_variant_inventory(self):
        self.assertIn(activity.CASE,SUPPORTED_CASES);self.assertEqual(activity.VARIANTS,REQUIRED_VARIANTS[activity.CASE])
        with tempfile.TemporaryDirectory() as d,mock.patch('check_macos_phase4_gate.current_source_inventory',return_value={}):
            root=Path(d);campaign(root);_,result=activity.validate_campaign(root,'scope')
            self.assertEqual(len(result),4)
            self.assertEqual(result['cpu_one'][0]['driver_core_percent'],100)
            self.assertIsNone(result['memory'][0]['energy']['value'])
            self.assertEqual(result['memory'][0]['ui']['memory_display']['unit'],'MB')

    def test_ui_requires_actual_selected_view_filter_refresh_pid_and_headers(self):
        p=probe();activity.ui_row(p,123,'CPU')
        for kind in ('view','filter','refresh','pid','header','incomplete','duplicate'):
            bad=copy.deepcopy(p)
            if kind=='view':bad['nodes'][1]['AXValue']=0
            if kind=='filter':bad['nodes'][3]['AXValue']='other'
            if kind=='refresh':bad['nodes'][2]['AXMenuItemMarkChar']=''
            if kind=='pid':bad['nodes'][-5]['AXValue']='999'
            if kind=='header':bad['nodes'][6]['AXTitle']='Other'
            if kind=='incomplete':bad['complete']=False
            if kind=='duplicate':bad['nodes'].append(bad['nodes'][0])
            with self.assertRaises(ValueError,msg=kind):activity.ui_row(bad,123,'CPU')

    def test_numeric_locale_nonfinite_and_negative_rejected(self):
        for value in ['NaN','inf','-1','1,2','1,000','--',True]:
            with self.assertRaises(ValueError):activity.number(value)
        self.assertEqual(activity.number('200.5%'),200.5)

    def test_cpu_core_percent_not_host_normalized_and_memory_distinct(self):
        p=pair();p['after']['response']=metric(5_000_000_000)
        p['probe']=dict(probe(value='200'),started_ns=p['probe']['started_ns'],finished_ns=p['probe']['finished_ns'])
        self.assertEqual(activity.comparison(p,IDENTITY,'cpu_two')['driver_core_percent'],200)
        m=activity.comparison(pair(mode='memory'),IDENTITY,'memory')
        self.assertEqual(m['memory_comparison'],'different_metrics_not_equated')
        self.assertIsNone(m['io']['value']);self.assertGreater(m['driver_rss_bytes'],0)

    def test_wrong_identity_counter_reset_clock_and_timing_refused(self):
        for kind in ('identity','reset','clock','zero_interval','slow','outside','mismatch'):
            p=pair()
            if kind=='identity':p['after']['response']['result']['process']['start_time_ns']='999'
            if kind=='reset':p['after']['response']=metric(0)
            if kind=='clock':p['before']['response']['result']['cpu']['cumulative']=False
            if kind=='zero_interval':p['after']['started_ns']=p['before']['started_ns'];p['after']['finished_ns']=p['before']['finished_ns']
            if kind=='slow':p['before']['finished_ns']+=1_000_000_000
            if kind=='outside':p['probe']['finished_ns']=str(p['after']['finished_ns']+1)
            if kind=='mismatch':p['after']['response']=metric(10_000_000_000)
            with self.assertRaises(ValueError,msg=kind):activity.comparison(p,IDENTITY,'cpu_one')

    def test_native_pid_row_must_be_unique(self):
        o=pair()['observation'];activity.native_row(o,123)
        with self.assertRaises(ValueError):activity.native_row(o,999)
        o['nodes'][1]['attributes']=[]
        with self.assertRaises(ValueError):activity.native_row(o,123)

    def test_campaign_missing_workload_cleanup_scope_and_raw_binding_fail(self):
        with tempfile.TemporaryDirectory() as d,mock.patch('check_macos_phase4_gate.current_source_inventory',return_value={}):
            root=Path(d);campaign(root)
            with self.assertRaises(ValueError):activity.validate_campaign(root,'wrong')
            p=root/'finished.json';original=json.loads(p.read_text());bad=copy.deepcopy(original);bad['cleanup']['complete']=False;put(p,bad)
            with self.assertRaises(ValueError):activity.validate_campaign(root)
            put(p,original)
            p=root/'cpu_two.json';original=json.loads(p.read_text());bad=copy.deepcopy(original);bad['pairs'].pop();put(p,bad)
            with self.assertRaises(ValueError):activity.validate_campaign(root)
            put(p,original)
            p=root/'cpu_one-0-before.json';bad=json.loads(p.read_text());bad['args'][-1]='other';put(p,bad)
            with self.assertRaises(ValueError):activity.validate_campaign(root)

    def test_reserved_scope_and_no_campaign_never_launch(self):
        with tempfile.TemporaryDirectory() as d,mock.patch('macos_phase4_live.FixtureSession') as launch:
            result,_=run_cases(Path('/driver'),Path('/fixture'),[dict(case_id=activity.CASE,required=True,owner_module='K08',status='deferred')],Path(d),{activity.CASE})
            self.assertEqual(result[0]['status'],'blocked');launch.assert_not_called()
        self.assertTrue(activity.evidence_errors(dict(case_id=activity.CASE,artifacts=[]),Path('/tmp/report.json')))
        self.assertEqual(activity.evidence_errors(dict(case_id='other'),Path('/tmp/report.json')),[])

if __name__=='__main__':unittest.main()
