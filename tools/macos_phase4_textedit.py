"""K04 owned TextEdit recipe. Only native.action mutates documents/dialogs.

Directories and an unrelated sentinel are setup; target documents are never
shell-created. Every dialog/control must resolve uniquely in a complete snapshot.
"""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import uuid
from urllib.parse import unquote, urlparse
from macos_phase4_live import CaseBlocked, attribute
from macos_phase4_refusals import require_refused
from macos_phase4_positive import wait_until

TEXT = 'K04 — Unicode document\nEmoji 😀; combining e\u0301; العربية; বাংলা\nFinal line\n'
VARIANTS = {'create_plain_save_reopen','changed_draft_refused','duplicate_title_refused'}


def unique(nodes, predicate, description):
    matches=[n for n in nodes if predicate(n)]
    if len(matches)!=1: raise CaseBlocked(description+' is missing or ambiguous')
    return matches[0]


def value(node,name):
    item=attribute(node,name)
    return item.get('value') if item else None


def document_path(raw):
    if not isinstance(raw,str): raise AssertionError('document URL missing')
    url=urlparse(raw)
    if url.scheme!='file' or url.netloc not in ('','localhost') or url.query or url.fragment:
        raise AssertionError('document URL is not a local file')
    return Path(unquote(url.path))


def verify_file(path,expected):
    if path.is_symlink() or not path.is_file(): raise AssertionError('saved target is absent or a symlink')
    info=path.stat();data=path.read_bytes()
    if data!=expected.encode('utf-8'): raise AssertionError('saved bytes are not exact UTF-8/plain-text content')
    return dict(path=str(path),sha256=hashlib.sha256(data).hexdigest(),size=len(data),device=info.st_dev,inode=info.st_ino,
                encoding='UTF-8',newline='LF',bom=False)


def check_document(observation,path,text,edited):
    if observation.get('coverage',{}).get('verdict')!='unique' or observation.get('selected_window') is not True:
        raise AssertionError('document observation is incomplete or not selected')
    window=unique(observation['nodes'],lambda n:n.get('role')=='AXWindow','document window')
    editor=unique(observation['nodes'],lambda n:n.get('role')=='AXTextArea' and value(n,'AXIdentifier')=='First Text View','document editor')
    if value(editor,'AXValue')!=text or value(window,'AXEdited') is not edited:
        raise AssertionError('document text/dirty state mismatch')
    if path is not None and document_path(value(window,'AXDocument'))!=path:
        raise AssertionError('document identity differs from saved path')
    return editor


def textedit(session):
    probe=session.fixture.parent/'macos-driver-textedit-probe'
    if not probe.is_file() or probe.is_symlink(): raise CaseBlocked('source-built TextEdit oracle is missing')
    digest=hashlib.sha256(probe.read_bytes()).hexdigest();counter=0;trace=[]
    def oracle(pid=None,inventory=False):
        nonlocal counter
        counter+=1
        if hashlib.sha256(probe.read_bytes()).hexdigest()!=digest: raise CaseBlocked('TextEdit oracle binary changed')
        data=json.loads(subprocess.run([str(probe),str(pid or session.process.pid)]+(['--inventory-only'] if inventory or pid is not None else []),capture_output=True,text=True,check=True,timeout=6).stdout)
        if data.get('schema')!='macos.driver.textedit_oracle' or data.get('pid')!=(pid or session.process.pid) or data.get('complete') is not True:
            raise CaseBlocked('independent TextEdit oracle is incomplete')
        (session.case_dir/f'textedit-oracle-{counter:03d}.json').write_text(json.dumps(dict(executable_sha256=digest,observation=data),ensure_ascii=False)+'\n')
        return data
    before={a['pid']:oracle(a['pid']) for a in session.apps() if a['bundle_id']=='com.apple.TextEdit'}
    session.launch();initial=oracle(inventory=True)
    if any(w.get('document') or any(n.get('character_count')!=0 for n in w['nodes'] if n.get('role')=='AXTextArea') for w in initial['windows']):
        session.preserve_owned_app=True
        raise CaseBlocked('new process restored documents; preserve them and stop')
    scratch=session.scratch/'documents';scratch.mkdir(mode=0o700)
    sentinel=scratch/'preserve.bin';sentinel.write_bytes(os.urandom(32));sentinel_before=sentinel.read_bytes()
    first=scratch/'first';second=scratch/'second';first.mkdir();second.mkdir()
    filename='K04-'+uuid.uuid4().hex+'.txt';path=first/filename;duplicate=second/filename
    def observe(title=None):
        if title is None:
            def selected():
                matches=[w for w in oracle()['windows'] if w.get('focused') is True]
                if len(matches)>1:raise CaseBlocked('ambiguous focused window')
                return matches[0] if matches else None
            title=wait_until(selected)['title']
        session.window_title=title
        return session.observe()
    def editor(o):
        return unique(o['nodes'],lambda n:n.get('role')=='AXTextArea' and value(n,'AXIdentifier')=='First Text View','TextEdit editor')
    def focused(o):
        return unique(o['nodes'],lambda n:value(n,'AXFocused') is True and n.get('role') in ('AXTextField','AXTextArea','AXButton'),'focused receiver')
    def act(node,kind,**fields):
        r=session.action(node,kind,**fields)
        if r.get('outcome') not in ('completed','already_satisfied') or r.get('cleanup') not in ('complete','not_required'):
            raise AssertionError('TextEdit action did not finish authoritatively; do not retry')
        trace.append(dict(kind=kind,fields=fields,receipt=r));return r
    def keys(node,key,mods=()):
        act(node,'hotkey' if mods else 'key',key=key,**({'modifiers':list(mods)} if mods else {}))
    def replace(node,text,expected):
        act(node,'replace',text=dict(mode='replace',mechanism='accessibility_value',text=text,expected_current=expected))
    def new_document():
        inv=oracle();old=[w['title'] for w in inv['windows']]
        if len(old)!=len(set(old)): raise CaseBlocked('cannot create from ambiguous existing windows')
        if not old:raise CaseBlocked('new-document entry point exposes no window')
        selected=unique(inv['windows'],lambda w:w.get('focused') is True,'focused owned window')
        o=observe(selected['title']);editors=[n for n in o['nodes'] if n.get('role')=='AXTextArea' and value(n,'AXIdentifier')=='First Text View']
        if editors:
            if len(editors)!=1:raise CaseBlocked('ambiguous initial editor')
            act(editors[0],'focus',delivery=dict(delivery='semantic_ax',allow_foreground=True))
            keys(editor(observe()),'physical:45',('command',))  # Cmd-N
        else:
            button=unique(o['nodes'],lambda n:n.get('role')=='AXButton' and value(n,'AXTitle')=='New Document','New Document button')
            act(button,'press')
        def created():
            titles=[w['title'] for w in oracle()['windows'] if w['title'] not in old]
            if len(titles)>1:raise CaseBlocked('new document titles are ambiguous')
            return titles or None
        titles=wait_until(created)
        inv=oracle()
        o=observe(titles[0]);node=editor(o)
        if value(node,'AXValue')!='':raise CaseBlocked('created document is not empty')
        # The native Format menu is public capability evidence, never a guessed toggle.
        menu=inv['menu_nodes'];plain=[n for n in menu if n.get('AXTitle')=='Make Plain Text']
        rich=[n for n in menu if n.get('AXTitle')=='Make Rich Text']
        if len(plain)==1 and not rich:
            keys(node,'physical:17',('command','shift'))
            o=observe();node=editor(o)
            if len([n for n in oracle()['menu_nodes'] if n.get('AXTitle')=='Make Rich Text'])!=1:
                raise CaseBlocked('plain-text conversion not confirmed')
        elif len(rich)!=1 or plain: raise CaseBlocked('plain-text menu state not uniquely supported (English recipe)')
        return o
    def go_path(o,destination):
        keys(focused(o),'physical:5',('command','shift'))  # Cmd-Shift-G, standard file panel
        o=observe();field=unique(o['nodes'],lambda n:n.get('role') in ('AXTextField','AXComboBox') and value(n,'AXFocused') is True,'Go to Folder field')
        # Unsupported combo controls fail the public text action; no typing fallback.
        replace(field,str(destination),value(field,'AXValue'))
        keys(focused(observe()),'return');return observe()
    def saved_window(destination):
        def read():
            matches=[w for w in oracle()['windows'] if w.get('document') and document_path(w['document'])==destination]
            if len(matches)>1:raise CaseBlocked('document URL is ambiguous')
            return matches[0] if matches else None
        return wait_until(read)
    def save(destination,duplicate_title=False):
        o=observe();keys(editor(o),'physical:1',('command',))
        o=go_path(observe(),destination.parent)
        name=unique(o['nodes'],lambda n:n.get('role')=='AXTextField' and value(n,'AXIdentifier')=='NSNavSaveNameField','Save As filename')
        replace(name,destination.name,value(name,'AXValue'))
        button=unique(observe()['nodes'],lambda n:n.get('role')=='AXButton' and value(n,'AXTitle')=='Save','Save button')
        act(button,'press');w=saved_window(destination);session.window_title=w['title']
        if not duplicate_title:
            o=observe();check_document(o,destination,TEXT,False)
        w=saved_window(destination)
        if w.get('edited') is not False or [n.get('AXValue') for n in w['nodes'] if n.get('AXIdentifier')=='First Text View']!=[TEXT]:
            raise AssertionError('independent document content/dirty state mismatch')
        return verify_file(destination,TEXT)
    # Keep an empty owned anchor for the Open shortcut after closing the saved file.
    if not any(n.get('role')=='AXTextArea' and n.get('AXIdentifier')=='First Text View'
               for w in initial['windows'] for n in w['nodes']): new_document()
    o=new_document();node=editor(o)
    replace(node,TEXT,'');o=observe();check_document(o,None,TEXT,True)
    before_conflict=value(editor(o),'AXValue')
    refused=session.action(editor(o),'replace',text=dict(mode='replace',mechanism='accessibility_value',text='must not write',expected_current=''))
    require_refused(refused)
    if value(editor(observe()),'AXValue')!=before_conflict:raise AssertionError('draft conflict modified document')
    saved=save(path)
    keys(editor(observe()),'physical:13',('command',))  # Cmd-W closes the saved document.
    remaining=oracle()['windows']
    if any(w.get('document') and document_path(w['document'])==path for w in remaining):raise AssertionError('saved document did not close')
    if not remaining:raise CaseBlocked('no owned window for driver-controlled Open shortcut')
    selected=unique(remaining,lambda w:w.get('focused') is True,'remaining focused owned window')
    o=observe(selected['title']);keys(focused(o),'physical:31',('command',))  # Cmd-O
    o=go_path(observe(),path)
    button=unique(o['nodes'],lambda n:n.get('role')=='AXButton' and value(n,'AXTitle')=='Open','Open button')
    act(button,'press');o=observe(saved_window(path)['title']);check_document(o,path,TEXT,False)
    if verify_file(path,TEXT)!=saved:raise AssertionError('saved identity/bytes changed during reopen')
    # Same basename in distinct owned directories establishes real title ambiguity.
    o=new_document();replace(editor(o),TEXT,'');save(duplicate,duplicate_title=True)
    windows=oracle()['windows']
    titles=[w['title'] for w in windows if w.get('document') and document_path(w['document']) in (path,duplicate)]
    if len(titles)!=2 or titles[0]!=titles[1]:raise CaseBlocked('OS did not expose duplicate titles; variant remains unqualified')
    result=session.request('native.observe',dict(bundle_id=session.bundle,pid=session.process.pid,window_title=titles[0],
        include_values=True,max_nodes=1500,max_depth=24),allow_error=True)
    if result.get('result',{}).get('code')!='AMBIGUOUS_TARGET':raise AssertionError('duplicate title was not refused')
    if verify_file(path,TEXT)!=saved or sentinel.read_bytes()!=sentinel_before:raise AssertionError('original file/sentinel modified')
    for pid,previous in before.items():
        if oracle(pid)['windows']!=previous['windows']:raise AssertionError('pre-existing TextEdit windows changed')
    (session.case_dir/'saved-document.txt').write_bytes(path.read_bytes())
    (session.case_dir/'duplicate-document.txt').write_bytes(duplicate.read_bytes())
    evidence=dict(schema='macos.driver.textedit_qualification',saved=saved,duplicate=verify_file(duplicate,TEXT),
        reopened=True,dirty_before_save=True,clean_after_save=True,conflict_refused=True,duplicate_title_refused=True,
        sentinel_unchanged=True,previous_windows_unchanged=True,trace=trace)
    (session.case_dir/'textedit-evidence.json').write_text(json.dumps(evidence,indent=2)+'\n')
    for name in sorted(VARIANTS):
        session.variants.append(dict(variant=name,status='pass',oracle_independent=True,artifact_paths=['textedit-evidence.json','saved-document.txt','duplicate-document.txt']))


def evidence_errors(case,report_path):
    if case.get('case_id')!='A01-REAL-textedit_create_save':return []
    artifacts=case.get('artifacts',[])
    def artifact(name):
        matches=[a for a in artifacts if Path(a.get('path','')).name==name]
        if len(matches)!=1:raise ValueError('missing/duplicate '+name)
        path=(report_path.parent/matches[0]['path']).resolve()
        if not path.is_relative_to(report_path.parent.resolve()):raise ValueError('artifact escapes report')
        return path
    try:
        evidence=json.loads(artifact('textedit-evidence.json').read_text())
        if evidence.get('schema')!='macos.driver.textedit_qualification':raise ValueError('wrong evidence schema')
        for key in ('reopened','dirty_before_save','clean_after_save','conflict_refused','duplicate_title_refused',
                    'sentinel_unchanged','previous_windows_unchanged'):
            if evidence.get(key) is not True:raise ValueError('missing '+key)
        for name,key in [('saved-document.txt','saved'),('duplicate-document.txt','duplicate')]:
            data=artifact(name).read_bytes();record=evidence[key]
            if data!=TEXT.encode('utf-8') or hashlib.sha256(data).hexdigest()!=record['sha256'] or len(data)!=record['size']:
                raise ValueError('document bytes/hash mismatch')
            if record.get('encoding')!='UTF-8' or record.get('bom') is not False or record.get('newline')!='LF':
                raise ValueError('wrong encoding contract')
            if type(record.get('inode')) is not int or record['inode']<=0:raise ValueError('missing file identity')
        a,b=evidence['saved'],evidence['duplicate']
        if a['path']==b['path'] or Path(a['path']).name!=Path(b['path']).name or (a['device'],a['inode'])==(b['device'],b['inode']):
            raise ValueError('duplicate title requires two distinct files')
        if not evidence.get('trace'):raise ValueError('missing driver trace')
        for call in evidence['trace']:
            receipt=call['receipt']
            if receipt.get('outcome') not in ('completed','already_satisfied') or receipt.get('cleanup') not in ('complete','not_required'):
                raise ValueError('unresolved action in live trace')
        probes=[a for a in artifacts if Path(a.get('path','')).name.startswith('textedit-oracle-')]
        if len(probes)<4:raise ValueError('missing independent document observations')
        owned=json.loads(artifact('owned-app.json').read_text())
        documents=[]
        for probe in sorted(probes,key=lambda a:Path(a['path']).name):
            data=json.loads(artifact(Path(probe['path']).name).read_text())
            observation=data['observation']
            if observation.get('schema')!='macos.driver.textedit_oracle' or observation.get('complete') is not True \
                    or type(observation.get('pid')) is not int or len(data.get('executable_sha256',''))!=64:
                raise ValueError('invalid independent document observation')
            if observation['pid']==owned['pid']:documents.append(observation['windows'])
        def matching(windows,path):
            return [w for w in windows if w.get('document') and str(document_path(w['document']))==path]
        saved_seen=False;closed_seen=False;reopened_seen=False;duplicate_seen=False
        for windows in documents:
            left=matching(windows,a['path']);right=matching(windows,b['path'])
            if left:
                w=unique(left,lambda _:True,'independent file')
                if w.get('edited') is not False or [n.get('AXValue') for n in w['nodes'] if n.get('AXIdentifier')=='First Text View']!=[TEXT]:
                    raise ValueError('independent saved content/dirty state mismatch')
                if closed_seen:reopened_seen=True
                saved_seen=True
            elif saved_seen:closed_seen=True
            if len(left)==len(right)==1 and left[0]['title']==right[0]['title']:
                duplicate_seen=True
        if not reopened_seen or not duplicate_seen:raise ValueError('independent reopen/duplicate-title sequence missing')
    except (OSError,ValueError,KeyError,TypeError,AttributeError,AssertionError,CaseBlocked) as error:return ['TextEdit qualification: '+str(error)]
    return []
