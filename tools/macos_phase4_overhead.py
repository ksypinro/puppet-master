"""Reserved matched benchmark for CLI AX polling and scoped video capture.

Native mutation latency is a separately timed post-window probe; persistent native
observer resource attribution is not inferred from subprocess resource accounting.
"""
from concurrent.futures import ThreadPoolExecutor
import json
import math
import os
from pathlib import Path
import platform
import resource
import shutil
import statistics
import subprocess
import sys
import time
from macos_phase4_live import FixtureSession,CaseBlocked,OracleIncomplete,read_oracle
from macos_phase4_session import load,save,digest,state_of
from macos_phase4_activity import counters,same_identity
from macos_phase4_finder import journal_clear

CASE='A01-DEFER-observer_overhead_latency'
MODES=('off','ax','capture','ax_capture')
WORKLOADS=('idle','cpu_one')
VARIANTS={'matched_idle','matched_active','role_costs','latency_distributions','noise_and_identity','capture_finalization'}
LIMITS={'host_busy_percent','host_quiet_percent','noise_drift_percent','target_cpu_delta_pp','target_rss_delta_bytes','observer_cpu_seconds',
        'capture_cpu_seconds','sampler_cpu_seconds','collector_cpu_seconds','command_peak_rss_bytes','storage_bytes','observation_p95_ms','action_p95_ms','finalization_p95_ms'}
ROOT=Path(__file__).resolve().parents[1]


def finite(value):
    if isinstance(value,bool) or not isinstance(value,(float,int)) or not math.isfinite(value):raise ValueError('finite numeric measurement required')
    return value


def config_check(config):
    if set(config)!= {'route','repetitions','limits'} or config['route']!='cli_ax_polling_scoped_recording':raise ValueError('explicit measured route required')
    if type(config['repetitions']) is not int or not 3<=config['repetitions']<=5:raise ValueError('three to five complete repetitions required')
    if set(config['limits'])!=LIMITS or any(finite(v)<=0 for v in config['limits'].values()):raise ValueError('all positive finite release limits must be predeclared')
    if config['limits']['host_busy_percent']>100 or config['limits']['host_quiet_percent']>100 or config['limits']['noise_drift_percent']>100:raise ValueError('host percentage limits exceed 100')


def schedule(repetitions):
    # Deterministic counterbalanced order; retain all trials, including failures.
    return [(w,r,MODES[(i+r)%4]) for w in WORKLOADS for r in range(repetitions) for i in range(4)]


def scope_check(path):
    from qualify_macos_phase4 import validate_scope
    ok,why=validate_scope(path,'environment')
    if not ok:raise ValueError(why)
    a=load(path);lab=a.get('reserved_session',{})
    if CASE not in a.get('reopened_deferred_case_ids',[]) or lab.get('disposable') is not True or lab.get('uid')!=os.getuid() or not lab.get('environment_id'):raise ValueError('same-UID reserved disposable benchmark environment required')
    config_check(a.get('observer_benchmark',{}));return a


def hardware():
    return dict(platform=platform.platform(),model=subprocess.check_output(['/usr/sbin/sysctl','-n','hw.model'],text=True).strip(),
        memory_bytes=subprocess.check_output(['/usr/sbin/sysctl','-n','hw.memsize'],text=True).strip(),
        logical_cpus=os.cpu_count(),os_build=subprocess.check_output(['/usr/bin/sw_vers','-buildVersion'],text=True).strip())


def percentile(values,p):
    if not values:raise ValueError('empty distribution')
    xs=sorted(finite(v) for v in values);return xs[max(0,math.ceil(len(xs)*p)-1)]


def distribution(values):
    return dict(count=len(values),minimum=min(values),median=statistics.median(values),p95=percentile(values,.95),maximum=max(values))


def command_result(record):
    if record['exit_code']!=0:raise ValueError('command failed; retained trial cannot pass')
    if not 0<record['finished_ns']-record['started_ns']<=45e9:raise ValueError('command clock/duration invalid')
    for key in ('child_user_seconds','child_system_seconds','child_max_rss_bytes','wrapper_cpu_seconds','wrapper_max_rss_bytes'):
        if finite(record[key])<0:raise ValueError('negative process resource usage')
    if record.get('accounting')!='Darwin waited command tree; excludes detached processes and OS encoder services':raise ValueError('accounting semantics differ')
    return json.loads(record['stdout'])['result']


def trial_metrics(t,config):
    identity=t['identity'];a,b=t['target_before'],t['target_after']
    ca,ra=counters(dict(result=command_result(a)),identity);cb,rb=counters(dict(result=command_result(b)),identity)
    ta=(a['started_ns']+a['finished_ns'])/2;tb=(b['started_ns']+b['finished_ns'])/2
    if not 9e9<=tb-ta<=13e9 or cb<ca or not same_identity(t['identity_after'],identity):raise ValueError('target interval/identity invalid')
    for sample in (a,b):
        if sample['finished_ns']-sample['started_ns']>500e6:raise ValueError('counter sample uncertainty too large')
    quiet=finite(command_result(t['quiet'])['cpu_percent'])
    if not 0<=quiet<=config['limits']['host_quiet_percent']:raise ValueError('pretrial host not quiet')
    h0,h1=[command_result(t[k]) for k in ('host_before','host_after')]
    if any(h.get('cpu_semantics')!='cumulative_since_boot' or h.get('cpu_tick_unit')!='mach_processor_clock_ticks' for h in (h0,h1)) or h0['host']!=h1['host'] or h0['os_version']!=h1['os_version']:
        raise ValueError('host identity/counter semantics differ')
    if set(h0['cpu_ticks'])!={'user','system','idle','nice'} or set(h1['cpu_ticks'])!=set(h0['cpu_ticks']):raise ValueError('host counters incomplete')
    delta={k:int(h1['cpu_ticks'][k])-int(h0['cpu_ticks'][k]) for k in h0['cpu_ticks']}
    if min(delta.values())<0 or sum(delta.values())<=0:raise ValueError('host counters reset or empty interval')
    if not t['host_before']['finished_ns']<=a['started_ns'] or not b['finished_ns']<=t['host_after']['started_ns']:raise ValueError('host counters do not bracket target window')
    host_busy=100*(1-delta['idle']/sum(delta.values()))
    if host_busy>config['limits']['host_busy_percent']:raise ValueError('whole-window host load exceeds limit')
    expected_ax=5 if t['mode'] in ('ax','ax_capture') else 0
    if len(t['observations'])!=expected_ax:raise ValueError('missing/extra AX polling samples')
    obs_ms=[]
    for i,c in enumerate(t['observations']):
        result=command_result(c)
        if not same_identity(result['process'],identity) or result['coverage']['truncated'] is not False:raise ValueError('AX process changed or truncated')
        if not t['window_start_ns']+i*2e9<=c['started_ns']<=t['window_start_ns']+i*2e9+500e6 or c['finished_ns']>t['window_end_ns']:raise ValueError('poll deadline missed or gap')
        obs_ms.append((c['finished_ns']-c['started_ns'])/1e6)
    expected_capture=t['mode'] in ('capture','ax_capture')
    if (t.get('recording') is not None)!=expected_capture:raise ValueError('capture presence differs from assigned mode')
    cap_cpu=0;final_ms=[];storage=0;capture_rss=0
    if expected_capture:
        c=t['recording'];receipt=command_result(c)
        if (receipt['bundle_id'],receipt['pid'],receipt['process_start_time_ns'])!=(identity['bundle_id'],identity['pid'],identity['start_time_ns']):raise ValueError('capture target mismatch')
        ready=int(receipt['recording_ready_uptime_ns']);begin=int(receipt['finalization_started_uptime_ns']);end=int(receipt['finalization_finished_uptime_ns'])
        if not c['started_ns']<=ready<begin<=end<=c['finished_ns']<=t['window_end_ns'] or not 5.5e9<=begin-ready<=7.5e9:raise ValueError('recording readiness/finalization clocks invalid')
        final_ms=[(end-begin)/1e6];cap_cpu=c['child_user_seconds']+c['child_system_seconds'];capture_rss=c['child_max_rss_bytes'];storage=t['media_bytes']
        if storage<=1024 or t['decode']['verdict']!='pass' or t['decode']['decoded_frames']<1:raise ValueError('recording not independently decoded')
    action=t['action'];receipt=action['receipt']
    if receipt.get('dispatch')!='dispatched' or receipt.get('outcome')!='completed' or receipt.get('emitted_units')!=1 or action['oracle_after']-action['oracle_before']!=1:raise ValueError('native action did not commit exactly once')
    if not t['window_end_ns']<=action['started_ns']<action['finished_ns']:raise ValueError('action probe mixed into resource window')
    action_ms=(action['finished_ns']-action['started_ns'])/1e6
    if t['cleanup'].get('complete') is not True:raise ValueError('cleanup incomplete')
    obs_cpu=sum(c['child_user_seconds']+c['child_system_seconds'] for c in t['observations'])
    calls=[t['quiet'],t['host_before'],t['host_after'],a,b,*t['observations']]+([t['recording']] if expected_capture else [])
    sampler_cpu=sum(c['child_user_seconds']+c['child_system_seconds'] for c in [t['quiet'],t['host_before'],t['host_after'],a,b])+sum(c['wrapper_cpu_seconds'] for c in calls)
    collector_cpu=finite(t['collector_cpu_seconds'])
    if collector_cpu<0:raise ValueError('collector CPU reset')
    return dict(host_busy_percent=host_busy,target_cpu_percent=100*(cb-ca)/(tb-ta),target_rss_bytes=max(ra,rb),quiet_percent=quiet,
        observer_cpu_seconds=obs_cpu,capture_cpu_seconds=cap_cpu,sampler_cpu_seconds=sampler_cpu,collector_cpu_seconds=collector_cpu,command_peak_rss_bytes=max([capture_rss]+[c['child_max_rss_bytes'] for c in t['observations']]),
        storage_bytes=storage,observation_ms=obs_ms,action_ms=action_ms,finalization_ms=final_ms)


def reduce_trials(trials,config):
    config_check(config);expected=schedule(config['repetitions'])
    if [(t['workload'],t['repetition'],t['mode']) for t in trials]!=expected:raise ValueError('missing/reordered/duplicate trials')
    results=[trial_metrics(t,config) for t in trials];groups={};deltas=[]
    for w in WORKLOADS:
        for mode in MODES:
            rows=[r for t,r in zip(trials,results) if t['workload']==w and t['mode']==mode]
            groups[w+':'+mode]={k:distribution([r[k] for r in rows]) for k in ('host_busy_percent','target_cpu_percent','target_rss_bytes','observer_cpu_seconds','capture_cpu_seconds','sampler_cpu_seconds','collector_cpu_seconds','command_peak_rss_bytes','storage_bytes')}
        for rep in range(config['repetitions']):
            rows={t['mode']:r for t,r in zip(trials,results) if t['workload']==w and t['repetition']==rep};base=rows['off']
            for mode in MODES[1:]:
                row=rows[mode]
                if abs(row['quiet_percent']-base['quiet_percent'])>config['limits']['noise_drift_percent']:raise ValueError('matched host noise drift exceeds limit')
                delta=dict(workload=w,repetition=rep,mode=mode,target_cpu_delta_pp=row['target_cpu_percent']-base['target_cpu_percent'],target_rss_delta_bytes=row['target_rss_bytes']-base['target_rss_bytes'])
                for k in ('target_cpu_delta_pp','target_rss_delta_bytes'):
                    if delta[k]>config['limits'][k]:raise ValueError('paired release limit exceeded: '+k)
                deltas.append(delta)
    latency=dict(observation_ms=distribution([v for r in results for v in r['observation_ms']]),
                 action_ms=distribution([r['action_ms'] for r in results]),finalization_ms=distribution([v for r in results for v in r['finalization_ms']]))
    for name,key in [('observation_ms','observation_p95_ms'),('action_ms','action_p95_ms'),('finalization_ms','finalization_p95_ms')]:
        if latency[name]['p95']>config['limits'][key]:raise ValueError('latency release limit exceeded: '+key)
    for key in ('observer_cpu_seconds','capture_cpu_seconds','sampler_cpu_seconds','collector_cpu_seconds','command_peak_rss_bytes','storage_bytes'):
        if max(r[key] for r in results)>config['limits'][key]:raise ValueError('resource release limit exceeded: '+key)
    return dict(groups=groups,paired_deltas=deltas,latency=latency,
        attribution=dict(target='identity-checked process counters',observer='waited CLI AX polling commands',capture='waited recording commands including in-process encoder work',
            os_encoder_services='unattributed; not charged to target or reported as zero',persistent_native_observer='outside resource comparison; native action probe measured separately'),
        action_scope='post-window native press latency, not action latency during recording',storage_scope='retained encoded output bytes, not physical disk I/O')


def collect(root,scope,driver,fixture):
    from check_macos_phase4_gate import current_source_inventory
    auth=scope_check(scope);config=auth['observer_benchmark'];config_check(config)
    if root.exists():raise ValueError('new campaign directory required; failed trials cannot be silently replayed')
    root.mkdir(mode=0o700)
    initial=hardware();manifest=dict(schema='macos.driver.overhead_campaign',source_hashes=current_source_inventory(),hardware=initial,
        scope_sha256=digest(scope),authorization_id=auth['authorization_id'],reserved_session=auth['reserved_session'],configuration=config,
        binaries={p.name:digest(p) for p in (driver,fixture)})
    save(root/'manifest.json',manifest)
    if not shutil.which('ffprobe') or not shutil.which('ffmpeg'):raise CaseBlocked('independent media decoder required')
    for index,(workload,repetition,mode) in enumerate(schedule(config['repetitions'])):
        scope_check(scope)
        if digest(scope)!=manifest['scope_sha256']:raise ValueError('authorization changed during campaign')
        directory=root/f'trial-{index:03d}';directory.mkdir(mode=0o700);save(directory/'intent.json',dict(workload=workload,repetition=repetition,mode=mode))
        s=FixtureSession(driver,fixture,directory,CASE);cleanup=None
        def command(name,args):
            path=directory/(name+'.json')
            subprocess.run([sys.executable,str(ROOT/'tools/macos_benchmark_command.py'),'--output',str(path),'--',str(driver),*args],env=s.environment,check=True,timeout=50,capture_output=True)
            c=load(path);command_result(c);return c
        def close_service():
            status=s.request('native.session.status',{})['result']
            if status.get('session_id'):
                result=s.request('native.session.close',dict(session_id=status['session_id']))['result']
                if result.get('state')!='stopped' or result.get('close_refused'):raise CaseBlocked('owned observer service close not confirmed')
            else:
                raise CaseBlocked('setup observer service identity unavailable; off state cannot be proved')
            s.service_started=False
            return dict(request=s.calls,response=result,finished_ns=time.monotonic_ns())
        try:
            if hardware()!=initial:raise CaseBlocked('hardware/OS configuration changed')
            if not journal_clear(s.journal):raise CaseBlocked('unresolved owned journal')
            s.launch();s.observe();identity=state_of(s)['process'];baseline_close=close_service()
            usage_start=resource.getrusage(resource.RUSAGE_SELF)
            quiet=command('quiet',['telemetry','--interval-ms','1000'])
            if command_result(quiet)['cpu_percent']>config['limits']['host_quiet_percent']:raise CaseBlocked('host noise exceeds declared limit')
            instances={e['instance_id'] for e in s.events() if e['operation']=='instance'}
            if len(instances)!=1:raise CaseBlocked('ambiguous owned fixture')
            job=s.command('resource_'+workload,next(iter(instances)));deadline=time.monotonic()+3
            while time.monotonic()<deadline:
                starts=[e for e in s.events() if e['operation']=='resource_started' and json.loads(e['value'])['command_id']==job]
                if len(starts)==1:break
                time.sleep(.05)
            else:raise CaseBlocked('workload did not start')
            time.sleep(2)
            args=['process','--bundle-id',s.bundle,'--pid',str(s.process.pid),'--process-start-time-ns',identity['start_time_ns']]
            host_before=command('host-before',['telemetry','--interval-ms','0'])
            before=command('target-before',args);start=time.monotonic_ns();record=None;observations=[]
            def polling():
                out=[]
                for i in range(5):
                    delay=(start+i*2_000_000_000-time.monotonic_ns())/1e9
                    if delay>0:time.sleep(delay)
                    out.append(command(f'observe-{i}',['observe','--bundle-id',s.bundle,'--pid',str(s.process.pid)]))
                return out
            media=directory/'capture.mp4'
            with ThreadPoolExecutor(max_workers=2) as pool:
                ax=pool.submit(polling) if mode in ('ax','ax_capture') else None
                cap=pool.submit(command,'recording',['record','--bundle-id',s.bundle,'--pid',str(s.process.pid),'--duration-ms','6000','--output',str(media)]) if mode in ('capture','ax_capture') else None
                if ax:observations=ax.result()
                if cap:record=cap.result()
            delay=(start+10_000_000_000-time.monotonic_ns())/1e9
            if delay>0:time.sleep(delay)
            end=time.monotonic_ns();after=command('target-after',args)
            host_after=command('host-after',['telemetry','--interval-ms','0'])
            usage_end=resource.getrusage(resource.RUSAGE_SELF)
            collector_cpu=usage_end.ru_utime+usage_end.ru_stime-usage_start.ru_utime-usage_start.ru_stime
            # Action probes are after the resource window, identical across assigned modes.
            observation=s.observe();node=s.node(observation,'fixture.apply');oracle_before=sum(e['operation']=='apply' for e in s.events())
            act_start=time.monotonic_ns();receipt=s.action(node,'press',delivery=dict(delivery='semantic_ax',allow_foreground=True));act_end=time.monotonic_ns()
            act_request=s.calls;oracle_after=sum(e['operation']=='apply' for e in s.events())
            deadline=time.monotonic()+35
            while time.monotonic()<deadline:
                finishes=[e for e in s.events() if e['operation']=='resource_finished' and json.loads(e['value'])['command_id']==job]
                if len(finishes)==1:break
                time.sleep(.1)
            else:raise CaseBlocked('workload finish not observed')
            shutil.copyfile(s.oracle,directory/'benchmark-oracle.jsonl');(directory/'benchmark-oracle.jsonl').chmod(0o600)
            trial=dict(workload=workload,repetition=repetition,mode=mode,identity=identity,identity_after=state_of(s)['process'],
                run_id=s.run_id,baseline_close=baseline_close,collector_cpu_seconds=collector_cpu,command_id=job,quiet=quiet,host_before=host_before,host_after=host_after,target_before=before,target_after=after,window_start_ns=start,window_end_ns=end,
                observations=observations,recording=record,media_bytes=media.stat().st_size if record else 0,
                action=dict(started_ns=act_start,finished_ns=act_end,receipt=receipt,request=act_request,oracle_before=oracle_before,oracle_after=oracle_after))
            cleanup=s.cleanup();trial['cleanup']=cleanup
            if record:
                # Run decoding after all resource/latency/workload measurements and cleanup.
                from phase10_integrated_smoke import decode_recording
                trial['decode']=decode_recording(media,6000);save(directory/'decode.json',trial['decode'])
            trial_metrics(trial,config);save(directory/'trial.json',trial)
        except Exception as error:
            cleanup=cleanup if cleanup is not None else s.cleanup();save(directory/'failure.json',dict(reason=str(error),cleanup=cleanup));raise
        finally:
            for p in directory.iterdir():
                if p.is_file() and not p.is_symlink():p.chmod(0o600)
    if hardware()!=initial or current_source_inventory()!=manifest['source_hashes']:raise ValueError('benchmark source/environment changed')
    _,summary=validate_campaign(root,digest(scope));save(root/'summary.json',summary)
    return summary


def validate_campaign(root,scope_hash=None):
    from check_macos_phase4_gate import current_source_inventory
    if root.is_symlink() or root.stat().st_uid!=os.getuid() or root.stat().st_mode&0o077:raise ValueError('private owned benchmark required')
    m=load(root/'manifest.json');config=m['configuration'];config_check(config)
    if m.get('schema')!='macos.driver.overhead_campaign' or m.get('source_hashes')!=current_source_inventory():raise ValueError('stale benchmark sources')
    if scope_hash is not None and m.get('scope_sha256')!=scope_hash:raise ValueError('scope mismatch')
    lab=m.get('reserved_session',{})
    if lab.get('disposable') is not True or lab.get('uid')!=os.getuid() or not lab.get('environment_id'):raise ValueError('reserved environment missing')
    if not all(m.get('hardware',{}).get(k) for k in ('platform','model','memory_bytes','logical_cpus','os_build')):raise ValueError('hardware identity incomplete')
    trials=[];topology=None;last_end=0
    for index,(workload,repetition,mode) in enumerate(schedule(config['repetitions'])):
        directory=root/f'trial-{index:03d}';t=load(directory/'trial.json')
        if (directory/'failure.json').exists():raise ValueError('failed trial cannot be promoted')
        if (t['workload'],t['repetition'],t['mode'])!=(workload,repetition,mode):raise ValueError('assigned trial order differs')
        if load(directory/'intent.json')!=dict(workload=workload,repetition=repetition,mode=mode):raise ValueError('trial intent differs')
        closure=t['baseline_close'];n=closure['request']
        close_req=load(directory/f'driver-{n:03d}.request.json');close_res=load(directory/f'driver-{n:03d}.stdout.json')['result']
        if close_req['operation']!='native.session.close' or close_res!=closure['response'] or close_res.get('state')!='stopped' or close_res.get('close_refused') or closure['finished_ns']>t['quiet']['started_ns']:raise ValueError('baseline observer-off state unproven')
        identity=t['identity'];args=['--bundle-id',identity['bundle_id'],'--pid',str(identity['pid'])]
        calls=[('quiet',t['quiet'],['telemetry','--interval-ms','1000']),
               ('host-before',t['host_before'],['telemetry','--interval-ms','0']),('host-after',t['host_after'],['telemetry','--interval-ms','0']),
               ('target-before',t['target_before'],['process',*args,'--process-start-time-ns',identity['start_time_ns']]),
               ('target-after',t['target_after'],['process',*args,'--process-start-time-ns',identity['start_time_ns']])]
        calls += [(f'observe-{i}',c,['observe',*args]) for i,c in enumerate(t['observations'])]
        if t.get('recording'):
            receipt=command_result(t['recording']);calls.append(('recording',t['recording'],['record',*args,'--duration-ms','6000','--output',receipt['path']]))
            media=directory/'capture.mp4'
            if media.is_symlink() or not media.is_file() or media.stat().st_size!=t['media_bytes'] or digest(media)!=receipt['sha256']:raise ValueError('retained media differs')
            if t['decode']!=load(directory/'decode.json'):raise ValueError('decoder evidence differs')
            current=(receipt['width'],receipt['height'],receipt['display_topology'])
            if topology is not None and current!=topology:raise ValueError('display topology or capture dimensions changed')
            topology=current
        elif (directory/'capture.mp4').exists():raise ValueError('capture in assigned off trial')
        for name,c,expected in calls:
            if c!=load(directory/(name+'.json')) or Path(c['command'][0]).name!='macos-driver' or c['command'][1:]!=expected:raise ValueError('raw command binding differs')
            command_result(c)
        if not t['target_before']['finished_ns']<=t['window_start_ns']<t['window_end_ns']<=t['target_after']['started_ns']:raise ValueError('window not bracketed')
        if not 10e9<=t['window_end_ns']-t['window_start_ns']<=11e9:raise ValueError('resource window missed')
        events=read_oracle(directory/'benchmark-oracle.jsonl',t['run_id'],CASE)
        starts=[];ends=[]
        for e in events:
            if e['operation'] not in ('resource_started','resource_finished'):continue
            v=json.loads(e['value'])
            if v['command_id']!=t['command_id']:raise ValueError('unexpected extra workload')
            if v['mode']!=workload or v['worker']!=0 or v['workers']!=1 or v['pid']!=identity['pid'] or v['allocation_bytes']!=0 or v['thermal_state']!=0 or v['low_power_mode'] is not False:raise ValueError('workload/thermal/power mismatch')
            (starts if e['operation']=='resource_started' else ends).append(e)
            if e['operation']=='resource_finished' and int(v['iterations'])<=0:raise ValueError('no workload progress')
        if len(starts)!=1 or len(ends)!=1:raise ValueError('workload events incomplete')
        begin,end=starts[0]['monotonic_ns'],ends[0]['monotonic_ns']
        if not 29e9<=end-begin<=35e9 or begin<=last_end or t['quiet']['finished_ns']>begin or t['window_start_ns']<begin+2e9 or t['target_after']['finished_ns']>=end:raise ValueError('workload/measurement timing differs')
        last_end=end
        action=t['action'];n=action['request'];req=load(directory/f'driver-{n:03d}.request.json');res=load(directory/f'driver-{n:03d}.stdout.json')['result']
        observation=load(directory/f'driver-{n-1:03d}.stdout.json')['result']
        from macos_phase4_live import attribute
        matches=[node for node in observation.get('nodes',[]) if node.get('ref')==req['payload'].get('ref') and attribute(node,'AXIdentifier')==dict(type='string',value='fixture.apply')]
        if len(matches)!=1 or req['operation']!='native.action' or req['payload']['kind']!='press' or res!=action['receipt']:raise ValueError('action evidence not bound')
        committed=[e for e in events if e['operation']=='apply']
        if len(committed)!=1 or action['oracle_before']!=0 or action['oracle_after']!=1 or not action['started_ns']<=committed[0]['monotonic_ns']<=action['finished_ns']<end:raise ValueError('action oracle/latency window differs')
        if t['cleanup']!=load(directory/'cleanup.json'):raise ValueError('cleanup not bound')
        trials.append(t)
    return m,reduce_trials(trials,config)


def import_case(campaign,output,scope_hash,driver,fixture):
    m,summary=validate_campaign(campaign,scope_hash)
    if m['hardware']!=hardware():raise ValueError('benchmark hardware differs from this import host')
    if m.get('binaries')!={p.name:digest(p) for p in (driver,fixture)}:raise ValueError('pinned build differs')
    if load(campaign/'summary.json')!=summary:raise ValueError('derived benchmark summary differs')
    target=output/CASE;shutil.copytree(campaign,target,symlinks=True);artifacts=[]
    for p in target.rglob('*'):
        if p.is_symlink():raise ValueError('symlink benchmark artifact')
        if p.is_file():p.chmod(0o600);artifacts.append(dict(path=str(p.relative_to(output)),sha256=digest(p)))
    return dict(case_id=CASE,required=True,status='pass',reason='predeclared matched CLI AX polling/capture benchmark limits passed',oracle_independent=True,artifacts=artifacts,
        variants=[dict(variant=v,status='pass',oracle_independent=True,artifact_paths=[str(Path(CASE)/'summary.json')]) for v in sorted(VARIANTS)])


def evidence_errors(case,report_path):
    if case.get('case_id')!=CASE:return []
    try:
        matches=[a for a in case.get('artifacts',[]) if Path(a.get('path','')).name=='manifest.json']
        if len(matches)!=1:raise ValueError('missing/ambiguous benchmark manifest')
        root=(report_path.parent/matches[0]['path']).resolve().parent
        if not root.is_relative_to(report_path.parent.resolve()):raise ValueError('benchmark escapes report')
        bound={(report_path.parent/a['path']).resolve() for a in case['artifacts']}
        if any(p.is_symlink() or (p.is_file() and p.resolve() not in bound) for p in root.rglob('*')):raise ValueError('unbound benchmark evidence')
        _,summary=validate_campaign(root)
        if load(root/'summary.json')!=summary:raise ValueError('derived summary differs')
    except (OSError,ValueError,KeyError,TypeError,OverflowError,AssertionError,CaseBlocked,OracleIncomplete) as e:return ['Observer benchmark: '+str(e)]
    return []
