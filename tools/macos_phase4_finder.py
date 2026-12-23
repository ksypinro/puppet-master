"""K05 shared Finder workflow. Setup owns a new window, never the Finder process.

Only native.action performs target create/rename/open and dialog handling.
Unsupported AX/dialog/window identity is a blocker, never a filesystem fallback.
"""
import hashlib
import json
import os
import plistlib
from pathlib import Path
import sqlite3
import subprocess
from types import SimpleNamespace
from macos_phase4_live import FixtureSession, CaseBlocked
from macos_phase4_apps import RealAppSession
from macos_phase4_textedit import unique, value, document_path
from macos_phase4_positive import wait_until

CASE = 'A01-REAL-finder_create_rename_open'
VARIANTS = {'create_rename_open', 'duplicate_names_scoped', 'rename_conflict_cancelled'}


def tree(path):
    """Bounded independent filesystem oracle; .DS_Store is Finder view metadata."""
    if path.is_symlink() or not path.is_dir(): raise AssertionError('scratch root is not a real directory')
    result={};total=0
    for p in [path]+sorted(path.rglob('*')):
        if p.name=='.DS_Store': continue
        if p.is_symlink(): raise AssertionError('symlink in owned tree')
        if len(result)>=128: raise CaseBlocked('filesystem oracle node bound exceeded')
        st=p.stat();record=dict(device=st.st_dev,inode=st.st_ino,kind='directory' if p.is_dir() else 'file')
        if p.is_file():
            total+=st.st_size
            if total>1048576: raise CaseBlocked('filesystem oracle byte bound exceeded')
            record.update(size=st.st_size,sha256=hashlib.sha256(p.read_bytes()).hexdigest())
        elif not p.is_dir(): raise AssertionError('special file in owned tree')
        result[str(p.relative_to(path))]=record
    return result


def unchanged_windows(before, after, owned):
    """Focus may change; identity, URL/title and geometry of user windows may not."""
    def metadata(w):return {k:v for k,v in w.items() if k not in ('focused','nodes')}
    previous={w['id']:metadata(w) for w in before['windows']}
    current={w['id']:metadata(w) for w in after['windows'] if w['id'] not in owned}
    if len(previous)!=len(before['windows']) or previous!=current:
        raise CaseBlocked('pre-existing Finder windows changed or an unowned window appeared')


def require_conflict(window):
    nodes=window.get('nodes',[])
    if not any(n.get('role') in ('AXSheet','AXDialog') or n.get('AXSubrole')=='AXDialog' for n in nodes):
        raise CaseBlocked('independent rename-conflict modal missing')
    message=' '.join(str(n.get(k,'')) for n in nodes for k in ('AXTitle','AXValue','AXDescription'))
    if 'occupied' not in message or not any(word in message.lower() for word in ('already','taken','exists')):
        raise CaseBlocked('independent English rename-conflict text missing')
    unique(nodes,lambda n:n.get('role')=='AXButton' and n.get('AXTitle')=='OK','independent conflict acknowledgment')


def journal_clear(journal):
    if not journal.is_dir():return False # A vanished journal cannot prove anything is settled.
    db=journal/'journal.sqlite'
    if not db.exists():return True
    with sqlite3.connect(db.as_uri()+'?mode=ro',uri=True) as conn:
        return all(stage not in ('dispatch_possible','uncertain','cleanup_pending') and
                   (json.loads(report) if report else {}).get('cleanup') not in ('unknown','pending','unresolved','failed')
                   for stage,report in conn.execute('SELECT stage,report_json FROM native_action_runs'))


class FinderSession(FixtureSession):
    apps=RealAppSession.apps
    def __init__(self,*args):
        super().__init__(*args)
        self.bundle='com.apple.finder';self.owned=set();self.before=None;self.counter=0;self.trace=[]
        self.root=self.scratch/'K05-owned';self.identity=None
        self.probe=self.fixture.parent/'macos-driver-finder-probe'
        self.probe_hash=None

    def inventory(self):
        if not self.probe.is_file() or self.probe.is_symlink():raise CaseBlocked('source-built Finder oracle missing')
        digest=hashlib.sha256(self.probe.read_bytes()).hexdigest()
        if self.probe_hash is not None and self.probe_hash!=digest:raise CaseBlocked('Finder oracle binary changed')
        self.probe_hash=digest
        if not any(a['pid']==self.identity['pid'] and a.get('generation_token')==self.identity['generation_token'] for a in self.apps()):
            raise CaseBlocked('shared Finder process generation changed')
        data=json.loads(subprocess.run([str(self.probe),str(self.process.pid),*map(str,sorted(self.owned))],
            capture_output=True,text=True,check=True,timeout=6).stdout)
        if data.get('schema')!='macos.driver.finder_oracle' or data.get('pid')!=self.process.pid or data.get('complete') is not True:
            raise CaseBlocked('Finder oracle incomplete')
        if self.before is not None and data.get('launch_time')!=self.before.get('launch_time'):
            raise CaseBlocked('Finder oracle process generation changed')
        self.counter+=1
        (self.case_dir/f'finder-oracle-{self.counter:03d}.json').write_text(json.dumps(dict(executable_sha256=digest,observation=data))+'\n')
        return data

    def launch(self):
        self.identity=unique(self.apps(),lambda a:a.get('bundle_id')==self.bundle and bool(a.get('generation_token')),'existing Finder process')
        # Deliberately has no terminate/wait methods. Finder is never an owned child.
        self.process=SimpleNamespace(pid=self.identity['pid'])
        self.before=self.inventory()
        (self.case_dir/'shared-app.json').write_text(json.dumps(self.identity)+'\n')
        with open('/System/Library/CoreServices/Finder.app/Contents/Info.plist','rb') as stream:metadata=plistlib.load(stream)
        (self.case_dir/'environment.json').write_text(json.dumps(dict(bundle=self.bundle,version=metadata.get('CFBundleShortVersionString'),
            build=metadata.get('CFBundleVersion'),locale=subprocess.run(['/usr/bin/defaults','read','-g','AppleLocale'],capture_output=True,text=True,timeout=5).stdout.strip()))+'\n')
        self.root.mkdir(mode=0o700)
        for name in ('left','right'):
            parent=self.root/name;parent.mkdir();(parent/'occupied').mkdir()
            (parent/'occupied'/'preserve.bin').write_bytes(os.urandom(32))
            (parent/'sentinel.bin').write_bytes(os.urandom(32))
        self.setup_tree=tree(self.root)
        # Explicit new window is setup only. No open/reveal that might reuse a user
        # window/tab; no shell create/move of the folder that is under test.
        script='''on run argv
 tell application id "com.apple.finder"
  set w to make new Finder window to (POSIX file (item 1 of argv))
  activate
  return id of w
 end tell
end run'''
        result=subprocess.run(['/usr/bin/osascript','-e',script,str(self.root/'left')],capture_output=True,text=True,check=True,timeout=8)
        window_id=int(result.stdout.strip())
        if window_id in {w['id'] for w in self.before['windows']}:raise CaseBlocked('setup reused a user window')
        # The application window ID must independently match its AX/CG identity.
        self.owned={window_id}
        inv=self.inventory();unchanged_windows(self.before,inv,self.owned)
        w=unique(inv['windows'],lambda w:w['id']==window_id,'new owned Finder window')
        if document_path(w.get('document'))!=self.root/'left':raise CaseBlocked('setup window path mismatch')
        (self.case_dir/'finder-setup.json').write_text(json.dumps(dict(root=str(self.root),owned_window=window_id,
            tree=self.setup_tree,before=self.before,after=inv))+'\n')

    def current(self, destination=None):
        inv=self.inventory();unchanged_windows(self.before,inv,self.owned)
        w=unique(inv['windows'],lambda w:w['id'] in self.owned,'owned Finder window')
        path=document_path(w.get('document'))
        if not path.is_relative_to(self.root) or (destination is not None and path!=destination):
            raise CaseBlocked('owned Finder window left the expected scratch path')
        if not w.get('focused'):raise CaseBlocked('owned Finder window is not focused')
        if len([n for n in inv['windows'] if n['title']==w['title']])!=1:raise CaseBlocked('owned window title is ambiguous')
        self.window_title=w['title'];o=self.observe()
        if o.get('selected_window') is not True:raise CaseBlocked('driver did not select the owned window')
        return o,w

    def act(self,node,kind,**fields):
        receipt=self.action(node,kind,**fields)
        self.trace.append(dict(kind=kind,fields=fields,receipt=receipt,request_number=self.calls))
        if receipt.get('outcome')!='completed' or receipt.get('dispatch')!='dispatched' or not isinstance(receipt.get('emitted_units'),int) or receipt['emitted_units']<1 or receipt.get('cleanup') not in ('complete','not_required'):
            raise AssertionError('Finder action uncertain/incomplete; no retry')
        return receipt

    def keys(self,key,mods=(),destination=None):
        o,_=self.current(destination)
        n=unique(o['nodes'],lambda n:value(n,'AXFocused') is True,'focused owned receiver')
        return self.act(n,'hotkey' if mods else 'key',key=key,**({'modifiers':list(mods)} if mods else {}))

    def replace_editor(self,text,expected=None):
        o,_=self.current()
        n=unique(o['nodes'],lambda n:n.get('role')=='AXTextField' and value(n,'AXFocused') is True,'inline/path editor')
        current=value(n,'AXValue')
        if not isinstance(current,str) or (expected is not None and current!=expected):raise CaseBlocked('unexpected editor draft')
        self.act(n,'replace',text=dict(mode='replace',mechanism='accessibility_value',text=text,expected_current=current))

    def navigate(self,path):
        if not path.is_relative_to(self.root):raise CaseBlocked('navigation outside scratch')
        self.keys('physical:5',('command','shift'))
        self.replace_editor(str(path));self.keys('return')
        wait_until(lambda: self.at(path))

    def at(self,path):
        inv=self.inventory();unchanged_windows(self.before,inv,self.owned)
        w=unique(inv['windows'],lambda w:w['id'] in self.owned,'owned Finder window')
        return w if w.get('document') and document_path(w['document'])==path else None

    def close_owned(self):
        self.current();self.keys('physical:13',('command',))
        def closed():
            inv=self.inventory();unchanged_windows(self.before,inv,self.owned)
            return inv if not any(w['id'] in self.owned for w in inv['windows']) else None
        after=wait_until(closed)
        self.owned.clear()
        (self.case_dir/'finder-window-cleanup.json').write_text(json.dumps(dict(before=self.before,after=after,trace=self.trace))+'\n')

    def cleanup(self):
        try:
            if not journal_clear(self.journal):raise CaseBlocked('unresolved journal; preserve owned Finder window and scratch')
            if self.owned:self.close_owned()
            if self.before is not None:unchanged_windows(self.before,self.inventory(),set())
            elif self.identity is not None:raise CaseBlocked('initial Finder inventory unavailable')
            # Base cleanup may close only our driver service and delete our scratch.
            # It must never see the shared Finder process object.
            self.process=None
            return super().cleanup()
        except Exception as error:
            result=dict(complete=False,owned_resources=self.resources(retained=True),errors=[str(error)])
            (self.case_dir/'cleanup.json').write_text(json.dumps(result)+'\n')
            return result


def check_transition(before,after,old,new):
    if old not in before or new in before or old in after or new not in after:raise AssertionError('rename path transition missing')
    expected=dict(before);identity=expected.pop(old);expected[new]=identity
    if after!=expected or identity['kind']!='directory':raise AssertionError('rename moved/replaced unrelated entries or identity')


def finder(session):
    session.launch();snapshots=[]
    def snap(label):
        record=dict(label=label,tree=tree(session.root),window=session.inventory())
        snapshots.append(record);return record['tree']
    snap('setup')
    for side in ('left','right'):
        parent=session.root/side
        if side=='right':session.navigate(parent)
        session.current(parent)
        before=snap(side+'-before-create')
        session.keys('physical:45',('command','shift'),parent)  # New Folder
        # Require the actual new directory, never invent the localized default name.
        def created():
            now=tree(session.root);added=set(now)-set(before)
            if not added:return None
            if len(added)!=1 or any(now[k]!=v for k,v in before.items()):raise AssertionError('New Folder changed unrelated entries')
            name=next(iter(added))
            if Path(name).parent!=Path(side) or now[name]['kind']!='directory':raise AssertionError('new folder in wrong parent')
            return Path(name).name
        default=wait_until(created)
        new_folder=snap(side+'-new-folder')
        session.replace_editor('created',default);session.keys('return')
        wait_until(lambda:(parent/'created').is_dir())
        initial=snap(side+'-created');check_transition(new_folder,initial,side+'/'+default,side+'/created')
        # Finder keeps the freshly created item selected. Return enters rename;
        # matching the exact current inline draft proves the selected item.
        session.keys('return',destination=parent);session.replace_editor('renamed','created');session.keys('return')
        wait_until(lambda:(parent/'renamed').is_dir())
        renamed=snap(side+'-renamed');check_transition(initial,renamed,side+'/created',side+'/renamed')
        session.keys('return',destination=parent);session.replace_editor('occupied','renamed');session.keys('return')
        o,w=session.current(parent)
        require_conflict(w)
        snap(side+'-conflict-dialog')
        button=unique(o['nodes'],lambda n:n.get('role')=='AXButton' and value(n,'AXTitle')=='OK','conflict acknowledgment')
        session.act(button,'press')  # exactly once, no replace/merge acceptance
        session.keys('escape')       # cancel retained inline draft, never retry it
        if snap(side+'-conflict-cancelled')!=renamed:raise AssertionError('rename conflict mutated the tree')
        session.keys('down',('command',),parent)  # Open the selected directory.
        wait_until(lambda:session.at(parent/'renamed'))
        session.current(parent/'renamed')
        if snap(side+'-opened')!=renamed:raise AssertionError('open mutated filesystem')
    final=snap('final')
    # Two independently created folders with identical names, distinct parent and inode.
    if final['left/renamed']==final['right/renamed']:raise AssertionError('duplicate names alias the same directory')
    evidence=dict(schema='macos.driver.finder_qualification',root=str(session.root),snapshots=snapshots,trace=session.trace)
    (session.case_dir/'finder-evidence.json').write_text(json.dumps(evidence,indent=2)+'\n')
    for variant in sorted(VARIANTS):session.variants.append(dict(variant=variant,status='pass',oracle_independent=True,
        artifact_paths=['finder-evidence.json','finder-setup.json','finder-window-cleanup.json']))


def evidence_errors(case,report_path):
    if case.get('case_id')!=CASE:return []
    def artifact(name):
        match=unique(case.get('artifacts',[]),lambda a:Path(a.get('path','')).name==name,name)
        p=(report_path.parent/match['path']).resolve()
        if not p.is_relative_to(report_path.parent.resolve()):raise ValueError('artifact escapes report')
        return json.loads(p.read_text())
    try:
        e=artifact('finder-evidence.json');setup=artifact('finder-setup.json');cleanup=artifact('finder-window-cleanup.json')
        if e.get('schema')!='macos.driver.finder_qualification' or e['root']!=setup['root']:raise ValueError('wrong Finder evidence identity')
        shared=artifact('shared-app.json')
        if shared.get('bundle_id')!='com.apple.finder' or not shared.get('generation_token') or shared.get('pid')!=setup['before']['pid']:
            raise ValueError('shared Finder process identity missing')
        owned={setup['owned_window']};unchanged_windows(setup['before'],setup['after'],owned)
        if {w['id'] for w in setup['after']['windows']}-{w['id'] for w in setup['before']['windows']}!=owned:raise ValueError('no unique new owned window')
        unchanged_windows(setup['before'],cleanup['after'],set())
        if cleanup['before']!=setup['before']:raise ValueError('cleanup baseline changed')
        snapshots=e['snapshots'];labels=['setup']+[s+'-'+v for s in ('left','right') for v in ('before-create','new-folder','created','renamed','conflict-dialog','conflict-cancelled','opened')]+['final']
        if [s['label'] for s in snapshots]!=labels:raise ValueError('missing/duplicated ordered filesystem observations')
        states={s['label']:s for s in snapshots};expected=setup['tree']
        if states['setup']['tree']!=expected:raise ValueError('setup tree mismatch')
        for side in ('left','right'):
            if states[side+'-before-create']['tree']!=expected:raise ValueError('unexpected pre-create mutation')
            new_folder=states[side+'-new-folder']['tree']
            added=set(new_folder)-set(expected)
            if len(added)!=1 or any(new_folder.get(k)!=v for k,v in expected.items()):raise ValueError('New Folder changed unrelated entries')
            default=next(iter(added))
            if Path(default).parent!=Path(side):raise ValueError('New Folder created in wrong parent')
            created=states[side+'-created']['tree']
            check_transition(new_folder,created,default,side+'/created')
            if set(created)!=set(expected)|{side+'/created'} or any(created[k]!=v for k,v in expected.items()):raise ValueError('create touched unrelated entries')
            record=created[side+'/created']
            if record.get('kind')!='directory' or type(record.get('inode')) is not int or record['inode']<=0:raise ValueError('missing created directory identity')
            renamed=states[side+'-renamed']['tree'];check_transition(created,renamed,side+'/created',side+'/renamed')
            dialog=states[side+'-conflict-dialog']
            w=unique(dialog['window']['windows'],lambda w:w['id'] in owned,'conflict window')
            require_conflict(w)
            for stage in ('conflict-dialog','conflict-cancelled','opened'):
                if states[side+'-'+stage]['tree']!=renamed:raise ValueError('conflict/open changed filesystem')
            w=unique(states[side+'-opened']['window']['windows'],lambda w:w['id'] in owned,'opened window')
            if document_path(w.get('document'))!=Path(e['root'])/side/'renamed':raise ValueError('independent open path mismatch')
            expected=renamed
        if states['final']['tree']!=expected or expected['left/renamed']==expected['right/renamed']:raise ValueError('final duplicate identity mismatch')
        for snapshot in snapshots:
            inv=snapshot['window']
            if inv.get('complete') is not True or inv.get('schema')!='macos.driver.finder_oracle' or inv.get('pid')!=setup['before']['pid'] or inv.get('launch_time')!=setup['before']['launch_time']:
                raise ValueError('incomplete or wrong-process independent inventory')
            unchanged_windows(setup['before'],inv,owned)
        probes=[artifact(Path(a['path']).name) for a in case['artifacts'] if Path(a['path']).name.startswith('finder-oracle-')]
        if not probes or len({p.get('executable_sha256') for p in probes})!=1 or any(len(p.get('executable_sha256',''))!=64 for p in probes):
            raise ValueError('missing or changed independent probe identity')
        for inv in [setup['before'],setup['after'],cleanup['after']]+[s['window'] for s in snapshots]:
            if not any(p.get('observation')==inv for p in probes):raise ValueError('inventory not bound to independent probe record')
        trace=e['trace'];closing=cleanup['trace']
        if not trace or closing[:len(trace)]!=trace or len(closing)!=len(trace)+1:raise ValueError('missing driver workflow/cleanup trace')
        if closing[-1]['kind']!='hotkey' or closing[-1]['fields']!=dict(key='physical:13',modifiers=['command']):raise ValueError('cleanup must close only the owned window')
        numbers=[c['request_number'] for c in closing]
        if numbers!=sorted(set(numbers)):raise ValueError('driver trace order or unique request identity missing')
        for call in closing:
            receipt=call['receipt']
            if receipt.get('outcome')!='completed' or receipt.get('dispatch')!='dispatched' or not isinstance(receipt.get('emitted_units'),int) or receipt['emitted_units']<1 or receipt.get('cleanup') not in ('complete','not_required'):raise ValueError('uncertain action in Finder evidence')
            req=artifact(f"driver-{call['request_number']:03d}.request.json")
            response=artifact(f"driver-{call['request_number']:03d}.stdout.json")
            if req.get('operation')!='native.action' or req['payload']['kind']!=call['kind'] or any(req['payload'].get(k)!=v for k,v in call['fields'].items()) or response.get('result')!=receipt:
                raise ValueError('trace not bound to actual driver request/receipt')
        # Require the complete ordered action recipe, not merely a final-state assertion.
        expected_actions=[]
        def key(k,mods=()):return ('hotkey' if mods else 'key',dict(key=k,**({'modifiers':list(mods)} if mods else {})))
        for side in ('left','right'):
            if side=='right':expected_actions += [key('physical:5',('command','shift')),('path',str(Path(e['root'])/'right')),key('return')]
            default=next(iter(set(states[side+'-new-folder']['tree'])-set(states[side+'-before-create']['tree'])))
            expected_actions += [key('physical:45',('command','shift')),('text',(Path(default).name,'created')),key('return'),
                key('return'),('text',('created','renamed')),key('return'),key('return'),('text',('renamed','occupied')),
                key('return'),('press',{}),key('escape'),key('down',('command',))]
        if len(trace)!=len(expected_actions):raise ValueError('missing or extra workflow actions')
        for call,(kind,fields) in zip(trace,expected_actions):
            if kind in ('text','path'):
                text=call['fields'].get('text',{})
                expected,destination=fields if kind=='text' else (text.get('expected_current'),fields)
                if call['kind']!='replace' or text!=dict(mode='replace',mechanism='accessibility_value',text=destination,expected_current=expected) or not isinstance(expected,str):
                    raise ValueError('missing exact inline draft/path action')
            elif call['kind']!=kind or call['fields']!=fields:raise ValueError('wrong ordered native operation')
        replacements=[c['fields'].get('text',{}).get('text') for c in trace if c['kind']=='replace']
        if any(replacements.count(name)!=2 for name in ('created','renamed','occupied')):raise ValueError('create/rename/conflict actions missing')
        if len([c for c in trace if c['kind']=='press'])!=2:raise ValueError('conflict must be handled once per parent')
    except (OSError,ValueError,KeyError,TypeError,AttributeError,AssertionError,CaseBlocked) as error:return ['Finder qualification: '+str(error)]
    return []
