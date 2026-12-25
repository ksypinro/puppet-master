"""Owned live fault cuts; barriers delay real work and never manufacture receipts."""
import json
import shutil
import subprocess
import time
import uuid
from concurrent.futures import ThreadPoolExecutor
from macos_phase4_faults import await_barrier, release_barrier
from macos_phase4_live import attribute, CaseBlocked
from macos_phase4_positive import focus, wait_until, events_after, assert_no_effect, inputs, variant
from macos_phase4_refusals import require_refused


def configure_faults(session):
    session.fault_root=session.scratch/'fault-barriers'
    session.fault_root.mkdir(mode=0o700)
    session.fault_scope=session.scratch/'fault-scope.json'
    session.environment['MACOS_DRIVER_TEST_FAULT_SCOPE']=str(session.fault_scope)
    arm(session,'disabled')


def arm(session, point, deny_policy=False, exit_after_release=False):
    nonce=uuid.uuid4().hex
    scope=dict(schema='macos.driver.test_fault_scope',fixture_bundle=session.bundle,
               barrier_directory=str(session.fault_root),nonce=nonce,point=point,exit_after_release="true" if exit_after_release else "false",deny_policy="true" if deny_policy else "false")
    temporary=session.fault_scope.with_suffix('.pending')
    temporary.write_text(json.dumps(scope)+'\n');temporary.chmod(0o600)
    temporary.replace(session.fault_scope)
    (session.case_dir/('scope-'+nonce+'.json')).write_text(json.dumps(scope)+'\n')
    return nonce


def release(session,point,nonce):
    path=session.fault_root/(point+'.'+nonce+'.release')
    if not path.exists():release_barrier(session.fault_root,point,nonce)
    for item in session.fault_root.iterdir():
        if item.is_file() and not item.is_symlink():shutil.copy2(item,session.case_dir/item.name)


def execute_fault(session, observation, instance):
    if session.case_id=='A01-NEG-policy_denial':return policy_denial(session,observation,instance)
    if session.case_id=='A01-OP-cancel':return cancellation(session,instance)
    if session.case_id=='A01-OP-reconcile':return lost_acknowledgment(session,instance)
    if session.case_id=='A01-NEG-focus_geometry_interference':return interference(session,instance)
    if session.case_id=='A01-NEG-crash_after_possible_dispatch':
        from macos_phase4_recovery import crash_recovery
        return crash_recovery(session,instance)
    if session.case_id=='A01-NEG-cleanup_after_cancel':
        from macos_phase4_recovery import held_cleanup
        return held_cleanup(session,instance)
    raise CaseBlocked('no complete fault adapter')


def interference(session,instance):
    # Semantic insert rejects a changed receiver; the subsequent input cuts occur
    # after the worker has already prepared its sequence and geometry witness.
    observed=session.observe();text=session.node(observed,'fixture.text-view')
    focus(session,text,instance)
    current=attribute(text,'AXValue')['value']
    session.action(text,'select_range',range_start=0,range_length=0)
    session.command('focus_other',instance)
    wait_until(lambda:any(e['operation']=='interference' and e['value']=='focus_other' for e in session.events()))
    baseline=len(session.events())
    require_refused(session.action(text,'insert',delivery={'delivery':'semantic_ax','allow_foreground':True},
        text={'mode':'insert','mechanism':'selected_text','text':'must refuse','expected_current':current},range_start=0,range_length=0))
    assert_no_effect(events_after(session,baseline,instance))
    variant(session,'changed_text_receiver',baseline)
    for kind,command in [('key','focus_other'),('click','move_geometry')]:
        observed=session.observe()
        node=session.node(observed,'fixture.keyboard-input' if kind=='key' else 'fixture.pointer-pad')
        fields={'key':'return'}
        if kind=='key':focus(session,node,instance)
        else:
            position,size=attribute(node,'AXPosition'),attribute(node,'AXSize')
            fields=dict(button='left',click_count=1,geometry=dict(coordinate_space='desktop_points_top_left',
                geometry_generation=observed['generation'],x=position['x']+size['width']/2,y=position['y']+size['height']/2))
        nonce=arm(session,'input_prepared')
        with ThreadPoolExecutor(max_workers=1) as pool:
            pending=pool.submit(session.action,node,kind,**fields)
            try:
                entered=await_barrier(session.fault_root,'input_prepared',nonce,timeout=3)
                if not entered.get('action_id'):raise AssertionError('missing action-bound preparation barrier')
                baseline=len(session.events());session.command(command,instance)
                wait_until(lambda:any(e['operation']=='interference' and e['value']==command
                    for e in events_after(session,baseline,instance)))
                baseline=len(session.events())
            finally:release(session,'input_prepared',nonce)
            receipt=pending.result(timeout=8)
        require_refused(receipt)
        if receipt.get('cleanup')!='complete':raise AssertionError('prepared input cleanup was not complete')
        assert_no_effect(events_after(session,baseline,instance))
        variant(session,'changed_'+('key_receiver' if kind=='key' else 'geometry')+'_after_prepare',baseline)
        arm(session,'disabled')


def lost_acknowledgment(session,instance,cut='client_after_call',point='after_call'):
    baseline=len(session.events())
    text='K03 '+cut+' 😀'
    prepared=session.request('profile.native.prepare',dict(bundle_id=session.bundle,pid=session.process.pid,
        window_title='macOS Driver Fixture',text=text,destination='Fixture inbox',allow_foreground=True,
        allow_replace=True,idempotency_key='k03-prepare-'+cut))['result']
    key='k03-lost-submit-'+cut
    nonce=arm(session,point,exit_after_release=cut!='client_after_call')
    payload=dict(prepare_token=prepared['prepare_token'],allow_foreground=True,idempotency_key=key)
    envelope=dict(schema='macos.driver.request',schema_version=1,request_id=str(uuid.uuid4()),
                  operation='profile.native.submit',payload=payload)
    (session.case_dir/(cut+'-client.request.json')).write_text(json.dumps(envelope)+'\n')
    stdout=(session.case_dir/(cut+'-client.stdout.json')).open('wb')
    stderr=(session.case_dir/(cut+'-client.stderr.txt')).open('wb')
    child=subprocess.Popen([str(session.driver),'request','--stdin'],stdin=subprocess.PIPE,stdout=stdout,stderr=stderr,env=session.environment)
    try:
        child.stdin.write(json.dumps(envelope).encode());child.stdin.close()
        entered=await_barrier(session.fault_root,point,nonce,timeout=4)
        wait_until(lambda:len([e for e in session.events()[baseline:] if e['operation']=='acceptance'])==1)
        # Kill only this harness-owned CLI, after the native invocation and before
        # the worker reply. The app and its public receipt remain available.
        if child.poll() is not None:raise AssertionError('client exited before acknowledgment-loss cut')
        if cut=='client_after_call':
            child.terminate();child.wait(timeout=3)
        else:
            # The exact scoped driver process exits itself after release. No PID kill.
            release(session,point,nonce)
            child.wait(timeout=8)
    finally:
        release(session,point,nonce)
        if child.poll() is None:child.terminate();child.wait(timeout=3)
        stdout.close();stderr.close()
    exit_witness = dict(client_returncode=child.returncode)
    if cut!='client_after_call':
        exit_witness=json.loads((session.fault_root/(point+'.'+nonce+'.exiting')).read_text())
        for field in ('pid','process_start','action_id','nonce','point'):
            if exit_witness.get(field)!=entered.get(field): raise AssertionError('crash witness identity mismatch')
        if exit_witness.get('exit_code')!='86': raise AssertionError('missing process self-exit evidence')
        release(session,point,nonce)  # retain the exit witness alongside the barrier
    arm(session,'disabled')
    # Reconnect to the same journal after a service/worker exit; never resubmit.
    if cut!='client_after_call': session.observe()
    deadline=time.monotonic()+5
    while True:
        status=session.request('native.action.status',dict(idempotency_key=key))
        value=status.get('result',status)
        if value.get('report') is not None or value.get('stage') in {'complete','uncertain','dispatch_reported'} or (cut=='supervisor_before_receipt' and value.get('dispatch_permit_committed') is True):break
        if time.monotonic()>=deadline:raise AssertionError('lost response action did not reach durable status')
        time.sleep(.05)
    (session.case_dir/(cut+'-historical-before.json')).write_text(json.dumps(value,sort_keys=True)+'\n')
    invalid=session.request('native.action.reconcile',dict(idempotency_key=key,evidence_ids=['untrusted-private-oracle']),allow_error=True)
    if invalid.get('schema')!='macos.driver.error':raise AssertionError('invented evidence was trusted')
    public=session.request('profile.native.reconcile',dict(prepare_token=prepared['prepare_token']))['result']
    if public.get('state')!='accepted' or not public.get('evidence_ids'):raise AssertionError('public receipt did not establish causal acceptance')
    reconciled=session.request('native.action.reconcile',dict(idempotency_key=key,evidence_ids=public['evidence_ids']))['result']
    if reconciled.get('acceptance')!='accepted' or reconciled.get('recovery_fence_remains') is not False:
        raise AssertionError('trusted public receipt did not resolve recovery')
    after=session.request('native.action.status',dict(idempotency_key=key))
    after=after.get('result',after)
    if value.get('report')!=after.get('report'):raise AssertionError('reconciliation changed the historical dispatch report')
    submits=[e for e in session.events()[baseline:] if e['operation']=='submit']
    accepts=[e for e in session.events()[baseline:] if e['operation']=='acceptance']
    if len(submits)!=1 or submits[0]['value']!=text or len(accepts)!=1 or not public['acceptance_id'].endswith(accepts[0]['value']):
        raise AssertionError('independent commit count differs from public causal evidence')
    if entered['action_id']!=reconciled['action_id']:raise AssertionError('reconciled a different action')
    return dict(variant=cut, barrier=entered, exit_witness=exit_witness, historical_before=value, historical_after=after,
        reconciliation=reconciled, public_receipt=public, submits=len(submits), accepts=len(accepts), retried=False)


def cancellation(session,instance):
    from macos_phase4_refusals import payload
    for name,kind,point,prefix in [('before_permit','key','input_prepared',0),
        ('after_key_down','key','after_unit_0',1),('after_mouse_down','click','after_unit_1',2)]:
        observed=session.observe()
        node=session.node(observed,'fixture.keyboard-input' if kind=='key' else 'fixture.pointer-pad')
        fields={'key':'right'}
        if kind=='key':focus(session,node,instance)
        else:
            position,size=attribute(node,'AXPosition'),attribute(node,'AXSize')
            fields=dict(button='left',click_count=1,geometry=dict(coordinate_space='desktop_points_top_left',
                geometry_generation=observed['generation'],x=position['x']+size['width']/2,y=position['y']+size['height']/2))
        key='cancel-'+name
        action=payload(node,kind,key,**fields)
        action['delivery']={'delivery':'foreground_input','allow_foreground':True}
        baseline=len(session.events());nonce=arm(session,point)
        with ThreadPoolExecutor(max_workers=1) as pool:
            pending=pool.submit(session.request,'native.action',action)
            try:
                entered=await_barrier(session.fault_root,point,nonce,timeout=3)
                started_ns=time.monotonic_ns()
                started=time.monotonic()
                acknowledgement=session.request('native.action.cancel',dict(action_id=entered['action_id']))
                elapsed=time.monotonic()-started
            finally:release(session,point,nonce)
            receipt=pending.result(timeout=8)['result']
        arm(session,'disabled')
        (session.case_dir/(name+'-timing.json')).write_text(json.dumps(dict(cancel_ack_seconds=elapsed,acknowledgment=acknowledgement))+'\n')
        if receipt.get('outcome')!='cancelled' or receipt.get('emitted_units')!=prefix or receipt.get('cleanup')!='complete':
            raise AssertionError('cancellation did not preserve exact prefix and complete owned cleanup')
        if receipt.get('dispatch')!=('dispatched' if prefix else 'not_dispatched'):
            raise AssertionError('cancellation concealed a possible partial dispatch')
        if prefix==0:assert_no_effect(events_after(session,baseline,instance))
        elif kind=='key':
            wait_until(lambda:len([e for e in inputs(events_after(session,baseline,instance)) if e.get('type')==11 and e.get('key_code')==124])==1)
            events=inputs(events_after(session,baseline,instance))
            if len([e for e in events if e.get('type')==10 and e.get('key_code')==124])!=1:
                raise AssertionError('key down prefix was missing or repeated')
            if any(e['operation']=='keyboard_submit' for e in events_after(session,baseline,instance)):
                raise AssertionError('cancellation submitted a different action')
        else:
            wait_until(lambda:len([e for e in inputs(events_after(session,baseline,instance)) if e.get('type')==2])==1)
            if len([e for e in inputs(events_after(session,baseline,instance)) if e.get('type')==1])!=1:
                raise AssertionError('mouse down prefix was missing or repeated')
        if prefix:
            release_type=11 if kind=='key' else 2
            releases=[e for e in events_after(session,baseline,instance) if e['operation']=='input_event'
                and json.loads(e['value']).get('type')==release_type]
            if len(releases)!=1 or type(releases[0].get('monotonic_ns')) is not int:
                raise AssertionError('release timing lacks independent monotonic evidence')
            release_latency=(releases[0]['monotonic_ns']-started_ns)/1e9
            if not 0<=release_latency<=.250:raise AssertionError('owned release exceeded the frozen 250ms bound')
            (session.case_dir/(name+'-release.json')).write_text(json.dumps(dict(release_seconds=release_latency,
                cancel_started_ns=started_ns,release_event_sequence=releases[0]['sequence']))+'\n')
        if elapsed>.250:raise AssertionError('cancel acknowledgment exceeded the frozen 250ms bound')
        # Replaying the original key is a receipt read, including cancelled prefixes.
        settled=len(session.events())
        replay=session.request('native.action',action)
        historical=replay.get('historical_dispatch_receipt',replay.get('result',{}))
        for field in ('dispatch','outcome','cleanup','emitted_units'):
            if historical.get(field)!=receipt.get(field):raise AssertionError('cancelled receipt changed on replay')
        if inputs(events_after(session,settled,instance)):raise AssertionError('cancelled action replay emitted input')
        variant(session,name,baseline)


def policy_denial(session,observation,instance):
    # Exact fixture-only denial in an explicitly instrumented build. Production
    # builds cannot use the hook, and it cannot grant access to any application.
    node=session.node(observation,'fixture.text-view')
    baseline=len(session.events());arm(session,'disabled',deny_policy=True)
    refusal=session.request('native.observe',dict(bundle_id=session.bundle,pid=session.process.pid,
        include_values=True,max_nodes=1500,max_depth=24),allow_error=True)
    if refusal.get('result',{}).get('code')!='POLICY_DENIED':raise AssertionError('policy did not deny observation')
    routes=[('semantic_ax','press',{}),('foreground_input','key',{'key':'return'}),
            ('clipboard','paste',dict(range_start=0,range_length=0,text=dict(mode='paste',mechanism='clipboard_paste',
                clipboard_preservation='supported_best_effort',text='must refuse',expected_current=attribute(node,'AXValue')['value'])))]
    for delivery,kind,fields in routes:
        receipt=session.action(node,kind,delivery={'delivery':delivery,'allow_foreground':True},**fields)
        require_refused(receipt)
        if delivery=='semantic_ax' and receipt.get('error_code')!='POLICY_DENIED':raise AssertionError('semantic action bypassed host policy')
        assert_no_effect(events_after(session,baseline,instance))
        variant(session,delivery+'_denied',baseline)
    profile=session.request('profile.native.prepare',dict(bundle_id=session.bundle,pid=session.process.pid,
        window_title='macOS Driver Fixture',text='must refuse',destination='Fixture inbox',allow_foreground=True,
        allow_replace=True,idempotency_key='denied-profile'),allow_error=True)
    if profile.get('result',{}).get('code')!='POLICY_DENIED':raise AssertionError('profile bypassed host policy')
    assert_no_effect(events_after(session,baseline,instance))
    variant(session,'observation_and_profile_denied',baseline)
