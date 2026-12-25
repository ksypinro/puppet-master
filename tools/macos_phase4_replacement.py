"""Real-app replacement qualification, using an isolated TextEdit process.

Seed files are setup only. All open/close/stale/fresh actions use the driver.
No deterministic target pointer reuse, process restart or fixture result is claimed.
"""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import time
import uuid
from macos_phase4_live import CaseBlocked
from macos_phase4_positive import wait_until
from macos_phase4_refusals import require_refused
from macos_phase4_textedit import unique, value, document_path, verify_file

CASE='A01-REAL-replacement_races_real_apps'
TEXT='Owned replacement seed — 😀 e\u0301\nSame content in both documents.\n'
ATTEMPT='STALE ACTION MUST NOT WRITE'
VARIANTS={'same_label_window_replaced','same_document_identifier_reused','stale_after_refresh','fresh_reference_press'}
IDENTITY=('producer_id','session_epoch','worker_epoch','process_generation')


def editor(observation):
    return unique(observation['nodes'],lambda n:n.get('role')=='AXTextArea' and value(n,'AXIdentifier')=='First Text View','standard editor')


def close_button(observation):
    return unique(observation['nodes'],lambda n:n.get('role')=='AXButton' and value(n,'AXSubrole')=='AXCloseButton' and 'AXPress' in n.get('actions',[]),'window close button')


def document(observation,path):
    w=unique(observation['windows'],lambda w:w.get('document') and document_path(w['document'])==path,'owned document URL')
    values=[n.get('AXValue') for n in w['nodes'] if n.get('role')=='AXTextArea' and n.get('AXIdentifier')=='First Text View']
    if values!=[TEXT] or w.get('edited') is not False:raise AssertionError('independent replacement document content/dirty state differs')
    return w


def absent(observation,path):
    return not any(w.get('document') and document_path(w['document'])==path for w in observation['windows'])


def preserved(before,after):
    def windows(o):return [{k:v for k,v in w.items() if k!='focused'} for w in o['windows']]
    if before['pid']!=after['pid'] or before['launch_time']!=after['launch_time'] or windows(before)!=windows(after):
        raise AssertionError('pre-existing TextEdit windows changed')


def check_refs(old,new):
    a,b=editor(old),editor(new)
    for left,right in ((a['ref'],b['ref']),(close_button(old)['ref'],close_button(new)['ref'])):
        if any(left[k]!=right[k] for k in IDENTITY):raise AssertionError('replacement crossed driver/process generation')
        if left['window_token']==right['window_token'] or left['element_token']==right['element_token']:
            raise AssertionError('replacement reused stale window/control authority')
    if a['ref']['window_token']!=close_button(old)['ref']['window_token'] or b['ref']['window_token']!=close_button(new)['ref']['window_token']:
        raise AssertionError('controls are not bound to their respective document window')


class ReplacementRecipe:
    def __init__(self,session):
        self.s=session;self.probe=session.fixture.parent/'macos-driver-textedit-probe'
        if not self.probe.is_file() or self.probe.is_symlink():raise CaseBlocked('source-built TextEdit probe missing')
        self.digest=hashlib.sha256(self.probe.read_bytes()).hexdigest();self.probes=[];self.trace=[];self.allowed=set();self.launch_time=None
    def oracle(self,pid=None,inventory=False):
        s=self.s;external=pid is not None;pid=pid or s.process.pid
        if hashlib.sha256(self.probe.read_bytes()).hexdigest()!=self.digest:raise CaseBlocked('probe executable changed')
        if not external and not any(a['pid']==s.process.pid and a.get('generation_token')==s.process.identity['generation_token'] for a in s.apps()):
            raise CaseBlocked('owned TextEdit process generation changed')
        command=[str(self.probe),str(pid)]+(['--inventory-only'] if inventory or external else [])
        o=json.loads(subprocess.run(command,capture_output=True,text=True,check=True,timeout=6).stdout)
        if o.get('schema')!='macos.driver.textedit_oracle' or o.get('pid')!=pid or o.get('complete') is not True or o.get('launch_time',0)<=0:
            raise CaseBlocked('replacement oracle incomplete')
        name=f'replacement-probe-{len(self.probes):03d}.json'
        (s.case_dir/name).write_text(json.dumps(dict(executable_sha256=self.digest,after_request=s.calls,observation=o))+'\n');self.probes.append(name)
        if not external:
            if self.launch_time is None:self.launch_time=o['launch_time']
            if o['launch_time']!=self.launch_time:raise CaseBlocked('owned process restarted')
            for w in o['windows']:
                if w.get('document') and document_path(w['document']) not in self.allowed:
                    s.preserve_owned_app=True;raise CaseBlocked('unexpected/restored document; preserve owned app')
                if not w.get('document') and any(n.get('character_count')!=0 for n in w['nodes'] if n.get('role')=='AXTextArea'):
                    s.preserve_owned_app=True;raise CaseBlocked('unexpected unsaved content; preserve owned app')
        return name,o
    def observe(self,path=None):
        _,o=self.oracle()
        w=document(o,path) if path is not None else unique(o['windows'],lambda w:w.get('focused') is True,'focused owned window')
        if len([x for x in o['windows'] if x['title']==w['title']])!=1:raise CaseBlocked('ambiguous owned title')
        self.s.window_title=w['title'];result=self.s.observe()
        if result.get('selected_window') is not True:raise CaseBlocked('window not selected')
        return result,self.s.calls
    def act(self,node,kind,stale=False,**fields):
        started=time.monotonic_ns()
        if stale and started>=node['ref']['expires_at_monotonic_ns']:raise CaseBlocked('old reference expired before replacement check')
        receipt=self.s.action(node,kind,**fields);ended=time.monotonic_ns()
        entry=dict(request_number=self.s.calls,ref=node['ref'],kind=kind,fields=fields,receipt=receipt,stale=stale,started_ns=started,ended_ns=ended)
        self.trace.append(entry)
        if stale:
            require_refused(receipt)
            if receipt.get('outcome')!='refused' or receipt.get('error_code')!='STALE_REFERENCE' or ended>=node['ref']['expires_at_monotonic_ns']:
                raise AssertionError('replacement did not prove stale-reference refusal before expiry')
        elif receipt.get('dispatch')!='dispatched' or receipt.get('outcome')!='completed' or receipt.get('emitted_units',0)<1 or receipt.get('cleanup') not in ('complete','not_required'):
            raise AssertionError('replacement action incomplete/uncertain; no retry')
        return len(self.trace)-1
    def key(self,key,mods=()):
        o,_=self.observe();node=unique(o['nodes'],lambda n:value(n,'AXFocused') is True,'focused receiver')
        return self.act(node,'hotkey' if mods else 'key',key=key,**({'modifiers':list(mods)} if mods else {}))
    def open(self,path):
        if path not in self.allowed:raise CaseBlocked('open outside owned seeds')
        self.key('physical:31',('command',))
        self.key('physical:5',('command','shift'))
        o,_=self.observe();field=unique(o['nodes'],lambda n:n.get('role')=='AXTextField' and value(n,'AXFocused') is True,'Go to Folder field')
        draft=value(field,'AXValue')
        if not isinstance(draft,str):raise CaseBlocked('path draft unavailable')
        self.act(field,'replace',text=dict(mode='replace',mechanism='accessibility_value',text=str(path),expected_current=draft))
        self.key('return');o,_=self.observe()
        button=unique(o['nodes'],lambda n:n.get('role')=='AXButton' and value(n,'AXTitle')=='Open','Open button')
        self.act(button,'press')
        def opened():
            name,inv=self.oracle()
            if absent(inv,path):return None
            document(inv,path);return name,inv
        return wait_until(opened)
    def closed(self,path):
        def check():
            name,o=self.oracle();return (name,o) if absent(o,path) else None
        return wait_until(check)


def replacement(session):
    r=ReplacementRecipe(session)
    before={str(a['pid']):r.oracle(a['pid'])[0] for a in session.apps() if a['bundle_id']=='com.apple.TextEdit'}
    session.launch();r.oracle(inventory=True)
    # An empty owned anchor provides the public Open entry point after closing a target.
    o,_=r.observe()
    if not any(n.get('role')=='AXTextArea' and value(n,'AXIdentifier')=='First Text View' for n in o['nodes']):
        button=unique(o['nodes'],lambda n:n.get('role')=='AXButton' and value(n,'AXTitle')=='New Document','New Document button')
        r.act(button,'press');o,_=r.observe()
    if value(editor(o),'AXValue')!='':session.preserve_owned_app=True;raise CaseBlocked('anchor not empty')
    root=session.scratch/'replacement';root.mkdir(mode=0o700);paths=[]
    basename='Replacement-'+uuid.uuid4().hex+'.txt'
    for name in ('first','second'):
        parent=root/name;parent.mkdir();path=parent/basename;path.write_bytes(TEXT.encode());paths.append(path)
    sentinel=root/'sentinel.bin';sentinel.write_bytes(os.urandom(32))
    sentinel_before=dict(sha256=hashlib.sha256(sentinel.read_bytes()).hexdigest(),inode=sentinel.stat().st_ino,device=sentinel.stat().st_dev)
    r.allowed=set(paths);seeds=[verify_file(p,TEXT) for p in paths];rounds=[]
    for label,old_path,new_path in [('same_label_window_replaced',paths[0],paths[1]),('same_document_identifier_reused',paths[1],paths[1])]:
        old_probe,_=r.open(old_path);old,old_request=r.observe(old_path)
        original_close=r.act(close_button(old),'press');closed_probe,_=r.closed(old_path)
        new_probe,new_inventory=r.open(new_path)
        stale_before=r.act(close_button(old),'press',stale=True)
        before_refresh_probe,before_refresh=r.oracle();document(before_refresh,new_path);preserved(new_inventory,before_refresh)
        new,new_request=r.observe(new_path);check_refs(old,new)
        stale_after=r.act(close_button(old),'press',stale=True)
        stale_editor=r.act(editor(old),'replace',stale=True,text=dict(mode='replace',mechanism='accessibility_value',expected_current=TEXT,text=ATTEMPT))
        unchanged_probe,unchanged=r.oracle();document(unchanged,new_path);preserved(new_inventory,unchanged)
        if [verify_file(p,TEXT) for p in paths]!=seeds:raise AssertionError('stale attempts changed seed identities/bytes')
        # Reobserve after refusals rather than acting on an incidental control.
        current,current_request=r.observe(new_path)
        fresh_close=r.act(close_button(current),'press');final_probe,_=r.closed(new_path)
        rounds.append(dict(variant=label,old_path=str(old_path),new_path=str(new_path),old_probe=old_probe,closed_probe=closed_probe,
            new_probe=new_probe,before_refresh_probe=before_refresh_probe,unchanged_probe=unchanged_probe,final_probe=final_probe,
            old_observation=old_request,new_observation=new_request,current_observation=current_request,
            original_close=original_close,stale_before=stale_before,stale_after=stale_after,stale_editor=stale_editor,fresh_close=fresh_close,files_after=[verify_file(p,TEXT) for p in paths]))
    after={}
    for pid,name in before.items():
        after[pid],o=r.oracle(int(pid));previous=json.loads((session.case_dir/name).read_text())['observation'];preserved(previous,o)
    if [verify_file(p,TEXT) for p in paths]!=seeds or dict(sha256=hashlib.sha256(sentinel.read_bytes()).hexdigest(),inode=sentinel.stat().st_ino,device=sentinel.stat().st_dev)!=sentinel_before:
        raise AssertionError('seed/sentinel preservation failed')
    for i,p in enumerate(paths):(session.case_dir/f'replacement-seed-{i}.txt').write_bytes(p.read_bytes())
    evidence=dict(schema='macos.driver.replacement_qualification',seeds=seeds,seeds_after=[verify_file(p,TEXT) for p in paths],rounds=rounds,trace=r.trace,
        probes=r.probes,previous_before=before,previous_after=after,sentinel_before=sentinel_before,
        sentinel_after=dict(sha256=hashlib.sha256(sentinel.read_bytes()).hexdigest(),inode=sentinel.stat().st_ino,device=sentinel.stat().st_dev))
    (session.case_dir/'replacement-evidence.json').write_text(json.dumps(evidence,indent=2)+'\n')
    for v in sorted(VARIANTS):session.variants.append(dict(variant=v,status='pass',oracle_independent=True,
        artifact_paths=['replacement-evidence.json','replacement-seed-0.txt','replacement-seed-1.txt']))


def check_open_trace(calls,path):
    if len(calls)!=5:raise ValueError('driver open recipe missing')
    expected=[('hotkey',dict(key='physical:31',modifiers=['command'])),
              ('hotkey',dict(key='physical:5',modifiers=['command','shift'])),
              ('replace',None),('key',dict(key='return')),('press',{})]
    for c,(kind,fields) in zip(calls,expected):
        if c['kind']!=kind or c['stale']:raise ValueError('wrong open recipe action')
        if fields is not None and c['fields']!=fields:raise ValueError('wrong open recipe fields')
        if fields is None:
            text=c['fields'].get('text',{})
            if text.get('text')!=str(path) or text.get('mode')!='replace' or text.get('mechanism')!='accessibility_value' or not isinstance(text.get('expected_current'),str):
                raise ValueError('driver open path not observed and replaced')


def evidence_errors(case,report_path):
    if case.get('case_id')!=CASE:return []
    def artifact(name):
        a=unique(case.get('artifacts',[]),lambda a:Path(a.get('path','')).name==name,name)
        p=(report_path.parent/a['path']).resolve()
        if not p.is_relative_to(report_path.parent.resolve()):raise ValueError('artifact escapes report')
        return p
    def read(name):return json.loads(artifact(name).read_text())
    def observation(number):
        req=read(f'driver-{number:03d}.request.json');response=read(f'driver-{number:03d}.stdout.json')['result']
        if req.get('operation')!='native.observe' or response.get('coverage',{}).get('verdict')!='unique' or response.get('selected_window') is not True:
            raise ValueError('missing complete public observation')
        return response
    try:
        e=read('replacement-evidence.json');owned=read('owned-app.json')
        if e.get('schema')!='macos.driver.replacement_qualification' or owned.get('bundle_id')!='com.apple.TextEdit' or not owned.get('generation_token'):
            raise ValueError('missing owned replacement process identity')
        probes={name:read(name) for name in e['probes']}
        if len(probes)!=len(e['probes']) or not probes or len({p['executable_sha256'] for p in probes.values()})!=1 or any(len(p['executable_sha256'])!=64 for p in probes.values()):raise ValueError('probe identity missing/changed')
        owned_launch=set()
        for p in probes.values():
            o=p['observation']
            if o.get('schema')!='macos.driver.textedit_oracle' or o.get('complete') is not True or o.get('launch_time',0)<=0:raise ValueError('incomplete independent observation')
            if o['pid']==owned['pid']:owned_launch.add(o['launch_time'])
        if len(owned_launch)!=1:raise ValueError('owned process restart or absent evidence')
        def probe(name):
            o=probes[name]['observation']
            if o['pid']!=owned['pid'] or o.get('inventory_only') is not False:raise ValueError('wrong-process or metadata-only target evidence')
            return o
        seeds=e['seeds']
        if len(seeds)!=2 or seeds[0]['path']==seeds[1]['path'] or Path(seeds[0]['path']).name!=Path(seeds[1]['path']).name or (seeds[0]['device'],seeds[0]['inode'])==(seeds[1]['device'],seeds[1]['inode']):raise ValueError('two distinct same-label seeds required')
        for i,s in enumerate(seeds):
            data=artifact(f'replacement-seed-{i}.txt').read_bytes()
            if data!=TEXT.encode() or s['sha256']!=hashlib.sha256(data).hexdigest() or s['size']!=len(data):raise ValueError('seed bytes differ')
        if e.get('seeds_after')!=seeds:raise ValueError('seed file identity/bytes changed')
        previous_apps=read('apps-before.json')
        expected_previous={str(a['pid']) for a in previous_apps if a.get('bundle_id')=='com.apple.TextEdit'}
        if set(e['previous_before'])!=expected_previous or str(owned['pid']) in expected_previous:raise ValueError('pre-existing process coverage missing or owned process reused')
        if not e['sentinel_before'] or e['sentinel_before']!=e['sentinel_after']:raise ValueError('sentinel changed')
        if set(e['previous_before'])!=set(e['previous_after']):raise ValueError('previous process inventory differs')
        for pid,name in e['previous_before'].items():preserved(probes[name]['observation'],probes[e['previous_after'][pid]]['observation'])
        trace=e['trace'];numbers=[c['request_number'] for c in trace]
        if not numbers or numbers!=sorted(set(numbers)):raise ValueError('action order missing/duplicated')
        for c in trace:
            req=read(f"driver-{c['request_number']:03d}.request.json");response=read(f"driver-{c['request_number']:03d}.stdout.json")
            if req.get('operation')!='native.action' or req['payload'].get('ref')!=c['ref'] or req['payload'].get('kind')!=c['kind'] or any(req['payload'].get(k)!=v for k,v in c['fields'].items()) or response.get('result')!=c['receipt']:raise ValueError('unbound native action')
            receipt=c['receipt']
            if c['stale']:
                require_refused(receipt)
                if receipt.get('outcome')!='refused' or receipt.get('error_code')!='STALE_REFERENCE' or not 0<c['started_ns']<=c['ended_ns']<c['ref']['expires_at_monotonic_ns']:raise ValueError('stale refusal expired or unconfirmed')
            elif receipt.get('dispatch')!='dispatched' or receipt.get('outcome')!='completed' or receipt.get('emitted_units',0)<1 or receipt.get('cleanup') not in ('complete','not_required'):raise ValueError('unresolved live action')
        rounds=e['rounds']
        if [r['variant'] for r in rounds]!=['same_label_window_replaced','same_document_identifier_reused']:raise ValueError('missing replacement round')
        expected_stale={r[k] for r in rounds for k in ('stale_before','stale_after','stale_editor')}
        if expected_stale!={i for i,c in enumerate(trace) if c['stale']}:raise ValueError('missing/extra stale action')
        for i,r in enumerate(rounds):
            if r.get('files_after')!=seeds:raise ValueError('replacement round changed files')
            old_path=Path(seeds[i]['path']);new_path=Path(seeds[1]['path'])
            if r['old_path']!=str(old_path) or r['new_path']!=str(new_path):raise ValueError('wrong replacement path')
            check_open_trace([c for c in trace if c['request_number']<r['old_observation']][-5:],old_path)
            check_open_trace(trace[r['original_close']+1:r['stale_before']],new_path)
            old=observation(r['old_observation']);new=observation(r['new_observation']);current=observation(r['current_observation']);check_refs(old,new)
            if editor(new)['ref']['window_token']!=editor(current)['ref']['window_token']:raise ValueError('fresh target changed again')
            before=document(probe(r['old_probe']),old_path)
            if not absent(probe(r['closed_probe']),old_path):raise ValueError('old document never closed')
            after=document(probe(r['new_probe']),new_path)
            if before['title']!=after['title']:raise ValueError('replacement did not reuse display label')
            for name in ('before_refresh_probe','unchanged_probe'):
                document(probe(r[name]),new_path);preserved(probe(r['new_probe']),probe(r[name]))
            if not absent(probe(r['final_probe']),new_path):raise ValueError('fresh close did not close document')
            seq=[e['probes'].index(r[n]) for n in ('old_probe','closed_probe','new_probe','before_refresh_probe','unchanged_probe','final_probe')]
            if seq!=sorted(set(seq)):raise ValueError('independent replacement lifecycle out of order')
            indices=[r[n] for n in ('original_close','stale_before','stale_after','stale_editor','fresh_close')]
            if indices!=sorted(set(indices)):raise ValueError('replacement actions out of order')
            for name,ref,kind,stale in [('original_close',close_button(old)['ref'],'press',False),('stale_before',close_button(old)['ref'],'press',True),('stale_after',close_button(old)['ref'],'press',True),('stale_editor',editor(old)['ref'],'replace',True),('fresh_close',close_button(current)['ref'],'press',False)]:
                c=trace[r[name]]
                if (c['ref'],c['kind'],c['stale'])!=(ref,kind,stale):raise ValueError('wrong stale/fresh target')
                if kind=='press' and (c['fields'] or (not stale and c['receipt'].get('emitted_units')!=1)):raise ValueError('close press not exactly once')
            for stage,action in [('closed_probe','original_close'),('before_refresh_probe','stale_before'),('unchanged_probe','stale_editor'),('final_probe','fresh_close')]:
                if probes[r[stage]]['after_request']!=trace[r[action]]['request_number']:raise ValueError('independent evidence not sampled after its action')
            if not probes[r['old_probe']]['after_request']<r['old_observation'] or not trace[r['original_close']]['request_number']<probes[r['new_probe']]['after_request']<trace[r['stale_before']]['request_number']:
                raise ValueError('independent open evidence misplaced')
            if trace[r['stale_editor']]['fields']!=dict(text=dict(mode='replace',mechanism='accessibility_value',expected_current=TEXT,text=ATTEMPT)):raise ValueError('stale edit could refuse solely on changed draft')
            if not r['old_observation']<trace[r['original_close']]['request_number']<trace[r['stale_before']]['request_number']<r['new_observation']<trace[r['stale_after']]['request_number']<trace[r['stale_editor']]['request_number']<r['current_observation']<trace[r['fresh_close']]['request_number']:raise ValueError('public refresh/action ordering missing')
    except (OSError,ValueError,KeyError,IndexError,TypeError,AttributeError,AssertionError,CaseBlocked) as error:return ['Replacement qualification: '+str(error)]
    return []
