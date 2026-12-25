"""Eight owned AppKit menu/sheet variants; import never launches UI.

Only public AX observations choose a command or confirm a modal result. App-local
records independently check exact callback identity and count. An unconfirmed
callback is terminal for this adapter: observe, report uncertainty, never retry.
"""
import json
import time
from concurrent.futures import ThreadPoolExecutor

from macos_phase4_live import attribute, CaseBlocked, OracleIncomplete
from macos_phase4_positive import wait_until, events_after, inputs
from macos_phase4_refusals import require_refused

OWNER_TITLE = 'macOS Driver Fixture'
DELIVERY = dict(delivery='semantic_ax', allow_foreground=True)


def json_attribute(node, name):
    value = attribute(node, name)
    if not value or value.get('type') != 'string':
        raise OracleIncomplete('missing public menu/modal identity: ' + name)
    result = json.loads(value['value'])
    if not isinstance(result, dict):
        raise OracleIncomplete('malformed public menu/modal identity')
    return result


def continuity(observation):
    if observation.get('coverage', {}).get('verdict') != 'unique' or not observation.get('window_witness'):
        raise CaseBlocked('menu scope lacks complete observation or retained window identity')
    refs = [n['ref'] for n in observation['nodes'] if n.get('ref')]
    if not refs:
        raise CaseBlocked('no issued references in menu scope')
    scopes = {tuple(r[k] for k in ('producer_id', 'session_epoch', 'worker_epoch', 'process_generation', 'window_token')) for r in refs}
    if len(scopes) != 1:
        raise OracleIncomplete('mixed menu window scopes')
    # Tokens rotate per observation; retained witnesses establish window continuity.
    return next(iter(scopes))[:-1] + (observation['window_witness'],)


def require_menu_ancestry(observation, item, owner, chain):
    nodes = {n.get('token'): n for n in observation['nodes'] if n.get('token')}
    if len(nodes) != len(observation['nodes']):
        raise CaseBlocked('missing or duplicate public ancestry tokens')
    ancestors = []
    seen = {item['token']}
    current = item
    for _ in range(24):
        parent = current.get('parent_token')
        if not parent:
            break
        if parent in seen or parent not in nodes:
            raise CaseBlocked('incomplete or cyclic menu ancestry')
        seen.add(parent); current = nodes[parent]; ancestors.append(current)
    else:
        raise CaseBlocked('menu ancestry exceeded its bound')
    root = item['ref']['window_token']
    if current.get('token') != root or not any(n.get('role') == 'AXMenu' for n in ancestors):
        raise CaseBlocked('menu command is not in its observed window/menu ancestry')
    scope = chain.split('/')[0]
    if not any(attribute(n, 'AXIdentifier') == dict(type='string', value='fixture.menu.' + scope) for n in ancestors):
        raise CaseBlocked('menu item belongs to another popup scope')
    if chain.endswith('/nested') and not any(n.get('role') == 'AXMenuItem' and
            json_attribute(n, 'AXHelp') == dict(owner=owner, chain=scope, command='open_nested') for n in ancestors):
        raise CaseBlocked('nested item lacks the expected observed submenu owner')


def resolve_item(observation, owner, chain, command, expected_identity=None):
    identity = continuity(observation)
    if expected_identity is not None and identity != expected_identity:
        raise CaseBlocked('menu owner window changed')
    matches = []
    for node in observation['nodes']:
        if node.get('role') not in ('AXMenuItem', 'AXMenuBarItem'):
            continue
        help_value = attribute(node, 'AXHelp')
        if not help_value or help_value.get('type') != 'string':
            continue
        try:
            metadata = json.loads(help_value['value'])
        except ValueError:
            continue
        if metadata == dict(owner=owner, chain=chain, command=command):
            matches.append(node)
    if len(matches) != 1 or not matches[0].get('ref'):
        raise CaseBlocked('menu command is absent or ambiguous within its exact public chain')
    require_menu_ancestry(observation, matches[0], owner, chain)
    return matches[0]


def confirmed_call(receipt):
    if receipt.get('dispatch') != 'dispatched' or receipt.get('outcome') != 'completed' \
            or receipt.get('cleanup') != 'not_required' or receipt.get('emitted_units') != 1:
        raise AssertionError('menu/modal invocation uncertain; stop without retry')
    if receipt.get('verification') != 'unverified':
        raise AssertionError('generic callback incorrectly asserted application completion')


def check_commits(events, operation, expected):
    actual = [e['value'] for e in events if e['operation'] == operation]
    if actual != expected:
        raise AssertionError('independent callback identity/count differs from the requested command')


def await_modal(observe, owner, sheet, expected_identity, timeout=2, clock=time.monotonic):
    """No mutation/retry callback exists in this bounded postcondition loop."""
    if not 0 < timeout <= 5:
        raise ValueError('invalid modal observation budget')
    deadline = clock() + timeout
    for _ in range(20):
        if clock() >= deadline:
            return 'unconfirmed'
        observation, state = observe()
        if clock() >= deadline:
            return 'unconfirmed'
        if continuity(observation) != expected_identity or state.get('owner') != owner or state.get('sheet') != sheet:
            return 'identity_changed'
        if state.get('state') == 'dismissed':
            return 'dismissed'
        if state.get('state') not in ('visible', 'pending'):
            return 'unconfirmed'
        time.sleep(.05)
    return 'unconfirmed'


def execute_menu(session, instance):
    from macos_phase4_fault_cases import arm, release
    from macos_phase4_faults import await_barrier
    session.window_title = OWNER_TITLE
    trace = []

    def record(name, baseline, **details):
        trace.append(dict(variant=name, **details))
        (session.case_dir / 'menu-trace.json').write_text(json.dumps(trace, indent=2) + '\n')
        session.variants.append(dict(variant=name, status='pass', oracle_independent=True,
            artifact_paths=['oracle.jsonl', 'menu-trace.json'], baseline_sequence=baseline,
            observed_sequence=len(session.events())))

    def command(kind):
        baseline = len(session.events()); identifier = session.command(kind, instance)
        wait_until(lambda: any(e['operation'] == 'menu_command' and e['value'] == identifier
                              for e in events_after(session, baseline, instance)))

    def public_state():
        session.window_title = OWNER_TITLE
        observation = session.observe()
        return observation, json_attribute(session.node(observation, 'fixture.menu.state'), 'AXValue')

    initial, state = public_state(); owner_identity = continuity(initial)
    owner_generation = state.get('window_generation')
    if state.get('owner') != instance:
        raise CaseBlocked('menu fixture owner marker mismatch')

    def open_menu(scope, context=False):
        observation, _ = public_state()
        if continuity(observation) != owner_identity:
            raise CaseBlocked('menu owner was replaced')
        popup = session.node(observation, 'fixture.menu.' + scope)
        if context:
            baseline = len(session.events())
            position = attribute(popup, 'AXPosition'); size = attribute(popup, 'AXSize')
            receipt = session.action(popup, 'click', button='right', click_count=1,
                geometry=dict(coordinate_space='desktop_points_top_left', geometry_generation=observation['generation'],
                    x=position['x'] + size['width']/2, y=position['y'] + size['height']/2))
            if receipt.get('dispatch') != 'dispatched' or receipt.get('emitted_units') != 3 or receipt.get('outcome') != 'completed' or receipt.get('cleanup') != 'complete':
                raise AssertionError('context-menu opening is uncertain')
            wait_until(lambda: any(e.get('type') == 4 for e in inputs(events_after(session, baseline, instance))))
            buttons = [e['type'] for e in inputs(events_after(session, baseline, instance)) if e.get('type') in (1, 2, 3, 4)]
            if buttons != [3, 4]:
                raise AssertionError('context route did not deliver exactly one right click')
        else:
            confirmed_call(session.action(popup, 'press', delivery=DELIVERY))

    def choose(chain, command_name, expected_enabled=True):
        observation, _ = public_state()
        item = resolve_item(observation, instance, chain, command_name, owner_identity)
        if attribute(item, 'AXEnabled') != dict(type='boolean', value=expected_enabled):
            raise CaseBlocked('menu enabled state differs from fixture requirement')
        receipt = session.action(item, 'menu', delivery=DELIVERY)
        if expected_enabled: confirmed_call(receipt)
        else: require_refused(receipt)
        return receipt

    def commits(baseline, expected):
        wait_until(lambda: len([e for e in events_after(session, baseline, instance) if e['operation'] == 'menu_commit']) >= len(expected))
        check_commits(events_after(session, baseline, instance), 'menu_commit', expected)

    baseline = len(session.events())
    for scope, context in [('left', False), ('context', True)]:
        open_menu(scope, context)
        choose(scope, 'open_nested')
        choose(scope + '/nested', scope + '.run')
    commits(baseline, ['left.run', 'context.run'])
    record('nested_menu', baseline, commands=['left.run', 'context.run'], context_route='right_single')

    baseline = len(session.events())
    for scope in ('left', 'right'):
        open_menu(scope); choose(scope, scope + '.duplicate')
    commits(baseline, ['left.duplicate', 'right.duplicate'])
    record('scoped_duplicate_label', baseline, commands=['left.duplicate', 'right.duplicate'])

    open_menu('left'); baseline = len(session.events())
    refusal = choose('left', 'forbidden', False)
    check_commits(events_after(session, baseline, instance), 'menu_commit', [])
    if inputs(events_after(session, baseline, instance)):
        raise AssertionError('disabled semantic item emitted input')
    record('disabled_item', baseline, receipt=refusal)
    # Choose a known owned command to close this menu, never synthesize Escape.
    choose('left', 'left.duplicate')

    def prepare_sheet(mode):
        command('menu_' + mode); open_menu('left'); choose('left', 'open_sheet')
        observed_state = {}
        def ready():
            observation, current = public_state()
            if current.get('state') == 'visible' and current.get('sheet'):
                observed_state.update(state=current, observation=observation); return True
            return False
        wait_until(ready)
        state = observed_state['state']; observation = observed_state['observation']
        # AppKit can expose a sheet under its owner or as a selected AX window.
        # Select the read scope before dispatch, never retry against a different scope.
        if observation.get('selected_window') is not True:
            session.window_title = 'Owned menu sheet ' + state['sheet']
            observation = session.observe()
        sheet_node = session.node(observation, 'fixture.menu.sheet')
        if observation.get('selected_window') is not True or sheet_node.get('role') != 'AXSheet' \
                or json_attribute(sheet_node, 'AXHelp') != dict(owner=instance, sheet=state['sheet']):
            raise CaseBlocked('selected owned sheet identity is unavailable')
        return sheet_node, state['sheet']

    def modal(node):
        return session.action(node, 'modal', modal_action='dismiss', delivery=DELIVERY)

    def verify_modal_events(baseline, sheet, committed):
        events = events_after(session, baseline, instance)
        if inputs(events):
            raise AssertionError('semantic modal action emitted unexpected input')
        for operation, count in [('modal_received', 1), ('modal_commit', int(committed))]:
            records = [json.loads(e['value']) for e in events if e['operation'] == operation]
            if records != [dict(sheet=sheet, action='dismiss')] * count:
                raise AssertionError('modal callback identity/count mismatch')

    for name, mode in [('owned_dismiss', 'normal'), ('delayed_callback', 'delayed')]:
        node, sheet = prepare_sheet(mode); baseline = len(session.events())
        receipt = modal(node); confirmed_call(receipt)
        outcome = await_modal(public_state, instance, sheet, owner_identity)
        if outcome != 'dismissed':
            raise AssertionError('owned modal dismissal not established by fresh public state')
        verify_modal_events(baseline, sheet, True)
        if mode == 'delayed':
            events = events_after(session, baseline, instance)
            received = next(e['monotonic_ns'] for e in events if e['operation'] == 'modal_received')
            committed = next(e['monotonic_ns'] for e in events if e['operation'] == 'modal_commit')
            if committed - received < 450_000_000:
                raise AssertionError('delayed variant did not exercise an asynchronous callback')
        record(name, baseline, receipt=receipt, sheet=sheet, public_outcome=outcome)

    node, sheet = prepare_sheet('normal'); baseline = len(session.events()); nonce = arm(session, 'before_call')
    with ThreadPoolExecutor(max_workers=1) as executor:
        pending = executor.submit(modal, node)
        try:
            entered = await_barrier(session.fault_root, 'before_call', nonce, timeout=3)
            session.request('native.action.cancel', dict(action_id=entered['action_id']))
        finally:
            release(session, 'before_call', nonce)
        receipt = pending.result(timeout=8)
    arm(session, 'disabled'); require_refused(receipt)
    if receipt.get('outcome') != 'cancelled' or any(e['operation'].startswith('modal_') for e in events_after(session, baseline, instance)):
        raise AssertionError('cancel-before-invocation produced a callback')
    record('cancel', baseline, receipt=receipt, sheet=sheet)
    # The cancelled invocation was affirmatively not dispatched. Dismiss explicitly
    # using a newly observed exact reference, not an idempotency-key retry.
    session.window_title = OWNER_TITLE; observation = session.observe()
    if observation.get('selected_window') is not True:
        session.window_title = 'Owned menu sheet ' + sheet; observation = session.observe()
    confirmed_call(modal(session.node(observation, 'fixture.menu.sheet')))
    if await_modal(public_state, instance, sheet, owner_identity) != 'dismissed':
        raise AssertionError('cancelled owned sheet cleanup is unconfirmed')

    open_menu('left'); observation, _ = public_state()
    stale = resolve_item(observation, instance, 'left', 'left.duplicate', owner_identity)
    baseline = len(session.events()); command('menu_replace_window')
    refusal = session.action(stale, 'menu', delivery=DELIVERY); require_refused(refusal)
    fresh, state = public_state()
    replacements = [json.loads(e['value']) for e in events_after(session, baseline, instance) if e['operation'] == 'window_replaced']
    if replacements != [dict(old=owner_generation, new=state.get('window_generation'))] or state.get('window_generation') == owner_generation:
        raise AssertionError('private window replacement evidence does not match public identity')
    if continuity(fresh) == owner_identity or state.get('owner') != instance:
        raise AssertionError('owned window was not replaced')
    check_commits(events_after(session, baseline, instance), 'menu_commit', [])
    record('stale_window', baseline, receipt=refusal)
    owner_identity = continuity(fresh)

    # Last variant: genuine AX callback return, deliberately withheld app completion.
    # No new action follows an unconfirmed modal callback.
    node, sheet = prepare_sheet('unknown'); baseline = len(session.events())
    receipt = modal(node); confirmed_call(receipt)
    outcome = await_modal(public_state, instance, sheet, owner_identity)
    if outcome != 'unconfirmed':
        raise AssertionError('withheld callback completion did not retain uncertainty')
    verify_modal_events(baseline, sheet, False)
    record('unknown_callback', baseline, receipt=receipt, sheet=sheet, public_outcome=outcome, retried=False)
