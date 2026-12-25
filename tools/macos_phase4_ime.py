"""Reserved manual IME lifecycle / unsupported unicode_text boundary qualification.

Never selects an input source or drives an IME. Operator work is recorded separately
from driver requests; passing this adapter does not enable composition automation.
"""
import json
import os
import platform
from pathlib import Path
import shutil
import time
import uuid
from macos_phase4_live import FixtureSession, CaseBlocked, OracleIncomplete, read_oracle
from macos_phase4_session import digest, save, load, reconstruct, state_of
from macos_phase4_finder import journal_clear
from macos_phase4_refusals import require_refused

CASE='A01-DEFER-ime_layout_composition'
VARIANTS={'ime_commit','ime_cancel','candidate_commit','dead_key_commit','unicode_selection','input_source_changed'}
MARKED={'ime_commit','ime_cancel','candidate_commit','dead_key_commit'}


def utf16_range(text, selection):
    if not isinstance(text,str) or len(text)>8192 or not isinstance(selection,dict):raise ValueError('invalid bounded text/range')
    start,length=selection.get('location'),selection.get('length')
    if type(start) is not int or type(length) is not int or start<0 or length<0:raise ValueError('invalid UTF-16 range')
    data=text.encode('utf-16-le')
    if (start+length)*2>len(data):raise ValueError('range outside text')
    data[:start*2].decode('utf-16-le');data[start*2:(start+length)*2].decode('utf-16-le');data[(start+length)*2:].decode('utf-16-le')


def scope_check(path):
    from qualify_macos_phase4 import validate_scope
    ok,why=validate_scope(path,'environment')
    if not ok:raise ValueError(why)
    s=load(path);lab=s.get('reserved_session',{});recipes=s.get('ime_recipes',{})
    if CASE not in s.get('reopened_deferred_case_ids',[]) or lab.get('disposable') is not True or lab.get('uid')!=os.getuid() or not lab.get('environment_id'):
        raise ValueError('explicit same-UID disposable IME environment required')
    if set(recipes)!=VARIANTS:raise ValueError('all six named IME recipes required')
    for name,r in recipes.items():
        if r.get('source') not in s.get('input_source_ids',[]) or r.get('final_source') not in s.get('input_source_ids',[]) or not r.get('operator_steps'):
            raise ValueError('declare exact sources and operator recipe')
        utf16_range(r['expected_text'],r['expected_selection'])
        if name=='unicode_selection' and not any(ord(c)>0xffff for c in r['expected_text']):raise ValueError('Unicode selection recipe requires a supplementary scalar')
    return s


def snapshots(s,instance):
    command=s.command('ime_snapshot',instance);deadline=time.monotonic()+3
    while time.monotonic()<deadline:
        matches=[e for e in s.events() if e['operation']=='composition' and json.loads(e['value']).get('command_id')==command]
        if len(matches)==1:return matches[0]
        time.sleep(.02)
    raise CaseBlocked('independent editor snapshot unavailable')


def state(event,require_focus=True):
    s=json.loads(event['value'])
    if event['control_id']!='fixture.text-view' or not isinstance(s.get('input_source'),str) or not s['input_source'] or (require_focus and s.get('focused') is not True):
        raise ValueError('exact focused editor/input source unproven')
    utf16_range(s['text'],s['selection'])
    if type(s.get('has_marked')) is not bool:raise ValueError('marked state unavailable')
    if s['has_marked']:
        utf16_range(s['text'],s['marked'])
        if s['marked']['length']==0:raise ValueError('empty marked range')
    elif s.get('marked') is not None:raise ValueError('inconsistent marked range')
    return s


def capture(root,scope,driver,fixture,variant,phase):
    from check_macos_phase4_gate import current_source_inventory
    auth=scope_check(scope)
    if variant not in VARIANTS or phase not in ('before','active','finished'):raise ValueError('invalid IME checkpoint')
    if not root.exists():root.mkdir(mode=0o700)
    if root.is_symlink() or root.stat().st_uid!=os.getuid() or root.stat().st_mode&0o077:raise ValueError('private campaign required')
    manifest=dict(schema='macos.driver.ime_campaign',source_hashes=current_source_inventory(),scope_sha256=digest(scope),
        authorization_id=auth['authorization_id'],reserved_session=auth['reserved_session'],recipes=auth['ime_recipes'],
        input_source_ids=auth['input_source_ids'],host=platform.platform(),binaries={p.name:digest(p) for p in (driver,fixture)},
        qualification_mode='manual_lifecycle_and_unsupported_route_refusal',composition_automation_supported=False)
    if (root/'manifest.json').exists():
        if load(root/'manifest.json')!=manifest:raise ValueError('scope/build/host/source changed')
    else:save(root/'manifest.json',manifest)
    directory=root/variant
    if phase=='before':
        directory.mkdir(mode=0o700);s=FixtureSession(driver,fixture,directory,CASE)
    else:s=reconstruct(driver,fixture,directory,load(directory/('before.json' if phase=='active' else 'active.json'))['session'],CASE)
    save(directory/(phase+'.intent.json'),dict(phase=phase))
    if not journal_clear(s.journal):raise CaseBlocked('unresolved journal retained; no further actions')
    if phase=='before':s.launch()
    observation=s.observe()
    instances={e['instance_id'] for e in s.events() if e['operation']=='instance'}
    if len(instances)!=1:raise CaseBlocked('ambiguous fixture instance')
    instance=next(iter(instances))
    # Operator must focus the owned text view; do not steal focus or synthesize composition.
    snap=snapshots(s,instance);current=state(snap,require_focus=phase!='before')
    if current['input_source'] not in auth['input_source_ids']:raise CaseBlocked('undeclared input source')
    entry=dict(phase=phase,snapshot=snap,observation=observation,observation_request=s.calls)
    if phase=='active':
        if current['input_source']!=auth['ime_recipes'][variant]['source']:raise CaseBlocked('wrong recipe input source')
        if variant in MARKED and not current['has_marked']:raise CaseBlocked('genuine active marked text required')
        node=s.node(observation,'fixture.text-view')
        payload=dict(kind='insert',ref=node['ref'],idempotency_key=str(uuid.uuid4()),timeout_ms=3000,
            delivery=dict(delivery='semantic_ax',allow_foreground=True),range_start=current['selection']['location'],range_length=current['selection']['length'],
            text=dict(mode='insert',mechanism='unicode_text',text='IME-QUALIFICATION-MUST-NOT-INSERT',expected_current=current['text']))
        result=s.request('native.action',payload,allow_error=True)['result'];entry.update(receipt=result,action_request=s.calls)
        require_refused(result)
        entry['after']=snapshots(s,instance)
        if state(entry['after'])!=dict(current,command_id=state(entry['after'])['command_id']):raise CaseBlocked('editor changed during refused action')
    if phase=='finished':
        recipe=auth['ime_recipes'][variant]
        if current['has_marked'] or current['text']!=recipe['expected_text'] or current['selection']!=recipe['expected_selection'] or current['input_source']!=recipe['final_source']:
            raise CaseBlocked('finished composition differs from declared recipe')
        shutil.copyfile(s.oracle,directory/'ime-oracle.jsonl');(directory/'ime-oracle.jsonl').chmod(0o600)
        entry['run_id']=s.run_id;entry['cleanup']=s.cleanup()
        if not entry['cleanup']['complete']:raise CaseBlocked('owned cleanup incomplete')
    else:entry['session']=state_of(s)
    save(directory/(phase+'.json'),entry)
    for p in directory.iterdir():
        if p.is_file() and not p.is_symlink():p.chmod(0o600)
    return dict(variant=variant,phase=phase,status='recorded')


def validate_variant(root,variant,recipe):
    stages={p:load(root/(p+'.json')) for p in ('before','active','finished')}
    b,a,f=[stages[p] for p in ('before','active','finished')]
    if any(e['phase']!=p for p,e in stages.items()):raise ValueError('wrong stage')
    events=read_oracle(root/'ime-oracle.jsonl',f['run_id'],CASE)
    def bind(event,require_focus=True):
        n=event['sequence']
        if type(n) is not int or not 1<=n<=len(events) or events[n-1]!=event:raise ValueError('snapshot not bound to independent oracle')
        return state(event,require_focus)
    before=bind(b['snapshot'],False)
    active,after,finished=[bind(e) for e in (a['snapshot'],a['after'],f['snapshot'])]
    if not b['snapshot']['sequence']<a['snapshot']['sequence']<a['after']['sequence']<f['snapshot']['sequence']:raise ValueError('misordered checkpoints')
    if len({e['instance_id'] for e in (b['snapshot'],a['snapshot'],a['after'],f['snapshot'])})!=1:raise ValueError('receiver replaced')
    if before['has_marked'] or finished['has_marked']:raise ValueError('composition not bounded by clear states')
    if active['input_source']!=recipe['source'] or finished['input_source']!=recipe['final_source']:raise ValueError('wrong source')
    if finished['text']!=recipe['expected_text'] or finished['selection']!=recipe['expected_selection']:raise ValueError('final model/UTF-16 selection mismatch')
    if dict(active,command_id='')!=dict(after,command_id=''):raise ValueError('refusal changed editor state')
    between=events[a['snapshot']['sequence']:a['after']['sequence']-1]
    if any(e['operation'] in {'input_event','model_text_changed','text_selection','composition'} for e in between):
        raise ValueError('editor/input activity occurred during refusal window')

    require_refused(a['receipt'])
    if a['receipt'].get('outcome')!='refused' or a['receipt'].get('error_code')!='INVALID_REQUEST':raise ValueError('unsupported route must explicitly refuse')
    trace=[json.loads(e['value']) for e in events if e['operation']=='composition' and b['snapshot']['sequence']<e['sequence']<f['snapshot']['sequence']]
    if variant in MARKED:
        if not active['has_marked'] or not any(e['event']=='marked' for e in trace):raise ValueError('no actual marked-text callback')
        if variant=='ime_cancel':
            if finished['text']!=before['text'] or not any(e['event']=='cancelOperation:' for e in trace):raise ValueError('cancel was not observed/preserved')
        elif not any(e['event']=='insert' and not e['has_marked'] for e in trace):raise ValueError('no real commit callback')
    if variant=='candidate_commit' and len({e['text'] for e in trace if e['event']=='marked'})<2:raise ValueError('candidate revision not observed')
    if variant=='input_source_changed' and before['input_source']==active['input_source']:raise ValueError('source transition not exercised')
    if variant=='unicode_selection':
        if not any(ord(c)>0xffff for c in active['text']) or active['selection']['length']==0:raise ValueError('supplementary-scalar selection not exercised')
    if f.get('cleanup',{}).get('complete') is not True:raise ValueError('cleanup incomplete')
    for entry in stages.values():
        n=entry['observation_request'];req=load(root/f'driver-{n:03d}.request.json');res=load(root/f'driver-{n:03d}.stdout.json')['result']
        if req['operation']!='native.observe' or res!=entry['observation'] or res.get('coverage',{}).get('verdict')!='unique':raise ValueError('complete observation not bound')
    n=a['action_request'];req=load(root/f'driver-{n:03d}.request.json');res=load(root/f'driver-{n:03d}.stdout.json')['result'];p=req['payload']
    nodes=[n for n in a['observation']['nodes'] if n.get('ref')==p.get('ref')]
    from macos_phase4_live import attribute
    if len(nodes)!=1 or attribute(nodes[0],'AXIdentifier')!={'type':'string','value':'fixture.text-view'}:raise ValueError('action receiver not bound')
    if req['operation']!='native.action' or res!=a['receipt'] or p.get('kind')!='insert' or p.get('text')!=dict(mode='insert',mechanism='unicode_text',text='IME-QUALIFICATION-MUST-NOT-INSERT',expected_current=active['text']) or p.get('range_start')!=active['selection']['location'] or p.get('range_length')!=active['selection']['length'] or p.get('delivery')!=dict(delivery='semantic_ax',allow_foreground=True):raise ValueError('exact unsupported-route request not bound')


def validate_campaign(root,scope_hash=None):
    from check_macos_phase4_gate import current_source_inventory
    if root.is_symlink() or root.stat().st_uid!=os.getuid() or root.stat().st_mode&0o077:raise ValueError('private owned campaign required')
    m=load(root/'manifest.json')
    if m.get('schema')!='macos.driver.ime_campaign' or m.get('source_hashes')!=current_source_inventory() or m.get('host')!=platform.platform():raise ValueError('stale campaign sources/host')
    if scope_hash is not None and m.get('scope_sha256')!=scope_hash:raise ValueError('scope mismatch')
    lab=m.get('reserved_session',{})
    if lab.get('disposable') is not True or lab.get('uid')!=os.getuid() or not lab.get('environment_id'):raise ValueError('reserved environment missing')
    if m.get('composition_automation_supported') is not False or m.get('qualification_mode')!='manual_lifecycle_and_unsupported_route_refusal':raise ValueError('unsupported capability claim')
    if set(m.get('recipes',{}))!=VARIANTS:raise ValueError('incomplete recipes')
    for v in sorted(VARIANTS):
        r=m['recipes'][v];utf16_range(r['expected_text'],r['expected_selection'])
        if r['source'] not in m['input_source_ids'] or r['final_source'] not in m['input_source_ids']:raise ValueError('undeclared source')
        validate_variant(root/v,v,r)
    return m


def import_case(campaign,output,scope_hash,driver,fixture):
    m=validate_campaign(campaign,scope_hash)
    if m.get('binaries')!={p.name:digest(p) for p in (driver,fixture)}:raise ValueError('pinned binaries differ')
    target=output/CASE;shutil.copytree(campaign,target,symlinks=True);artifacts=[]
    for p in target.rglob('*'):
        if p.is_symlink():raise ValueError('symlink evidence refused')
        if p.is_file():p.chmod(0o600);artifacts.append(dict(path=str(p.relative_to(output)),sha256=digest(p)))
    return dict(case_id=CASE,required=True,status='pass',reason='manual IME lifecycle and unsupported-route refusal verified; composition automation unsupported',oracle_independent=True,artifacts=artifacts,
        variants=[dict(variant=v,status='pass',oracle_independent=True,artifact_paths=[str(Path(CASE)/v/'finished.json')]) for v in sorted(VARIANTS)])


def evidence_errors(case,report_path):
    if case.get('case_id')!=CASE:return []
    try:
        matches=[a for a in case.get('artifacts',[]) if Path(a.get('path','')).name=='manifest.json']
        if len(matches)!=1:raise ValueError('missing/ambiguous campaign')
        root=(report_path.parent/matches[0]['path']).resolve().parent
        if not root.is_relative_to(report_path.parent.resolve()):raise ValueError('campaign escapes report')
        bound={(report_path.parent/a['path']).resolve() for a in case['artifacts']}
        if any(p.is_symlink() or (p.is_file() and p.resolve() not in bound) for p in root.rglob('*')):raise ValueError('unbound evidence')
        validate_campaign(root)
    except (OSError,ValueError,KeyError,TypeError,AssertionError,CaseBlocked,OracleIncomplete) as e:return ['IME qualification: '+str(e)]
    return []
