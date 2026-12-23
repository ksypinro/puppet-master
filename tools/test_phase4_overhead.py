"""Offline synthetic O03 evidence; never launch a GUI, capture, or workload."""
import copy
import hashlib
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest import mock
import macos_phase4_overhead as overhead
from test_phase4_activity import IDENTITY,metric
from macos_phase4_live import run_cases,SUPPORTED_CASES
from macos_phase4_variants import REQUIRED_VARIANTS


def config():
    limits={k:1e9 for k in overhead.LIMITS};limits.update(host_quiet_percent=10,host_busy_percent=90,noise_drift_percent=2)
    return dict(route='cli_ax_polling_scoped_recording',repetitions=3,limits=limits)


def call(start,end,result,args=None):
    return dict(started_ns=start,finished_ns=end,exit_code=0,stdout=json.dumps(dict(result=result)),stderr='',
        command=['/p/macos-driver',*(args or [])],child_user_seconds=.02,child_system_seconds=.01,child_max_rss_bytes=100000,
        wrapper_cpu_seconds=.005,wrapper_max_rss_bytes=10000,
        accounting='Darwin waited command tree; excludes detached processes and OS encoder services')


def trial(w,r,mode,index=0):
    phase=(index*40+3)*10**9;start=phase+3*10**9;end=start+10*10**9
    args=['--bundle-id',IDENTITY['bundle_id'],'--pid','123']
    targetargs=['process',*args,'--process-start-time-ns','100']
    a=call(start-20_000_000,start-10_000_000,metric(1_000_000_000)['result'],targetargs)
    cpu=1 if w=='idle' else 100
    b=call(end,end+10_000_000,metric(1_000_000_000+int(cpu*100_200_000))['result'],targetargs)
    obs=[call(start+i*2*10**9+10_000_000,start+i*2*10**9+100_000_000,
        dict(process=IDENTITY,coverage=dict(truncated=False)),['observe',*args]) for i in range(5)] if mode in ('ax','ax_capture') else []
    recording=None
    if mode in ('capture','ax_capture'):
        receipt=dict(bundle_id=IDENTITY['bundle_id'],pid=123,process_start_time_ns='100',path='/original/capture.mp4',
            recording_ready_uptime_ns=str(start+100_000_000),finalization_started_uptime_ns=str(start+6_100_000_000),finalization_finished_uptime_ns=str(start+6_200_000_000),
            width=100,height=100,display_topology=dict(generation='display'),sha256=hashlib.sha256(b'x'*2048).hexdigest())
        recording=call(start+10_000_000,start+6_300_000_000,receipt,['record',*args,'--duration-ms','6000','--output',receipt['path']])
    h0=dict(cpu_semantics='cumulative_since_boot',cpu_tick_unit='mach_processor_clock_ticks',host='lab',os_version='test',cpu_ticks=dict(user='1',system='1',nice='0',idle='8'))
    h1=dict(h0,cpu_ticks=dict(user='11',system='11',nice='0',idle='88'))
    return dict(host_before=call(start-100_000_000,start-50_000_000,h0,['telemetry','--interval-ms','0']),host_after=call(end+20_000_000,end+30_000_000,h1,['telemetry','--interval-ms','0']),workload=w,repetition=r,mode=mode,identity=IDENTITY,identity_after=dict(IDENTITY,active=True),
        target_before=a,target_after=b,quiet=call(phase-2*10**9,phase-10**9,dict(cpu_percent=5),['telemetry','--interval-ms','1000']),
        window_start_ns=start,window_end_ns=end,observations=obs,recording=recording,media_bytes=2048 if recording else 0,
        decode=dict(verdict='pass',decoded_frames=100),collector_cpu_seconds=.01,
        action=dict(started_ns=end+10**9,finished_ns=end+1_100_000_000,receipt=dict(dispatch='dispatched',outcome='completed',emitted_units=1),request=2,oracle_before=0,oracle_after=1),
        cleanup=dict(complete=True),baseline_close=dict(request=9,response=dict(state='stopped',close_refused=False),finished_ns=phase-3*10**9),run_id='run'+str(index),command_id='job'+str(index))


def trials():return [trial(w,r,m,i) for i,(w,r,m) in enumerate(overhead.schedule(3))]
def put(path,value):path.write_text(json.dumps(value));path.chmod(0o600)


def campaign(root):
    put(root/'manifest.json',dict(schema='macos.driver.overhead_campaign',source_hashes={},configuration=config(),scope_sha256='scope',
        reserved_session=dict(disposable=True,uid=os.getuid(),environment_id='lab'),hardware=dict(platform='mac',model='M',memory_bytes='100',logical_cpus=8,os_build='build')))
    for i,t in enumerate(trials()):
        d=root/f'trial-{i:03d}';d.mkdir(mode=0o700);put(d/'intent.json',{k:t[k] for k in ('workload','repetition','mode')});put(d/'trial.json',t)
        for name,c in [('host-before',t['host_before']),('host-after',t['host_after']),('quiet',t['quiet']),('target-before',t['target_before']),('target-after',t['target_after'])]+[(f'observe-{n}',c) for n,c in enumerate(t['observations'])]+([('recording',t['recording'])] if t['recording'] else []):put(d/(name+'.json'),c)
        if t['recording']:
            (d/'capture.mp4').write_bytes(b'x'*2048);(d/'capture.mp4').chmod(0o600);put(d/'decode.json',t['decode'])
        put(d/'cleanup.json',t['cleanup'])
        put(d/'driver-009.request.json',dict(operation='native.session.close',payload=dict(session_id='owned')))
        put(d/'driver-009.stdout.json',dict(result=t['baseline_close']['response']))
        ref=dict(element_token='owned')
        put(d/'driver-001.stdout.json',dict(result=dict(nodes=[dict(ref=ref,attributes=[dict(name='AXIdentifier',availability='available',value=dict(type='string',value='fixture.apply'))])])))
        put(d/'driver-002.request.json',dict(operation='native.action',payload=dict(kind='press',ref=ref)))
        put(d/'driver-002.stdout.json',dict(result=t['action']['receipt']))
        events=[];phase=(i*40+3)*10**9
        for operation,stamp in [('resource_started',phase),('apply',t['action']['started_ns']+1),('resource_finished',phase+30*10**9)]:
            value='1' if operation=='apply' else json.dumps(dict(command_id=t['command_id'],mode=t['workload'],worker=0,workers=1,pid=123,allocation_bytes=0,thermal_state=0,low_power_mode=False,iterations='100'))
            events.append(dict(schema='macos.driver.fixture_oracle',schema_version=1,run_id=t['run_id'],case_id=overhead.CASE,instance_id='fixture',sequence=len(events)+1,operation=operation,value=value,monotonic_ns=stamp))
        p=d/'benchmark-oracle.jsonl';p.write_text(''.join(json.dumps(e)+'\n' for e in events));p.chmod(0o600)


class OverheadTests(unittest.TestCase):
    def test_complete_counterbalanced_reducer_and_distinct_attribution(self):
        self.assertIn(overhead.CASE,SUPPORTED_CASES);self.assertEqual(overhead.VARIANTS,REQUIRED_VARIANTS[overhead.CASE])
        result=overhead.reduce_trials(trials(),config());self.assertEqual(result['latency']['action_ms']['count'],24)
        self.assertEqual(result['latency']['observation_ms']['count'],60)
        self.assertEqual(result['latency']['finalization_ms']['count'],12)
        self.assertIn('unattributed',result['attribution']['os_encoder_services'])
        self.assertEqual(result['groups']['idle:off']['storage_bytes']['maximum'],0)

    def test_missing_duplicate_reordered_trials_rejected(self):
        for kind in ('missing','duplicate','order'):
            rows=trials()
            if kind=='missing':rows.pop()
            if kind=='duplicate':rows[-1]=rows[0]
            if kind=='order':rows[0],rows[1]=rows[1],rows[0]
            with self.assertRaises(ValueError):overhead.reduce_trials(rows,config())

    def test_predeclared_limits_and_finite_values(self):
        for value in (float('nan'),float('inf'),-1,0,True):
            c=config();c['limits']['action_p95_ms']=value
            with self.assertRaises(ValueError):overhead.config_check(c)
        c=config();c['limits'].pop('storage_bytes')
        with self.assertRaises(ValueError):overhead.config_check(c)
        c=config();c['repetitions']=2
        with self.assertRaises(ValueError):overhead.config_check(c)
        self.assertEqual(overhead.percentile([1,2,3,100],.95),100)

    def test_limits_cannot_be_replaced_by_successful_collection(self):
        for key in ('target_cpu_delta_pp','observation_p95_ms','action_p95_ms','finalization_p95_ms','observer_cpu_seconds','storage_bytes'):
            c=config();c['limits'][key]=.001;rows=trials()
            if key=='target_cpu_delta_pp':
                r=rows[1]['target_after'];obj=json.loads(r['stdout']);obj['result']['cpu']['user_ns']=str(int(obj['result']['cpu']['user_ns'])+1000000000);r['stdout']=json.dumps(obj)
            with self.assertRaises(ValueError,msg=key):overhead.reduce_trials(rows,c)

    def test_identity_reset_gaps_capture_mode_and_uncertainty_fail(self):
        original=trial('cpu_one',0,'ax_capture')
        for kind in ('identity','reset','gap','slow','capture','decode'):
            t=copy.deepcopy(original)
            if kind=='identity':t['identity_after']['start_time_ns']='wrong'
            if kind=='reset':t['target_after']['stdout']=json.dumps(metric(0))
            if kind=='gap':t['observations'].pop()
            if kind=='slow':t['target_before']['finished_ns']+=10**9
            if kind=='capture':t['recording']=None
            if kind=='decode':t['decode']['verdict']='failed'
            with self.assertRaises(ValueError,msg=kind):overhead.trial_metrics(t,config())

    def test_noise_and_terminal_action_failures(self):
        for kind in ('quiet','drift','unknown','cleanup'):
            rows=trials()
            if kind=='quiet':rows[0]['quiet']['stdout']=json.dumps(dict(result=dict(cpu_percent=90)))
            if kind=='drift':rows[1]['quiet']['stdout']=json.dumps(dict(result=dict(cpu_percent=9)))
            if kind=='unknown':rows[0]['action']['receipt']['outcome']='unknown'
            if kind=='cleanup':rows[0]['cleanup']['complete']=False
            with self.assertRaises(ValueError,msg=kind):overhead.reduce_trials(rows,config())

    def test_host_load_during_window_and_counter_reset_fail(self):
        t=trial('idle',0,'off');c=config();c['limits']['host_busy_percent']=1
        with self.assertRaises(ValueError):overhead.trial_metrics(t,c)
        raw=json.loads(t['host_after']['stdout']);raw['result']['cpu_ticks']['user']='0';t['host_after']['stdout']=json.dumps(raw)
        with self.assertRaises(ValueError):overhead.trial_metrics(t,config())

    def test_recording_finalization_is_not_total_duration(self):
        t=trial('idle',0,'capture');result=overhead.trial_metrics(t,config());self.assertEqual(result['finalization_ms'],[100])
        raw=json.loads(t['recording']['stdout']);raw['result']['finalization_started_uptime_ns']='0';t['recording']['stdout']=json.dumps(raw)
        with self.assertRaises(ValueError):overhead.trial_metrics(t,config())

    def test_full_raw_bound_campaign_and_tampering(self):
        with tempfile.TemporaryDirectory() as temp,mock.patch('check_macos_phase4_gate.current_source_inventory',return_value={}):
            root=Path(temp);campaign(root);_,summary=overhead.validate_campaign(root,'scope')
            self.assertEqual(summary['latency']['action_ms']['count'],24)
            with self.assertRaises(ValueError):overhead.validate_campaign(root,'other')
            p=root/'trial-000/target-before.json';raw=json.loads(p.read_text());raw['command'][-1]='wrong';put(p,raw)
            with self.assertRaises(ValueError):overhead.validate_campaign(root)

    def test_no_campaign_blocks_without_starting_live_work(self):
        with tempfile.TemporaryDirectory() as d,mock.patch('macos_phase4_live.FixtureSession') as launch:
            rows,_=run_cases(Path('/driver'),Path('/fixture'),[dict(case_id=overhead.CASE,owner_module='K08',required=True,status='deferred')],Path(d),{overhead.CASE})
            self.assertEqual(rows[0]['status'],'blocked');launch.assert_not_called()
        self.assertTrue(overhead.evidence_errors(dict(case_id=overhead.CASE,artifacts=[]),Path('/tmp/report.json')))

if __name__=='__main__':unittest.main()
