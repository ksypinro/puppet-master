"""Owned-fixture refusal/replay checks using public driver results and model oracles."""
from macos_phase4_live import attribute, assert_effect, CaseBlocked
from macos_phase4_positive import assert_no_effect, events_after, wait_until


def payload(node, kind, idempotency_key, **fields):
    return dict(kind=kind,ref=node['ref'],idempotency_key=idempotency_key,timeout_ms=5000,
                delivery={'delivery':'semantic_ax','allow_foreground':True},**fields)


def require_refused(receipt):
    if receipt.get('dispatch')!='not_dispatched' or receipt.get('emitted_units',0)!=0:
        raise AssertionError('refusal did not prove zero dispatch')


def execute_refusal(session, observation, instance):
    case=session.case_id
    if case=='A01-NEG-incomplete_tree_ambiguity':
        baseline=len(session.events())
        for limits in [{'max_nodes':1,'max_depth':24}, {'max_nodes':1500,'max_depth':1}]:
            partial=session.request('native.observe',dict(bundle_id=session.bundle,pid=session.process.pid,
                include_values=True,**limits))['result']
            if partial.get('coverage',{}).get('verdict')!='incomplete' or not partial['coverage']['truncation_reasons']:
                raise AssertionError('truncated observation claimed complete coverage')
            # A target outside the visited subtree must never become a unique match.
            try: resolve_unique_label(partial,'Duplicate')
            except CaseBlocked: pass
            else: raise AssertionError('partial tree authorized a label match')
        fresh=session.observe()
        matches=[n for n in fresh['nodes'] if any(attribute(n,a)=={'type':'string','value':'Duplicate'}
                  for a in ('AXTitle','AXDescription'))]
        if len(matches)!=2: raise AssertionError('complete tree did not expose both duplicate targets')
        try: resolve_unique_label(fresh,'Duplicate')
        except CaseBlocked: pass
        else: raise AssertionError('ambiguous full tree authorized a label match')
        assert_no_effect(events_after(session,baseline,instance))
        return
    if case=='A01-NEG-same_instance_replaced':
        old=session.node(observation,'fixture.apply')
        baseline=len(session.events())
        session.command('replace_control',instance)
        def ready():
            events=events_after(session,baseline,instance)
            replacements=[e for e in events if e['operation']=='control_replaced']
            return replacements and any(e['operation']=='control_ready' and e['value']==replacements[-1]['value'] for e in events)
        wait_until(ready)
        baseline=len(session.events())
        receipt=session.action(old,'press')
        require_refused(receipt)
        if receipt.get('error_code')!='STALE_REFERENCE':
            raise AssertionError('replaced control was not identified as stale')
        assert_no_effect(events_after(session,baseline,instance))
        fresh=session.observe()
        new=session.node(fresh,'fixture.apply')
        if old['ref']['process_generation']!=new['ref']['process_generation']:
            raise AssertionError('replacement test restarted the application')
        return
    if case=='A01-NEG-disabled_readonly_secure':
        for identifier,kind,fields in [
            ('fixture.disabled-field','press',{}),
            ('fixture.read-only','replace',{'text':{'mode':'replace','mechanism':'accessibility_value','expected_current':'Read only fixture content','text':'must refuse'}}),
            ('fixture.secure','replace',{'text':{'mode':'replace','mechanism':'accessibility_value','expected_current':'synthetic unknown baseline','text':'must refuse'}}),
            ('fixture.secure','insert',{'text':{'mode':'insert','mechanism':'selected_text','expected_current':'synthetic unknown baseline','text':'must refuse'},'range_start':0,'range_length':0})]:
            observation=session.observe();node=session.node(observation,identifier)
            if identifier=='fixture.secure':
                values=[a for a in node['attributes'] if a['name']=='AXValue']
                if not values or any(a.get('value') is not None or a['availability']!='redacted' for a in values):
                    raise AssertionError('secure field value was not affirmatively redacted')
            baseline=len(session.events())
            require_refused(session.action(node,kind,**fields))
            assert_no_effect(events_after(session,baseline,instance))
        return
    if case=='A01-NEG-duplicate_key_changed_payload':
        node=session.node(observation,'fixture.apply');key='phase4-once-only'
        original=payload(node,'press',key)
        baseline=len(session.events())
        first=session.request('native.action',original)['result']
        if first.get('dispatch')!='dispatched':raise AssertionError('initial press not dispatched')
        def committed():
            assert_effect(session.events(),baseline,'apply','1',instance);return True
        wait_until(committed)
        response=session.request('native.action',original)
        replay=response.get('result',response)
        historical=replay.get('historical_dispatch_receipt',replay)
        if historical.get('dispatch')!=first.get('dispatch') or historical.get('emitted_units')!=first.get('emitted_units'):
            raise AssertionError('replay changed the immutable original dispatch receipt')
        changed=payload(node,'ensure_boolean',key,expected_boolean=False,boolean_value=True)
        conflict=session.request('native.action',changed,allow_error=True)
        if conflict.get('result',{}).get('code')!='IDEMPOTENCY_CONFLICT':
            raise AssertionError('changed payload reused the original key')
        assert_effect(session.events(),baseline,'apply','1',instance)
        return
    if case=='A01-NEG-unsupported_optional_input_variants':
        node=session.node(observation,'fixture.pointer-pad')
        position,size=attribute(node,'AXPosition'),attribute(node,'AXSize')
        if not position or not size:raise CaseBlocked('pointer geometry unavailable')
        geometry=dict(coordinate_space='desktop_points_top_left',geometry_generation=observation['generation'],
                      x=position['x']+size['width']/2,y=position['y']+size['height']/2)
        cases=[dict(button='middle',click_count=1),dict(button='left',click_count=3),
               dict(button='left',click_count=1,modifiers=['command']),
               dict(button='left',click_count=1,duration_ms=1000),
               dict(button='left',click_count=1,geometry=dict(geometry,coordinate_space='relative')),
               dict(kind='pinch',touches=2)]
        for i,fields in enumerate(cases):
            action=payload(node,'click','unsupported-'+str(i));action['delivery']={'delivery':'foreground_input','allow_foreground':True}
            action.update(geometry=geometry,**fields) if 'geometry' not in fields else action.update(fields)
            baseline=len(session.events())
            response=session.request('native.action',action,allow_error=True)
            if response.get('schema')!='macos.driver.error' or response.get('result',{}).get('code')!='INVALID_REQUEST':
                raise AssertionError('unsupported variant was not rejected by strict decoding')
            assert_no_effect(events_after(session,baseline,instance))
        return
    raise CaseBlocked('no complete refusal adapter for this case')


def resolve_unique_label(observation, label):
    """Harness selection policy: never infer uniqueness from an incomplete page."""
    coverage=observation.get('coverage',{})
    nodes=observation.get('nodes',[])
    if coverage.get('verdict')!='unique' or coverage.get('truncation_reasons') or any(n.get('continuation_token') for n in nodes):
        raise CaseBlocked('label uniqueness requires complete bounded coverage')
    matches=[n for n in nodes if any(attribute(n,a)=={'type':'string','value':label} for a in ('AXTitle','AXDescription'))]
    if len(matches)!=1 or not matches[0].get('ref'):
        raise CaseBlocked('label is absent, ambiguous or lacks issued authority')
    return matches[0]
