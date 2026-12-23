"""T36 reserved Activity Monitor comparison. Read UI; never operate its controls."""
import json
import math
import os
import platform
from pathlib import Path
import re
import shutil
import subprocess
import time
from macos_phase4_live import FixtureSession,CaseBlocked,OracleIncomplete,read_oracle
from macos_phase4_apps import RealAppSession
from macos_phase4_session import load,save,digest,reconstruct,state_of
from macos_phase4_finder import journal_clear

CASE='A01-DEFER-activity_monitor_comparison'
MODES=('idle','cpu_one','cpu_two','memory')
VARIANTS=set(MODES)|{'identity_refusal','unavailable_semantics'}
BUNDLE='com.apple.ActivityMonitor'
REFRESH='Very Often (1 sec)'


def number(value):
    if isinstance(value,bool):raise ValueError('boolean is not a metric')
    text=str(value).strip().removesuffix('%').strip()
    if not re.fullmatch(r'\d+(?:\.\d+)?',text):raise ValueError('ambiguous/non-English/nonfinite metric')
    n=float(text)
    if not math.isfinite(n):raise ValueError('nonfinite metric')
    return n


def ui_row(probe,pid,view):
    if probe.get('schema')!='macos.driver.activity_monitor_probe' or probe.get('bundle_id')!=BUNDLE or probe.get('complete') is not True or not probe.get('launch_time'):raise ValueError('incomplete Activity Monitor capture')
    nodes=probe['nodes'];by={n['token']:n for n in nodes}
    if len(by)!=len(nodes):raise ValueError('duplicate node identity')
    children={}
    for n in nodes:children.setdefault(n.get('parent'),[]).append(n)
    def descendants(n):
        result=[];pending=[n];seen=set()
        while pending:
            x=pending.pop(0)
            if x['token'] in seen:raise ValueError('cyclic UI tree')
            seen.add(x['token']);result.append(x);pending.extend(children.get(x['token'],[]))
        return result
    def texts(n):
        return list(dict.fromkeys(str(x[k]) for x in descendants(n) for k in ('AXValue','AXTitle') if isinstance(x.get(k),(str,int,float)) and not isinstance(x.get(k),bool) and str(x[k])))
    tabs=[n for n in nodes if n['role'] in ('AXRadioButton','AXButton') and n.get('AXTitle',n.get('AXDescription'))==view and (n.get('AXSelected') is True or n.get('AXValue')==1)]
    if len(tabs)!=1:raise ValueError('selected CPU/Memory view unproven')
    refresh=[n for n in nodes if n['role']=='AXMenuItem' and n.get('AXTitle')==REFRESH and n.get('AXMenuItemMarkChar') in ('✓','√')]
    if len(refresh)!=1:raise ValueError('actual one-second refresh selection not captured')
    searches=[n for n in nodes if n['role']=='AXSearchField' or n.get('AXSubrole')=='AXSearchField']
    if len(searches)!=1 or searches[0].get('AXValue')!='Phase4Fixture':raise ValueError('actual owned-fixture filter unproven')
    found=[]
    for table in [n for n in nodes if n['role'] in ('AXTable','AXOutline')]:
        columns=[n for n in children.get(table['token'],[]) if n['role']=='AXColumn']
        labels=[]
        for column in columns:
            headers=[n for n in descendants(column) if n['role']=='AXButton' and n.get('AXTitle')]
            if len(headers)!=1:raise ValueError('column header/order unavailable')
            labels.append(headers[0]['AXTitle'])
        required=['PID','Process Name','% CPU' if view=='CPU' else 'Memory']
        if not all(labels.count(k)==1 for k in required):continue
        for row in [n for n in children.get(table['token'],[]) if n['role']=='AXRow']:
            cells=children.get(row['token'],[])
            if len(cells)!=len(labels):raise ValueError('row/column structure differs')
            values={}
            for label,cell in zip(labels,cells):
                t=texts(cell)
                if label in required:
                    if len(t)!=1:raise ValueError('ambiguous cell text')
                    values[label]=t[0]
            if values.get('PID')==str(pid):found.append(values)
    if len(found)!=1 or found[0]['Process Name']!='Phase4Fixture':raise ValueError('owned PID row missing/ambiguous')
    row=found[0]
    if view=='CPU':row['core_percent']=number(row['% CPU'])
    else:
        match=re.fullmatch(r'(\d+(?:\.\d+)?)\s*(bytes|B|KB|MB|GB|TB)',row['Memory'])
        if not match or number(match[1])<=0:raise ValueError('memory display unavailable/ambiguous')
        row['memory_display']=dict(value=number(match[1]),unit=match[2],semantics='Activity Monitor Memory; not RSS')
    return row


def native_row(observation,pid):
    """Require the same PID/name row in the public native observation."""
    from macos_phase4_live import attribute
    nodes=observation['nodes'];children={}
    for n in nodes:children.setdefault(n.get('parent_token'),[]).append(n)
    matches=[]
    for row in nodes:
        if row.get('role')!='AXRow':continue
        values=set();pending=[row];seen=set()
        while pending:
            node=pending.pop()
            if node['token'] in seen:raise ValueError('cyclic native observation')
            seen.add(node['token']);pending.extend(children.get(node['token'],[]))
            for key in ('AXValue','AXTitle'):
                value=attribute(node,key)
                if value and value.get('type') in ('string','number'):values.add(str(value['value']))
        if str(pid) in values and 'Phase4Fixture' in values:matches.append(row)
    if len(matches)!=1:raise ValueError('owned PID row absent/ambiguous in native observation')


def same_identity(a,b):
    return all(a.get(k) is not None and a.get(k)==b.get(k) for k in ('pid','bundle_id','start_time_ns','generation_token'))


def counters(sample,identity):
    data=sample['result']
    p=data['process']
    for key in ('pid','bundle_id','start_time_ns','generation_token'):
        if p.get(key)!=identity.get(key) or p.get(key) is None:raise ValueError('process generation mismatch')
    c=data['cpu'];m=data['memory']
    if c.get('cumulative') is not True or c.get('clock')!='nanoseconds_since_process_start' or m.get('source')!='proc_pidinfo_PROC_PIDTASKINFO':raise ValueError('counter semantics differ')
    def integer(s):
        if not isinstance(s,str) or not re.fullmatch(r'\d+',s):raise ValueError('counter is not an unsigned integer string')
        return int(s)
    total=integer(c['user_ns'])+integer(c['system_ns']);rss=integer(m['resident_bytes'])
    if rss<=0 or integer(m['page_size_bytes'])<=0 or m.get('resident_semantics')!='instantaneous':raise ValueError('RSS unavailable')
    return total,rss


def comparison(pair,identity,mode):
    a,b=pair['before'],pair['after'];ca,_=counters(a['response'],identity);cb,rss=counters(b['response'],identity)
    for call in (a,b):
        if not 0<=call['finished_ns']-call['started_ns']<=500_000_000:raise ValueError('counter sample timing uncertainty too large')
    t0=(a['started_ns']+a['finished_ns'])/2;t1=(b['started_ns']+b['finished_ns'])/2
    if cb<ca or not 1e9<=t1-t0<=8e9:raise ValueError('counter reset or invalid sample interval')
    probe=pair['probe']
    if not a['finished_ns']<=int(probe['started_ns'])<=int(probe['finished_ns'])<=b['started_ns']:raise ValueError('UI capture not bracketed by process counters')
    row=ui_row(probe,identity['pid'],'Memory' if mode=='memory' else 'CPU')
    cpu=100*(cb-ca)/(t1-t0)
    result=dict(driver_core_percent=cpu,driver_rss_bytes=rss,ui=row,
        memory_comparison='different_metrics_not_equated',io=dict(value=None,reason='not collected by this process adapter'),
        energy=dict(value=None,reason='no supported equivalent; Activity Monitor Energy not collected'),
        compressed_memory=dict(value=None,reason='not collected'),swap=dict(value=None,reason='not collected'))
    if mode!='memory':
        actual=row['core_percent']
        if abs(cpu-actual)>max(30,.5*max(cpu,actual)):raise ValueError('CPU plausibility tolerance exceeded')
        if mode=='idle' and max(cpu,actual)>30:raise ValueError('idle sample too busy')
        if mode.startswith('cpu_') and min(cpu,actual)<10:raise ValueError('CPU workload not measurable')
    return result


def scope_check(path):
    from qualify_macos_phase4 import validate_scope
    ok,reason=validate_scope(path,'environment')
    if not ok:raise ValueError(reason)
    s=load(path);lab=s.get('reserved_session',{});config=s.get('activity_monitor',{})
    if CASE not in s.get('reopened_deferred_case_ids',[]) or lab.get('disposable') is not True or lab.get('uid')!=os.getuid() or not lab.get('environment_id'):raise ValueError('explicit disposable same-UID environment required')
    if config!={'locale':'en_US','refresh_label':REFRESH,'filter':'Phase4Fixture'}:raise ValueError('supported English one-second configuration required')
    return s


def capture(root,scope,driver,fixture,phase):
    from check_macos_phase4_gate import current_source_inventory
    auth=scope_check(scope);probe=fixture.parent/'macos-driver-activity-monitor-probe'
    if phase not in ('before',*MODES,'finished'):raise ValueError('unknown checkpoint')
    if not root.exists():root.mkdir(mode=0o700)
    if root.is_symlink() or root.stat().st_uid!=os.getuid() or root.stat().st_mode&0o077:raise ValueError('private campaign required')
    manifest=dict(schema='macos.driver.activity_campaign',source_hashes=current_source_inventory(),scope_sha256=digest(scope),
        authorization_id=auth['authorization_id'],reserved_session=auth['reserved_session'],configuration=auth['activity_monitor'],host=platform.platform(),
        binaries={p.name:digest(p) for p in (driver,fixture,probe)})
    if (root/'manifest.json').exists():
        if load(root/'manifest.json')!=manifest:raise ValueError('scope/source/build/host changed')
    else:save(root/'manifest.json',manifest)
    sequence=('before',*MODES,'finished');previous=sequence[sequence.index(phase)-1]
    # Commit exclusive intent before creating scratch or rewriting ownership evidence.
    save(root/(phase+'.intent.json'),dict(phase=phase))
    if phase=='before':s=FixtureSession(driver,fixture,root,CASE)
    else:s=reconstruct(driver,fixture,root,load(root/(previous+'.json'))['session'],CASE)
    if not journal_clear(s.journal):raise CaseBlocked('unresolved journal retained')
    if phase=='before':
        s.launch();s.observe();entry=dict(phase=phase,session=state_of(s),run_id=s.run_id)
        save(root/'before.json',entry);return dict(status='prepared',pid=s.process.pid,next='operator configures Activity Monitor; then idle checkpoint')
    identity=load(root/'before.json')['session']['process']
    def metric(name,wrong=False):
        args=['process','--bundle-id',s.bundle,'--pid',str(identity['pid']),'--process-start-time-ns','0' if wrong else identity['start_time_ns']]
        start=time.monotonic_ns();r=subprocess.run([str(driver),*args],capture_output=True,text=True,env=s.environment,timeout=8);end=time.monotonic_ns()
        value=dict(args=args,started_ns=start,finished_ns=end,exit_code=r.returncode,response=json.loads(r.stdout))
        save(root/(name+'.json'),value);return value
    entry=dict(phase=phase)
    if phase in MODES:
        apps=RealAppSession.apps(s);monitors=[a for a in apps if a.get('bundle_id')==BUNDLE]
        if len(monitors)!=1:raise CaseBlocked('operator must open exactly one Activity Monitor')
        entry['monitor_identity']=monitors[0];entry['identity_before']=state_of(s)['process']
        instances={e['instance_id'] for e in s.events() if e['operation']=='instance'}
        if len(instances)!=1:raise CaseBlocked('fixture identity ambiguous')
        command=s.command('resource_'+phase,next(iter(instances)));entry['command_id']=command
        deadline=time.monotonic()+3;workers=2 if phase=='cpu_two' else 1
        while time.monotonic()<deadline:
            starts=[e for e in s.events() if e['operation']=='resource_started' and json.loads(e['value'])['command_id']==command]
            if len(starts)==workers:break
            time.sleep(.05)
        else:raise CaseBlocked('workload start evidence missing')
        time.sleep(2);entry['pairs']=[]
        for i in range(3):
            stem=f'{phase}-{i}';a=metric(stem+'-before')
            r=subprocess.run([str(probe),str(monitors[0]['pid'])],capture_output=True,text=True,check=True,timeout=8)
            witness=json.loads(r.stdout);save(root/(stem+'-ui.json'),witness)
            # Native public observation is also retained; the independent witness supplies checked menu/view state.
            observed=s.request('native.observe',dict(bundle_id=BUNDLE,pid=monitors[0]['pid'],include_values=True,max_nodes=1500,max_depth=24))['result']
            if observed.get('coverage',{}).get('verdict')!='unique':raise CaseBlocked('native Activity Monitor observation incomplete')
            time.sleep(1);b=metric(stem+'-after')
            pair=dict(before=a,after=b,probe=witness,observation_request=s.calls,observation=observed)
            comparison(pair,identity,phase);entry['pairs'].append(pair)
        entry['identity_after']=state_of(s)['process']
        current_monitors=[a for a in RealAppSession.apps(s) if a.get('bundle_id')==BUNDLE]
        if len(current_monitors)!=1:raise CaseBlocked('Activity Monitor identity lost')
        entry['monitor_identity_after']=current_monitors[0]
        deadline=time.monotonic()+24
        while time.monotonic()<deadline:
            ends=[e for e in s.events() if e['operation']=='resource_finished' and json.loads(e['value'])['command_id']==command]
            if len(ends)==workers:break
            time.sleep(.1)
        else:raise CaseBlocked('bounded workload completion not observed')
        entry['session']=state_of(s)
    else:
        entry['identity_refusal']=metric('identity-refusal',wrong=True)
        if entry['identity_refusal']['response'].get('result',{}).get('code')!='TARGET_LOST':raise CaseBlocked('changed generation not refused')
        shutil.copyfile(s.oracle,root/'activity-oracle.jsonl');(root/'activity-oracle.jsonl').chmod(0o600)
        entry['cleanup']=s.cleanup()
        if not entry['cleanup']['complete']:raise CaseBlocked('owned cleanup incomplete')
    save(root/(phase+'.json'),entry)
    for p in root.iterdir():
        if p.is_file() and not p.is_symlink():p.chmod(0o600)
    return dict(phase=phase,status='recorded')


def validate_campaign(root,scope_hash=None):
    from check_macos_phase4_gate import current_source_inventory
    if root.is_symlink() or root.stat().st_uid!=os.getuid() or root.stat().st_mode&0o077:raise ValueError('private campaign required')
    m=load(root/'manifest.json');before=load(root/'before.json');identity=before['session']['process']
    if m.get('schema')!='macos.driver.activity_campaign' or m.get('source_hashes')!=current_source_inventory() or m.get('host')!=platform.platform():raise ValueError('stale sources/host')
    if scope_hash is not None and m.get('scope_sha256')!=scope_hash:raise ValueError('scope differs')
    lab=m.get('reserved_session',{})
    if lab.get('disposable') is not True or lab.get('uid')!=os.getuid() or not lab.get('environment_id'):raise ValueError('reserved environment missing')
    if m.get('configuration')!={'locale':'en_US','refresh_label':REFRESH,'filter':'Phase4Fixture'}:raise ValueError('configuration differs')
    events=read_oracle(root/'activity-oracle.jsonl',before['run_id'],CASE);summaries={};monitor=None;monitor_launch=None;last_end=0
    for mode in MODES:
        entry=load(root/(mode+'.json'))
        if entry['phase']!=mode or any(not same_identity(entry[k],identity) for k in ('identity_before','identity_after')):raise ValueError('worker identity changed')
        current=entry['monitor_identity']
        if current.get('bundle_id')!=BUNDLE or not current.get('generation_token') or (monitor is not None and not same_identity(current,monitor)):raise ValueError('Activity Monitor restarted')
        monitor=current
        if not same_identity(current,entry['monitor_identity_after']):raise ValueError('Activity Monitor changed during samples')
        command=entry['command_id'];starts={};ends={}
        for e in events:
            if e['operation'] not in ('resource_started','resource_finished'):continue
            v=json.loads(e['value'])
            if v['command_id']!=command:continue
            if v['mode']!=mode or v['pid']!=identity['pid'] or v['workers']!=(2 if mode=='cpu_two' else 1) or v['allocation_bytes']!=(32*1024*1024 if mode=='memory' else 0):raise ValueError('workload differs')
            target=starts if e['operation']=='resource_started' else ends
            if v['worker'] in target:raise ValueError('duplicate workload event')
            target[v['worker']]=e
            if e['operation']=='resource_finished' and int(v['iterations'])<=0:raise ValueError('workload did not run')
        if set(starts)!=set(range(2 if mode=='cpu_two' else 1)) or set(ends)!=set(starts):raise ValueError('missing workload events')
        start=max(e['monotonic_ns'] for e in starts.values());end=min(e['monotonic_ns'] for e in ends.values())
        if start<=last_end or not 19e9<=end-start<=25e9:raise ValueError('workload duration/order differs')
        last_end=max(e['monotonic_ns'] for e in ends.values())
        if len(entry['pairs'])!=3:raise ValueError('three sample windows required')
        results=[];previous=start+2_000_000_000
        for i,pair in enumerate(entry['pairs']):
            if not previous<=pair['before']['started_ns']<pair['after']['finished_ns']<=end:raise ValueError('samples outside stable workload')
            previous=pair['after']['finished_ns']
            for side in ('before','after'):
                call=pair[side]
                if call!=load(root/f'{mode}-{i}-{side}.json') or call['exit_code']!=0 or call['args']!=['process','--bundle-id',identity['bundle_id'],'--pid',str(identity['pid']),'--process-start-time-ns',identity['start_time_ns']]:raise ValueError('raw process sample not bound')
            if pair['probe']!=load(root/f'{mode}-{i}-ui.json') or pair['probe']['pid']!=monitor['pid']:raise ValueError('UI witness not bound')
            if monitor_launch is not None and pair['probe']['launch_time']!=monitor_launch:raise ValueError('UI probe launch identity changed')
            monitor_launch=pair['probe']['launch_time']
            n=pair['observation_request'];req=load(root/f'driver-{n:03d}.request.json');res=load(root/f'driver-{n:03d}.stdout.json')['result']
            if req['operation']!='native.observe' or req['payload']['bundle_id']!=BUNDLE or req['payload']['pid']!=monitor['pid'] or res!=pair['observation'] or res.get('coverage',{}).get('verdict')!='unique':raise ValueError('native UI observation not bound')
            native_row(res,identity['pid'])
            results.append(comparison(pair,identity,mode))
        summaries[mode]=results
    finish=load(root/'finished.json');refusal=load(root/'identity-refusal.json')
    if finish['identity_refusal']!=refusal or refusal['response'].get('result',{}).get('code')!='TARGET_LOST' or refusal['args']!=['process','--bundle-id',identity['bundle_id'],'--pid',str(identity['pid']),'--process-start-time-ns','0']:raise ValueError('wrong-generation refusal missing')
    if finish.get('cleanup',{}).get('complete') is not True:raise ValueError('cleanup incomplete')
    return m,summaries


def import_case(campaign,output,scope_hash,driver,fixture):
    m,summary=validate_campaign(campaign,scope_hash)
    if m.get('binaries')!={p.name:digest(p) for p in (driver,fixture,fixture.parent/'macos-driver-activity-monitor-probe')}:raise ValueError('pinned build differs')
    target=output/CASE;shutil.copytree(campaign,target,symlinks=True);save(target/'comparison-summary.json',summary);artifacts=[]
    for p in target.rglob('*'):
        if p.is_symlink():raise ValueError('symlink evidence refused')
        if p.is_file():p.chmod(0o600);artifacts.append(dict(path=str(p.relative_to(output)),sha256=digest(p)))
    return dict(case_id=CASE,required=True,status='pass',reason='owned Activity Monitor comparison verified with distinct metric semantics',oracle_independent=True,artifacts=artifacts,
        variants=[dict(variant=v,status='pass',oracle_independent=True,artifact_paths=[str(Path(CASE)/'comparison-summary.json')]) for v in sorted(VARIANTS)])


def evidence_errors(case,report_path):
    if case.get('case_id')!=CASE:return []
    try:
        matches=[a for a in case.get('artifacts',[]) if Path(a.get('path','')).name=='manifest.json']
        if len(matches)!=1:raise ValueError('campaign manifest missing/ambiguous')
        root=(report_path.parent/matches[0]['path']).resolve().parent
        if not root.is_relative_to(report_path.parent.resolve()):raise ValueError('campaign escapes report')
        bound={(report_path.parent/a['path']).resolve() for a in case['artifacts']}
        if any(p.is_symlink() or (p.is_file() and p.resolve() not in bound) for p in root.rglob('*')):raise ValueError('unbound evidence')
        _,summary=validate_campaign(root)
        if load(root/'comparison-summary.json')!=summary:raise ValueError('derived summary differs')
    except (OSError,ValueError,KeyError,TypeError,OverflowError,AssertionError,CaseBlocked,OracleIncomplete) as e:return ['Activity Monitor qualification: '+str(e)]
    return []
