"""Owned real-app qualification. No task operation is performed by a shell fallback."""
import json
import os
import plistlib
import signal
import subprocess
import time
from macos_phase4_live import FixtureSession, CaseBlocked, attribute
from macos_phase4_refusals import require_refused


class OwnedAppProcess:
    def __init__(self,session,identity):
        self.session,self.identity=session,identity
        self.pid=identity['pid']
    def poll(self):
        try:os.kill(self.pid,0)
        except ProcessLookupError:return 0
        matches=[a for a in self.session.apps() if a['pid']==self.pid]
        if not matches:return 0
        # NSWorkspace may briefly retain an exited app with a nil launch date.
        # Wait for disappearance; nil identity never authorizes a signal.
        if len(matches)!=1:raise RuntimeError('app ownership is ambiguous')
        generation=matches[0].get('generation_token')
        if generation and generation!=self.identity['generation_token']:return 0
        return None
    def terminate(self):
        if self.poll() is not None:return
        matches=[a for a in self.session.apps() if a['pid']==self.pid]
        if len(matches)!=1 or matches[0].get('generation_token')!=self.identity['generation_token']:
            raise RuntimeError('owned app identity unavailable; signal refused')
        os.kill(self.pid,signal.SIGTERM)
    def wait(self,timeout):
        deadline=time.monotonic()+timeout
        while self.poll() is None:
            if time.monotonic()>=deadline:raise subprocess.TimeoutExpired('owned app exit',timeout)
            time.sleep(.05)
        return 0


class RealAppSession(FixtureSession):
    def __init__(self,*args):
        super().__init__(*args)
        names={'A01-REAL-replacement_races_real_apps':('com.apple.TextEdit','TextEdit'),
               'A01-REAL-calculator_expression':('com.apple.calculator','Calculator'),
               'A01-REAL-textedit_create_save':('com.apple.TextEdit','TextEdit')}
        if self.case_id not in names:raise CaseBlocked('real-app adapter unavailable')
        self.bundle,self.app_name=names[self.case_id]
        self.previous=[]
    def apps(self):
        result=subprocess.run([str(self.driver),'apps','--json'],capture_output=True,text=True,check=True,timeout=5,env=self.environment)
        return json.loads(result.stdout)['result']
    def launch(self):
        self.previous=self.apps()
        (self.case_dir/'apps-before.json').write_text(json.dumps(self.previous)+'\n')
        prior={a['pid'] for a in self.previous}
        subprocess.run(['/usr/bin/open','-n','-a','/System/Applications/'+self.app_name+'.app','--args','-ApplePersistenceIgnoreState','YES','-NSQuitAlwaysKeepsWindows','NO'],check=True,timeout=5)
        deadline=time.monotonic()+8
        while True:
            new=[a for a in self.apps() if a['bundle_id']==self.bundle and a['pid'] not in prior and a.get('generation_token')]
            if len(new)>1:raise CaseBlocked('new app ownership is ambiguous')
            if len(new)==1:break
            if time.monotonic()>=deadline:raise CaseBlocked('no new owned app instance appeared')
            time.sleep(.05)
        identity=new[0];self.process=OwnedAppProcess(self,identity)
        (self.case_dir/'owned-app.json').write_text(json.dumps(identity)+'\n')
        # Launch/activation is setup; every calculator operation below uses native.action.
        self.process.poll()
        script="ObjC.import('AppKit'); $.NSRunningApplication.runningApplicationWithProcessIdentifier(%d).activateWithOptions(2)" % self.process.pid
        subprocess.run(['/usr/bin/osascript','-l','JavaScript','-e',script],check=True,capture_output=True,timeout=5)
        info='/System/Applications/'+self.app_name+'.app/Contents/Info.plist'
        with open(info,'rb') as stream:metadata=plistlib.load(stream)
        (self.case_dir/'environment.json').write_text(json.dumps(dict(bundle=self.bundle,
            version=metadata.get('CFBundleShortVersionString'),build=metadata.get('CFBundleVersion'),
            locale=subprocess.run(['/usr/bin/defaults','read','-g','AppleLocale'],capture_output=True,text=True).stdout.strip()))+'\n')
    def cleanup(self):
        if getattr(self,'preserve_owned_app',False):
            result=dict(complete=False,owned_resources=self.resources(retained=True),
                        errors=['unexpected restored documents; owned app preserved for inspection'])
            (self.case_dir/'cleanup.json').write_text(json.dumps(result)+'\n')
            return result
        result=super().cleanup()
        current=self.apps()
        (self.case_dir/'apps-after.json').write_text(json.dumps(current)+'\n')
        # A previously present process must not have been closed/replaced by the recipe.
        existing=[a for a in self.previous if a['bundle_id']==self.bundle and a.get('generation_token')]
        if any(not any(b.get('generation_token')==a['generation_token'] for b in current) for a in existing):
            result['complete']=False;result['errors'].append('pre-existing '+self.app_name+' process changed during the run')
        return result


def require_mode(observation,expected):
    mode=[attribute(n,'AXIdentifier')['value'] for n in observation['nodes']
          if attribute(n,'AXIdentifier') and attribute(n,'AXIdentifier').get('value','').startswith('Mode: ')]
    if mode!=[expected]:raise CaseBlocked('calculator mode is not uniquely the declared recipe mode')


def display(observation):
    containers=[n for n in observation['nodes'] if attribute(n,'AXIdentifier')=={'type':'string','value':'StandardInputView'}]
    if len(containers)!=1 or containers[0].get('child_count')!=1:raise CaseBlocked('calculator input display scope is ambiguous')
    origin,size=attribute(containers[0],'AXPosition'),attribute(containers[0],'AXSize')
    if not origin or not size:raise CaseBlocked('calculator display scope has no geometry')
    candidates=[]
    for node in observation['nodes']:
        value=attribute(node,'AXValue');position=attribute(node,'AXPosition');extent=attribute(node,'AXSize')
        if node.get('role')!='AXStaticText' or not value or value.get('type')!='string' or not position or not extent:continue
        if (origin['x']<=position['x'] and origin['y']<=position['y'] and
            position['x']+extent['width']<=origin['x']+size['width'] and
            position['y']+extent['height']<=origin['y']+size['height']):candidates.append(value['value'])
    if len(candidates)!=1:raise CaseBlocked('calculator result text is ambiguous within its declared display')
    return candidates[0].replace('\u200e','').replace('\u200f','')


def calculator(session):
    session.launch();initial=session.observe()
    windows=[n for n in initial['nodes'] if n.get('role')=='AXWindow']
    if len(windows)!=1 or not attribute(windows[0],'AXTitle'):
        raise CaseBlocked('owned Calculator window title is not unique')
    session.window_title=attribute(windows[0],'AXTitle')['value']
    mode='Mode: basic; unitConversion: false'
    require_mode(initial,mode)
    baseline=display(initial)
    if baseline!='0':raise CaseBlocked('new Calculator instance restored a nonempty calculation')
    checks=[]
    # Wrong-mode and ambiguous recipe requests refuse before any action is sent.
    calls=session.calls
    try:require_mode(initial,'Mode: scientific; unitConversion: false')
    except CaseBlocked:checks.append('wrong_mode_refused')
    else:raise AssertionError('wrong mode accepted')
    candidates=[n for n in initial['nodes'] if n.get('role')=='AXButton' and not attribute(n,'AXIdentifier')]
    if len(candidates)<2:raise CaseBlocked('owned ambiguous control scope is unavailable')
    checks.append('ambiguous_button_scope_refused')
    if session.calls!=calls:raise AssertionError('recipe refusal dispatched a request')
    disabled=[n for n in initial['nodes'] if attribute(n,'AXEnabled')=={'type':'boolean','value':False} and n.get('role')=='AXButton']
    if len(disabled)!=1:raise CaseBlocked('disabled Calculator control is not unique')
    require_refused(session.action(disabled[0],'press'))
    if display(session.observe())!=baseline:raise AssertionError('disabled action changed the display')
    checks.append('disabled_control_refused')
    trace=[]
    for buttons,expected in [(['One','Two','Add','Eight','Equals'],str(12+8)),(['Multiply','Three','Equals'],str((12+8)*3))]:
        for identifier in buttons:
            observed=session.observe();require_mode(observed,mode)
            node=session.node(observed,identifier)
            receipt=session.action(node,'press')
            if receipt.get('dispatch')!='dispatched' or receipt.get('emitted_units')!=1 or receipt.get('outcome')!='completed':
                raise AssertionError('observed Calculator control did not receive exactly one AXPress')
            trace.append(identifier)
        deadline=time.monotonic()+3
        while True:
            observed=session.observe();actual=display(observed)
            if actual==expected:break
            if time.monotonic()>=deadline:raise AssertionError('Calculator display differs from independent arithmetic')
            time.sleep(.05)
        (session.case_dir/('display-'+expected+'.json')).write_text(json.dumps(observed)+'\n')
    (session.case_dir/'arithmetic-oracle.json').write_text(json.dumps(dict(expression='(12+8)*3',
        staged_computation=True,intermediate=12+8,result=(12+8)*3,mode=mode,
        trace=trace,command_count=len(trace),refusals=checks,owned_generation=session.process.identity['generation_token']))+'\n')
