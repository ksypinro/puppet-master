"""Reserved T07 lab collector/reducer. External operators control transitions.

This module never resets TCC, locks, logs out, sleeps, changes accounts, or clears
recovery fences. Checkpoints survive collector termination and require real evidence.
"""
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import threading
import time
from macos_phase4_live import FixtureSession,CaseBlocked
from macos_phase4_apps import RealAppSession,OwnedAppProcess
from macos_phase4_finder import journal_clear
from macos_phase4_refusals import require_refused

CASE='A01-REAL-real_session_permissions_transitions'
VARIANTS={'missing_accessibility','revoked_accessibility','lock_unlock','sleep_wake','logout_login'}
DENIAL={'PERMISSION_REQUIRED','SESSION_NOT_READY','OBSERVATION_UNAVAILABLE'}


def digest(path):return hashlib.sha256(path.read_bytes()).hexdigest()
def save(path,value):
    with path.open('x',encoding='utf-8') as f:os.chmod(path,0o600);json.dump(value,f,indent=2);f.write('\n')
def private(path):return path.is_file() and not path.is_symlink() and path.stat().st_uid==os.getuid() and path.stat().st_mode&0o077==0


def load(path):
    if not private(path) or path.stat().st_size>16*1024*1024:raise ValueError('lab artifact is not private/bounded: '+str(path))
    return json.loads(path.read_text())


def ready(sample):return sample.get('on_console') is True and sample.get('login_done') is True and sample.get('locked') is False and sample.get('security_session',-1)>=0


def scope_check(scope):
    from qualify_macos_phase4 import validate_scope
    ok,reason=validate_scope(scope,'environment')
    if not ok:raise ValueError(reason)
    s=load(scope);lab=s.get('reserved_session',{})
    if CASE not in s.get('reopened_deferred_case_ids',[]) or lab.get('disposable') is not True or lab.get('uid')!=os.getuid() or not isinstance(lab.get('environment_id'),str) or not lab['environment_id']:
        raise ValueError('explicit reserved disposable account/VM scope for this UID is required')
    return s


def reconstruct(driver,fixture,directory,state,case_id=CASE):
    s=FixtureSession.__new__(FixtureSession)
    s.driver=driver;s.fixture=fixture;s.case_dir=directory;s.case_id=case_id;s.run_id=state['run_id'];s.bundle=state['bundle']
    s.scratch=Path(state['scratch']);s.oracle=s.scratch/'oracle.jsonl';s.command_dir=s.scratch/'fixture-commands'
    s.journal=Path(state['journal'])
    for name,path in (('scratch',s.scratch),('journal',s.journal)):
        if not path.is_dir() or path.is_symlink() or path.stat().st_uid!=os.getuid() or path.stat().st_mode&0o077:
            raise ValueError('owned retained '+name+' identity unavailable')
    original=load(directory/'owned-resources.json')
    if original['scratch']!=str(s.scratch) or original['journal']!=str(s.journal) or original['run_id']!=s.run_id:raise ValueError('scratch manifest differs')
    from macos_phase4_live import driver_environment
    s.environment=driver_environment(s.journal);s.calls=state['calls'];s.calls_lock=threading.Lock()
    s.service_started=state['service_started'];s.owned_files=[];s.variants=[]
    s.apps=lambda:RealAppSession.apps(s)
    s.process=OwnedAppProcess(s,state['process']) if state.get('process') else None
    return s


def state_of(s):
    identity=None
    if s.process is not None:
        apps=RealAppSession.apps(s)
        matches=[a for a in apps if a['pid']==s.process.pid and a.get('bundle_id')==s.bundle and a.get('generation_token')]
        if len(matches)==1:identity=matches[0]
        elif isinstance(s.process,OwnedAppProcess):identity=s.process.identity
        else:raise CaseBlocked('owned fixture process identity missing')
    return dict(run_id=s.run_id,bundle=s.bundle,scratch=str(s.scratch),journal=str(s.journal),calls=s.calls,service_started=s.service_started,process=identity)


def prepare_relaunch(s):
    """Preserve the exited fixture bundle/logs before the normal exclusive launch."""
    if s.process is None or s.process.poll() is None:
        raise CaseBlocked('original fixture exit is not confirmed')
    app=s.scratch/'Phase4Fixture.app'
    if not app.is_dir() or app.is_symlink():raise CaseBlocked('original owned fixture bundle missing')
    previous=s.scratch/'Phase4Fixture-before-logout.app'
    if previous.exists():raise CaseBlocked('fixture relaunch already attempted')
    app.rename(previous)
    for name in ('fixture.stdout','fixture.stderr'):
        original=s.case_dir/name
        if original.exists():original.rename(s.case_dir/('before-logout-'+name))


def capture(campaign,scope,driver,fixture,variant,phase):
    """One explicitly invoked stage; no transition is caused by this function."""
    from check_macos_phase4_gate import current_source_inventory
    authorization=scope_check(scope)
    if variant not in VARIANTS or phase not in ('before','blocked','restored'):raise ValueError('unknown lab stage')
    probe=fixture.parent/'macos-driver-session-probe'
    if any(not p.is_file() or p.is_symlink() for p in (driver,fixture,probe)):raise ValueError('pinned source-built binaries required')
    if not campaign.exists():campaign.mkdir(mode=0o700)
    if campaign.is_symlink() or campaign.stat().st_uid!=os.getuid() or campaign.stat().st_mode&0o077:raise ValueError('campaign must be a private owned directory')
    manifest=dict(schema='macos.driver.session_campaign',source_hashes=current_source_inventory(),scope_sha256=digest(scope),
        authorization_id=authorization['authorization_id'],reserved_session=authorization['reserved_session'],
        binaries={p.name:digest(p) for p in (driver,fixture,probe)})
    if (campaign/'manifest.json').exists():
        if load(campaign/'manifest.json')!=manifest:raise ValueError('scope/source/build identity changed across checkpoints')
    else:save(campaign/'manifest.json',manifest)
    directory=campaign/variant
    if phase=='before':
        directory.mkdir(mode=0o700);s=FixtureSession(driver,fixture,directory,CASE)
    else:
        previous='blocked' if variant in ('revoked_accessibility','lock_unlock') and phase=='restored' else 'before'
        checkpoint=load(directory/(previous+'.json'))
        s=reconstruct(driver,fixture,directory,checkpoint['session'])
    if (directory/(phase+'.json')).exists():raise ValueError('stage is already recorded; never replay it')
    # Record intent first: a killed/failed invocation cannot be silently repeated.
    save(directory/(phase+'.intent.json'),dict(phase=phase,started=time.time()))
    if not journal_clear(s.journal):raise CaseBlocked('unresolved owned journal; preserve campaign without mutation')
    sample=json.loads(subprocess.run([str(probe)],capture_output=True,text=True,check=True,timeout=8).stdout)
    doctor=json.loads(subprocess.run([str(driver),'doctor'],capture_output=True,text=True,check=True,timeout=8,env=s.environment).stdout)
    trusted=doctor['result']['accessibility_trusted']
    data=dict(phase=phase,sample=sample,doctor=doctor,requests=[],started=time.time())
    def request(operation,payload):
        result=s.request(operation,payload,allow_error=True);data['requests'].append(s.calls);return result.get('result',{})
    def observe():
        s.service_started=True
        return request('native.observe',dict(bundle_id=s.bundle,**({'pid':s.process.pid} if s.process else {}),include_values=True,max_nodes=1500,max_depth=24))
    def launch():
        if s.command_dir.exists():s.command_dir.rmdir() # Only an empty owned command directory is reusable.
        s.launch()
    if phase=='before':
        if variant=='missing_accessibility':
            if trusted is not False:raise CaseBlocked('missing-permission variant requires actual driver AX denial')
            data['observation']=observe()
        else:
            if trusted is not True or not ready(sample):raise CaseBlocked('baseline is not explicitly ready')
            launch();o=observe()
            if o.get('coverage',{}).get('verdict')!='unique':raise CaseBlocked('baseline observation incomplete')
            data['old_node']=s.node(o,'fixture.apply');data['observation']=o
        if variant in ('lock_unlock','sleep_wake','logout_login'):
            stream=(directory/'session-watch.jsonl').open('xb');os.chmod(directory/'session-watch.jsonl',0o600)
            err=(directory/'session-watch.stderr').open('xb');os.chmod(directory/'session-watch.stderr',0o600)
            subprocess.Popen([str(probe),'--watch',str(directory/'watch.stop')],stdout=stream,stderr=err,start_new_session=True)
            stream.close();err.close()
            deadline=time.monotonic()+3
            while time.monotonic()<deadline:
                lines=(directory/'session-watch.jsonl').read_text().splitlines()
                try:
                    if lines and json.loads(lines[0]).get('event')=='start':break
                except json.JSONDecodeError:pass
                time.sleep(.02)
            else:raise CaseBlocked('independent watcher did not start before transition checkpoint')
    elif phase=='blocked':
        if variant not in ('revoked_accessibility','lock_unlock'):raise ValueError('this transition has no callable blocked stage')
        if variant=='revoked_accessibility' and trusted is not False:raise CaseBlocked('driver AX was not revoked')
        if variant=='lock_unlock' and sample.get('locked') is not True:raise CaseBlocked('session is not independently locked')
        data['observation']=observe()
        old=load(directory/'before.json')['old_node']
        data['stale']=request('native.action',dict(kind='press',ref=old['ref'],idempotency_key=__import__('uuid').uuid4().hex,timeout_ms=1000,delivery=dict(delivery='semantic_ax',allow_foreground=False)))
        require_refused(data['stale'])
        # Reachable cancellation is tested against the terminal refused action only;
        # held-input/control-loss cleanup remains mandatory paired offline evidence.
        action=data['stale'].get('action_id')
        if not action:raise CaseBlocked('refused action lacks durable action identity')
        start=time.monotonic();data['cancel']=request('native.action.cancel',dict(action_id=action));data['cancel_seconds']=time.monotonic()-start
    else:
        if trusted is not True or not ready(sample):raise CaseBlocked('restored session readiness not affirmative')
        baseline=load(directory/'before.json')
        if variant!='missing_accessibility':
            old=baseline['old_node'];data['stale']=request('native.action',dict(kind='press',ref=old['ref'],idempotency_key=__import__('uuid').uuid4().hex,timeout_ms=1000,delivery=dict(delivery='semantic_ax',allow_foreground=False)))
            require_refused(data['stale'])
        if variant in ('missing_accessibility','logout_login'):
            if s.process is not None and s.process.poll() is None:raise CaseBlocked('logout did not terminate original owned fixture')
            if variant=='logout_login':
                prepare_relaunch(s)
            if variant=='logout_login' and s.oracle.exists():
                s.oracle.rename(directory/'before-logout-oracle.jsonl');os.chmod(directory/'before-logout-oracle.jsonl',0o600)
            launch()
        o=observe()
        if o.get('coverage',{}).get('verdict')!='unique':raise CaseBlocked('fresh restored observation incomplete')
        data['observation']=o;data['fresh_node']=s.node(o,'fixture.apply')
        if variant!='missing_accessibility' and data['fresh_node']['ref']['window_token']==baseline['old_node']['ref']['window_token']:
            raise AssertionError('session gap did not invalidate window authority')
        events=s.events();data['oracle_run_id']=s.run_id
        if any(e['operation']=='apply' for e in events):raise AssertionError('stale session action affected fixture')
        shutil.copyfile(s.oracle,directory/'transition-oracle.jsonl');os.chmod(directory/'transition-oracle.jsonl',0o600)
        if variant in ('lock_unlock','sleep_wake','logout_login'):
            save(directory/'watch.stop',{})
            deadline=time.monotonic()+3
            while variant!='logout_login' and time.monotonic()<deadline:
                lines=(directory/'session-watch.jsonl').read_text().splitlines()
                if lines and json.loads(lines[-1]).get('event')=='stopped':break
                time.sleep(.1)
        data['cleanup']=s.cleanup()
        if not data['cleanup']['complete']:raise CaseBlocked('owned cleanup incomplete; retain campaign')
    data['session']=state_of(s) if phase!='restored' else dict(run_id=s.run_id,bundle=s.bundle,calls=s.calls)
    data['finished']=time.time();save(directory/(phase+'.json'),data)
    for p in directory.iterdir():
        if p.is_file() and not p.is_symlink():p.chmod(0o600)
    return dict(variant=variant,phase=phase,status='recorded',next='external operator transition / next checkpoint' if phase!='restored' else 'validate and import full campaign')


def validate_variant(root,variant):
    before=load(root/'before.json');restored=load(root/'restored.json')
    if before['phase']!='before' or restored['phase']!='restored' or before['finished']>restored['started']:raise ValueError('invalid checkpoint order')
    a,b=before['sample'],restored['sample']
    for s in (a,b):
        if s.get('schema')!='macos.driver.session_probe' or s.get('uid')!=os.getuid() or s.get('security_session',-1)<0:raise ValueError('independent session identity missing')
    if b.get('uptime',-1)<a.get('uptime',0):raise ValueError('reboot cannot substitute for a session transition')
    if not ready(b) or restored['doctor']['result']['accessibility_trusted'] is not True:raise ValueError('restored readiness unproven')
    def denied(o):
        if o.get('code',o.get('error_code')) not in DENIAL or o.get('nodes'):raise ValueError('missing explicit readiness denial')
    if variant=='missing_accessibility':
        if before['doctor']['result']['accessibility_trusted'] is not False:raise ValueError('missing AX not exercised')
        denied(before['observation'])
    else:
        if not ready(a) or before['doctor']['result']['accessibility_trusted'] is not True:raise ValueError('baseline readiness missing')
        require_refused(restored['stale'])
        if restored['stale'].get('outcome')!='refused' or restored['stale'].get('error_code')!='STALE_REFERENCE':raise ValueError('restored stale action not refused')
        if variant!='logout_login' and 'Permission/session gap' not in restored['stale'].get('message',''):raise ValueError('refusal lacks causal session-gap evidence; TTL expiry alone cannot pass')
        if before['old_node']['ref']['window_token']==restored['fresh_node']['ref']['window_token']:raise ValueError('old authority retained')
    if variant in ('revoked_accessibility','lock_unlock'):
        blocked=load(root/'blocked.json')
        if not before['finished']<=blocked['started']<=blocked['finished']<=restored['started']:raise ValueError('blocked stage misordered')
        denied(blocked['observation']);require_refused(blocked['stale'])
        if variant=='revoked_accessibility' and blocked['doctor']['result']['accessibility_trusted'] is not False:raise ValueError('revocation unproven')
        if variant=='lock_unlock' and blocked['sample'].get('locked') is not True:raise ValueError('locked state unproven')
        if not 0<=blocked.get('cancel_seconds',999)<=.250 or blocked['cancel'].get('code')!='CANCEL_NOT_APPLICABLE':raise ValueError('bounded terminal cancellation response missing')
    if variant in ('lock_unlock','sleep_wake','logout_login'):
        p=root/'session-watch.jsonl'
        if not private(p) or p.stat().st_size>16*1024*1024:raise ValueError('session gap log missing/oversized')
        stream=[json.loads(line) for line in p.read_text().splitlines()]
        if not stream or any(x.get('schema')!='macos.driver.session_probe' or x.get('instance')!=stream[0]['instance'] or x.get('sequence')!=i+1 or x.get('uid')!=a['uid'] or x.get('security_session')!=a['security_session'] for i,x in enumerate(stream)):raise ValueError('session gap log incomplete or mixed')
        names=[x['event'] for x in stream]
        pair={'lock_unlock':('locked','unlocked'),'sleep_wake':('will_sleep','did_wake'),'logout_login':('will_logout_or_poweroff',None)}[variant]
        if pair[0] not in names or (pair[1] is not None and (pair[1] not in names or names.index(pair[1])<=names.index(pair[0]))):raise ValueError('independent transition events missing')
        if stream[0].get('time',float('inf'))>before['finished'] or any(x.get('time',0)<before['started'] or x.get('time',float('inf'))>restored['finished'] for x in stream):raise ValueError('watcher timestamps fall outside campaign')
        if names[0]!='start' or 'expired' in names or (variant!='logout_login' and names[-1]!='stopped'):raise ValueError('watcher coverage incomplete')
        if variant=='logout_login' and a['security_session']==b['security_session']:raise ValueError('logout/login session identity did not change')
        if variant!='logout_login' and a['security_session']!=b['security_session']:raise ValueError('unexpected session replacement')
    if restored['observation'].get('coverage',{}).get('verdict')!='unique' or restored.get('cleanup',{}).get('complete') is not True:raise ValueError('fresh observation/cleanup missing')
    from macos_phase4_live import read_oracle
    events=read_oracle(root/'transition-oracle.jsonl',restored['oracle_run_id'],CASE)
    if variant=='logout_login':events+=read_oracle(root/'before-logout-oracle.jsonl',restored['oracle_run_id'],CASE)
    if any(e['operation']=='apply' for e in events):raise ValueError('stale action committed a target effect')
    # Bind collected requests and responses, including exact old references.
    for phase in ('before','blocked','restored'):
        if not (root/(phase+'.json')).exists():continue
        entry=load(root/(phase+'.json'));results=[]
        for n in entry['requests']:
            req=load(root/f'driver-{n:03d}.request.json');res=load(root/f'driver-{n:03d}.stdout.json')['result'];results.append((req,res))
            if req['operation']=='native.action':
                if req['payload']['kind']!='press' or req['payload']['ref']!=before['old_node']['ref']:raise ValueError('unexpected mutation during transition')
                require_refused(res)
        if not any(q['operation']=='native.observe' and r==entry['observation'] for q,r in results):raise ValueError('observation not bound to driver response')
        if 'stale' in entry and not any(q['operation']=='native.action' and r==entry['stale'] for q,r in results):raise ValueError('stale receipt not bound')
        if 'cancel' in entry and not any(q['operation']=='native.action.cancel' and q['payload']['action_id']==entry['stale']['action_id'] and r==entry['cancel'] for q,r in results):raise ValueError('cancel response not bound')


def validate_campaign(root,scope_sha256=None):
    from check_macos_phase4_gate import current_source_inventory
    if root.is_symlink() or root.stat().st_uid!=os.getuid() or root.stat().st_mode&0o077:raise ValueError('campaign directory is not private')
    m=load(root/'manifest.json')
    if m.get('schema')!='macos.driver.session_campaign' or m.get('source_hashes')!=current_source_inventory():raise ValueError('session campaign sources stale')
    if scope_sha256 is not None and m.get('scope_sha256')!=scope_sha256:raise ValueError('campaign scope differs')
    lab=m.get('reserved_session',{})
    if lab.get('disposable') is not True or lab.get('uid')!=os.getuid() or not lab.get('environment_id'):raise ValueError('reserved environment identity missing')
    for variant in sorted(VARIANTS):validate_variant(root/variant,variant)
    return m


def import_case(campaign,output,scope_sha256,driver,fixture):
    m=validate_campaign(campaign,scope_sha256)
    if m.get('binaries')!={p.name:digest(p) for p in (driver,fixture,fixture.parent/'macos-driver-session-probe')}:raise ValueError('campaign build differs from pinned binaries')
    destination=output/CASE;shutil.copytree(campaign,destination,symlinks=True)
    artifacts=[]
    for p in destination.rglob('*'):
        if p.is_symlink():raise ValueError('campaign contains symlink')
        if p.is_file():p.chmod(0o600);artifacts.append(dict(path=str(p.relative_to(output)),sha256=digest(p)))
    return dict(case_id=CASE,required=True,status='pass',reason='reserved transition campaign verified',oracle_independent=True,artifacts=artifacts,
        variants=[dict(variant=v,status='pass',oracle_independent=True,artifact_paths=[str(Path(CASE)/v/'restored.json')]) for v in sorted(VARIANTS)])


def evidence_errors(case,report_path):
    if case.get('case_id')!=CASE:return []
    try:
        matches=[a for a in case.get('artifacts',[]) if Path(a.get('path','')).name=='manifest.json']
        if len(matches)!=1:raise ValueError('campaign manifest missing/ambiguous')
        root=(report_path.parent/matches[0]['path']).resolve().parent
        if not root.is_relative_to(report_path.parent.resolve()):raise ValueError('campaign escapes report')
        # Every file used by the reducer must be in the outer integrity-bound inventory.
        bound={(report_path.parent/a['path']).resolve() for a in case['artifacts']}
        if any(p.is_symlink() or (p.is_file() and p.resolve() not in bound) for p in root.rglob('*')):raise ValueError('unbound campaign evidence')
        validate_campaign(root)
    except (OSError,ValueError,KeyError,IndexError,TypeError,AttributeError,AssertionError,CaseBlocked) as e:return ['Session transition qualification: '+str(e)]
    return []
