"""Positive adapters: public driver requests plus independent app-local evidence only."""
import json
import time
from macos_phase4_live import attribute, assert_effect, CaseBlocked, OracleIncomplete


def wait_until(check, timeout=3):
    deadline=time.monotonic()+timeout
    while True:
        try:
            value=check()
            if value:
                return value
        except (AssertionError, OracleIncomplete):
            if time.monotonic()>=deadline: raise
        if time.monotonic()>=deadline:
            raise OracleIncomplete('independent fixture evidence did not settle')
        time.sleep(.025)


def events_after(session, baseline, instance):
    events=session.events()
    if baseline<0 or baseline>len(events): raise OracleIncomplete('invalid baseline')
    suffix=events[baseline:]
    if any(e.get('instance_id')!=instance for e in suffix):
        raise AssertionError('event belongs to another window instance')
    return suffix


def inputs(events):
    return [json.loads(e['value']) for e in events if e['operation']=='input_event']


def require_receipt(receipt, units=None, verified=False, allow_already_satisfied=False):
    if allow_already_satisfied and receipt.get("dispatch")=="not_dispatched" and receipt.get("outcome")=="already_satisfied" and receipt.get("verification")=="verified" and receipt.get("emitted_units")==0:
        return
    if receipt.get('dispatch')!='dispatched' or receipt.get('outcome') not in {'completed','unknown'}:
        raise AssertionError('action has no affirmative dispatch receipt')
    if units is not None and receipt.get('emitted_units')!=units:
        raise AssertionError('unexpected emitted prefix')
    if verified and receipt.get('verification')!='verified':
        raise AssertionError('semantic postcondition unverified')


def variant(session, name, baseline):
    session.variants.append({'variant':name,'status':'pass','oracle_independent':True,
        'artifact_paths':['oracle.jsonl'],'baseline_sequence':baseline,'observed_sequence':len(session.events())})


def assert_no_effect(events):
    if any(e['operation'] not in {'instance','focus','text_selection','viewport','control_ready'} for e in events):
        raise AssertionError('refusal emitted input or changed the model')


def focus(session, node, instance):
    baseline=len(session.events())
    require_receipt(session.action(node,'focus',delivery={'delivery':'semantic_ax','allow_foreground':True}),verified=True,allow_already_satisfied=True)
    identifier=attribute(node,'AXIdentifier')['value']
    # A previous focus event is valid only if the current control was already focused.
    # When focus changes a new app-local observation must follow the dispatch baseline.
    def check():
        events=session.events()[baseline:]
        candidates=[e for e in events if e['operation']=='focus']
        return candidates and candidates[-1].get('control_id')==identifier and candidates[-1]['instance_id']==instance
    wait_until(check)
    return baseline


def execute_positive(session, observation, instance, operation):
    if operation=='clipboard_paste':
        return clipboard(session, observation, instance)
    if operation=='foreground_move_click':
        return pointer(session, instance)
    if operation=='key_hotkey':
        return keyboard(session, instance)
    node=session.node(observation,'fixture.text-view')
    focus(session,node,instance)
    if operation=='focus': return
    baseline=len(session.events())
    require_receipt(session.action(node,'select_range',range_start=1,range_length=3),verified=True)
    def check():
        events=events_after(session,baseline,instance)
        selections=[e for e in events if e['operation']=='text_selection' and e.get('control_id')=='fixture.text-view']
        return selections and selections[-1]['value']=='1:3'
    wait_until(check)
    if any(e['operation']=='model_text_changed' for e in events_after(session,baseline,instance)):
        raise AssertionError('range selection changed the text model')


def pointer(session, instance):
    for name,button,count,units,effect in [('move',None,None,1,None),('left_single','left',1,3,'pointer_single'),
                                          ('left_double','left',2,6,'pointer_double'),('right_single','right',1,3,'pointer_right')]:
        observation=session.observe();node=session.node(observation,'fixture.pointer-pad')
        position,size=attribute(node,'AXPosition'),attribute(node,'AXSize')
        if not position or not size: raise CaseBlocked('pointer pad lacks AX geometry')
        geometry={'coordinate_space':'desktop_points_top_left','geometry_generation':observation['generation'],
            'x':position['x']+size['width']/2,'y':position['y']+size['height']/2}
        baseline=len(session.events())
        receipt=session.action(node,'move' if name=='move' else 'click',geometry=geometry,
                               **({} if name=='move' else {'button':button,'click_count':count}))
        require_receipt(receipt,units)
        if name=='move':
            wait_until(lambda:any(e.get('type')==5 for e in inputs(events_after(session,baseline,instance))))
            models=[e for e in events_after(session,baseline,instance) if e['operation'].startswith('pointer_')]
            if models: raise AssertionError('pointer move changed model')
        else:
            def check():
                events=session.events();assert_effect(events,baseline,effect,'accepted',instance);return True
            wait_until(check)
            received=inputs(events_after(session,baseline,instance))
            downs=[e for e in received if e.get('type')==(3 if button=='right' else 1)]
            ups=[e for e in received if e.get('type')==(4 if button=='right' else 2)]
            expected=[1,2] if count==2 else [1]
            if [e.get('click_count') for e in downs]!=expected or [e.get('click_count') for e in ups]!=expected:
                raise AssertionError('app input ledger lacks exact click states and balanced prefix')
        variant(session,name,baseline)
        # Separate gestures by the system's double-click interval plus margin.
        time.sleep(.7)


def keyboard(session, instance):
    for name,kind,key,modifiers,code,units in [('named_key','key','return',[],36,2),
        ('physical_key','key','physical:36',[],36,2),('modifier_hotkey','hotkey','left',['command','shift'],123,6)]:
        observation=session.observe();node=session.node(observation,'fixture.keyboard-input');focus(session,node,instance)
        baseline=len(session.events())
        require_receipt(session.action(node,kind,key=key,**({'modifiers':modifiers} if modifiers else {})),units)
        def check():
            received=inputs(events_after(session,baseline,instance))
            downs=[e for e in received if e.get('type')==10 and e.get('key_code')==code]
            ups=[e for e in received if e.get('type')==11 and e.get('key_code')==code]
            return len(downs)==len(ups)==1
        wait_until(check)
        if name=='modifier_hotkey':
            keydown=next(e for e in inputs(events_after(session,baseline,instance)) if e.get('type')==10 and e.get('key_code')==code)
            if keydown.get('flags',0)&((1<<20)|(1<<17))!=((1<<20)|(1<<17)):
                raise AssertionError('receiver did not get declared modifier flags')
        else:
            wait_until(lambda:len([e for e in events_after(session,baseline,instance) if e['operation']=='keyboard_submit'])==1)
        variant(session,name,baseline)
    observation=session.observe();node=session.node(observation,'fixture.keyboard-input');focus(session,node,instance)
    baseline=len(session.events());receipt=session.action(node,'key',key='logical-unsupported-key')
    if receipt.get('dispatch')!='not_dispatched': raise AssertionError('unknown key reached dispatch')
    assert_no_effect(events_after(session,baseline,instance));variant(session,'unknown_key_refusal',baseline)
    observation=session.observe();old=session.node(observation,'fixture.keyboard-input');focus(session,old,instance)
    focus(session,session.node(observation,'fixture.draft'),instance)
    baseline=len(session.events());receipt=session.action(old,'key',key='return')
    if receipt.get('dispatch')!='not_dispatched': raise AssertionError('changed keyboard receiver reached dispatch')
    assert_no_effect(events_after(session,baseline,instance));variant(session,'receiver_changed_refusal',baseline)


def clipboard_snapshot(session, instance):
    baseline=len(session.events());command_id=session.command('snapshot_clipboard',instance)
    def check():
        matches=[json.loads(e['value']) for e in events_after(session,baseline,instance)
                 if e['operation']=='clipboard_snapshot' and json.loads(e['value']).get('command_id')==command_id]
        if len(matches)>1: raise AssertionError('clipboard snapshot command executed twice')
        return matches[0] if matches else None
    result=wait_until(check)
    if result.get('complete') is not True:
        raise CaseBlocked('clipboard oracle lacks a complete stable supported inventory; original clipboard preserved')
    return result


def clipboard(session, observation, instance):
    from macos_phase4_live import assert_text_effect
    node=session.node(observation,'fixture.text-view');current=attribute(node,'AXValue')
    if not current or current.get('type')!='string':raise CaseBlocked('text baseline unavailable')
    require_receipt(session.action(node,'replace',text={'mode':'replace','mechanism':'accessibility_value',
        'text':'Draft','expected_current':current['value']}),verified=True)
    focus(session,node,instance)
    require_receipt(session.action(node,'select_range',range_start=5,range_length=0),verified=True)
    before=clipboard_snapshot(session,instance)
    baseline=len(session.events());text=' paste\n😀 e\u0301 مرحبا'
    receipt=session.action(node,'paste',delivery={'delivery':'clipboard','allow_foreground':True},range_start=5,range_length=0,
        text={'mode':'paste','mechanism':'clipboard_paste','clipboard_preservation':'supported_best_effort',
              'expected_current':'Draft','text':text})
    require_receipt(receipt,4)
    if receipt.get('cleanup')!='complete':raise AssertionError('clipboard/input cleanup did not complete')
    expected='Draft'+text
    def confirmed():
        assert_text_effect(session.events(),baseline,expected,len(expected.encode('utf-16-le'))//2,instance);return True
    wait_until(confirmed)
    after=clipboard_snapshot(session,instance)
    if before['items']!=after['items']:raise AssertionError('supported clipboard representations did not restore exactly')
