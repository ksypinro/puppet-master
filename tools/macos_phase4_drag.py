"""Owned standard-drag variants. Import is inert; live execution needs explicit scope.

A delivery receipt never proves a drop. Public board state and independent app-local
input/model records establish effects. Interruption never replays the gesture.
"""
import hashlib
import json
import math
import subprocess
import uuid
from concurrent.futures import ThreadPoolExecutor

from macos_phase4_live import attribute, CaseBlocked, OracleIncomplete
from macos_phase4_positive import wait_until, events_after, inputs
from macos_phase4_refusals import require_refused

TOTAL_UNITS = 6  # Public default: move, down, three bounded drag moves, up.


def point(node, generation):
    position, size = attribute(node, 'AXPosition'), attribute(node, 'AXSize')
    if not position or not size or position.get('type') != 'point' or size.get('type') != 'size':
        raise CaseBlocked('drag endpoint has no public geometry')
    values = [position.get('x'), position.get('y'), size.get('width'), size.get('height')]
    if any(type(v) not in (int, float) or not math.isfinite(v) for v in values) or min(values[2:]) <= 0:
        raise CaseBlocked('invalid drag endpoint bounds')
    return dict(ref=node['ref'], geometry=dict(coordinate_space='desktop_points_top_left',
        geometry_generation=generation, x=values[0]+values[2]/2, y=values[1]+values[3]/2))


def drag_payload(observation, source, destination):
    if observation.get('coverage', {}).get('verdict') != 'unique' or observation.get('selected_window') is not True:
        raise CaseBlocked('drag requires complete selected-window evidence')
    fields = ('producer_id', 'session_epoch', 'worker_epoch', 'process_generation', 'window_token')
    if any(source['ref'][k] != destination['ref'][k] for k in fields):
        raise CaseBlocked('drag endpoints have different authority')
    return dict(kind='drag', ref=source['ref'], idempotency_key=str(uuid.uuid4()), timeout_ms=5000,
        delivery=dict(delivery='foreground_input', allow_foreground=True),
        source=point(source, observation['generation']), destination=point(destination, observation['generation']))


def check_receipt(receipt, prefix, cancelled=False, unknown=False):
    if receipt.get('emitted_units') != prefix or receipt.get('dispatch') != ('dispatched' if prefix else 'not_dispatched'):
        raise AssertionError('drag receipt lost its exact delivered prefix')
    allowed_verification = {'unverified', 'unknown'} if cancelled and prefix == 0 else {'unverified'}
    if receipt.get('cleanup') != 'complete' or receipt.get('verification') not in allowed_verification:
        raise AssertionError('drag cleanup incomplete or receipt claimed application acceptance')
    expected = 'unknown' if unknown else ('cancelled' if cancelled and prefix < TOTAL_UNITS else 'completed')
    if receipt.get('outcome') != expected:
        raise AssertionError('unexpected drag outcome; stop without retry')


def validate_model(state, events, prefix, expected_effect=None):
    """Match public model to private commit/release evidence, including partial drops."""
    if state.get('card') != 'A' or state.get('active') is not False or type(state.get('effects')) is not int \
            or state['effects'] not in (0, 1) or state.get('location') != ('B' if state['effects'] else 'A'):
        raise AssertionError('drag public model is inconsistent or still holds input')
    commits = [json.loads(e['value']) for e in events if e['operation'] == 'drop_commit']
    if commits != [dict(card='A', destination='B', attempt=state['attempt'])] * state['effects']:
        raise AssertionError('missing, duplicate or wrong-destination drop')
    private = [json.loads(e['value']) for e in events if e['operation'] == 'drag_model']
    if not private or private[-1] != state:
        raise AssertionError('public state disagrees with independent drag model')
    buttons = [e['type'] for e in inputs(events) if e.get('type') in (1, 2, 3, 4)]
    expected_buttons = [1, 2] if prefix >= 2 else []
    if buttons != expected_buttons or state.get('downs') != int(prefix >= 2) or state.get('releases') != int(prefix >= 2):
        raise AssertionError('drag did not release exactly its owned left-button press')
    if prefix == TOTAL_UNITS and expected_effect is not None:
        releases = [json.loads(e['value']) for e in events if e['operation'] == 'drag_release']
        if releases != [dict(attempt=state['attempt'], inside_destination=True)]:
            raise AssertionError('full drag did not reach the intended destination')
        rejected = [json.loads(e['value']) for e in events if e['operation'] == 'drop_rejected']
        if rejected != ([dict(card='A', attempt=state['attempt'])] if expected_effect == 0 else []):
            raise AssertionError('destination rejection was not independently observed')
    if expected_effect is not None and state['effects'] != expected_effect:
        raise AssertionError('drag model effect differs from expected destination acceptance')


def execute_drag(session, instance):
    from macos_phase4_fault_cases import arm, release
    from macos_phase4_faults import await_barrier
    trace = []
    probe = session.fixture.parent / 'macos-driver-input-probe'
    if not probe.is_file() or probe.is_symlink():
        raise CaseBlocked('source-bound independent input sampler is unavailable')
    probe_hash = hashlib.sha256(probe.read_bytes()).hexdigest()

    def sample(label):
        if hashlib.sha256(probe.read_bytes()).hexdigest() != probe_hash:
            raise CaseBlocked('input sampler binary changed')
        result = subprocess.run([str(probe)], capture_output=True, text=True, timeout=2, check=True)
        data = json.loads(result.stdout)
        if data.get('schema') != 'macos.driver.fixture_input_sample' or any(type(data.get(k)) is not bool for k in ('combined_left_down', 'hid_left_down')):
            raise OracleIncomplete('invalid independent input sample')
        path = 'input-' + label + '.json'
        (session.case_dir / path).write_text(json.dumps(dict(sample=data, executable_sha256=probe_hash), indent=2)+'\n')
        return data, path

    def command(kind):
        baseline = len(session.events()); identifier = session.command(kind, instance)
        wait_until(lambda: any(e['operation'] == 'drag_command' and e['value'] == identifier
                              for e in events_after(session, baseline, instance)))

    def state():
        observation = session.observe(); node = session.node(observation, 'fixture.drag.state')
        value = attribute(node, 'AXValue')
        if not value or value.get('type') != 'string': raise OracleIncomplete('missing public drag state')
        return json.loads(value['value'])

    def payload():
        o = session.observe()
        return drag_payload(o, session.node(o, 'fixture.drag.source'), session.node(o, 'fixture.drag.destination'))

    def record(name, baseline, artifacts=(), **details):
        trace.append(dict(variant=name, **details))
        (session.case_dir/'drag-trace.json').write_text(json.dumps(trace, indent=2)+'\n')
        session.variants.append(dict(variant=name, status='pass', oracle_independent=True,
            artifact_paths=['oracle.jsonl', 'drag-trace.json', *artifacts], baseline_sequence=baseline,
            observed_sequence=len(session.events())))

    def settled(baseline, prefix, effect=None):
        if prefix >= 2:
            wait_until(lambda: any(e['operation'] == 'drag_release' for e in events_after(session, baseline, instance)))
        command('drag_snapshot')
        current = state(); validate_model(current, events_after(session, baseline, instance), prefix, effect)
        return current

    def replay_no_input(request, receipt):
        baseline = len(session.events())
        replay = session.request('native.action', request)['result']
        if replay.get('action_id') != receipt.get('action_id') or replay.get('emitted_units') != receipt.get('emitted_units'):
            raise AssertionError('durable drag identity changed on replay')
        if inputs(events_after(session, baseline, instance)) or any(e['operation'] in ('drag_down','drop_commit') for e in events_after(session, baseline, instance)):
            raise AssertionError('status replay re-emitted drag input or effect')

    initial, initial_artifact = sample('initial')
    if initial['combined_left_down'] or initial['hid_left_down']:
        raise CaseBlocked('left button is already held; do not run owned drag')

    for name, reject in [('accepted_drop', False), ('rejected_destination', True)]:
        command('drag_reset')
        if reject: command('drag_reject')
        request = payload(); baseline = len(session.events())
        receipt = session.request('native.action', request)['result']; check_receipt(receipt, TOTAL_UNITS)
        current = settled(baseline, TOTAL_UNITS, int(not reject)); replay_no_input(request, receipt)
        record(name, baseline, artifacts=[initial_artifact], receipt=receipt, public_state=current)

    for name, fault in [('occluded_source', 'drag_occlude'), ('moved_source', 'drag_move_source')]:
        command('drag_reset'); request = payload(); command(fault); baseline = len(session.events())
        receipt = session.request('native.action', request)['result']; require_refused(receipt)
        current = settled(baseline, 0, 0)
        if inputs(events_after(session, baseline, instance)): raise AssertionError('unsafe source emitted input')
        record(name, baseline, receipt=receipt, public_state=current)

    command('drag_reset'); request = payload(); baseline = len(session.events()); nonce = arm(session, 'input_prepared')
    with ThreadPoolExecutor(max_workers=1) as executor:
        pending = executor.submit(session.request, 'native.action', request)
        try:
            await_barrier(session.fault_root, 'input_prepared', nonce, timeout=3)
            command('drag_move_destination')
        finally: release(session, 'input_prepared', nonce)
        receipt = pending.result(timeout=8)['result']
    arm(session, 'disabled'); require_refused(receipt)
    current = settled(baseline, 0, 0)
    if inputs(events_after(session, baseline, instance)): raise AssertionError('changed geometry emitted input')
    preparation_receipt = receipt
    geometry_baseline = baseline
    command('drag_reset'); request = payload(); baseline = len(session.events()); nonce = arm(session, 'after_unit_1')
    with ThreadPoolExecutor(max_workers=1) as executor:
        pending = executor.submit(session.request, 'native.action', request)
        try:
            entered = await_barrier(session.fault_root, 'after_unit_1', nonce, timeout=3)
            wait_until(lambda: any(e['operation'] == 'drag_down' for e in events_after(session, baseline, instance)))
            command('drag_move_destination')
            # An explicit stop after observed interference preserves an authoritative
            # cancelled prefix. Offline tests separately exercise automatic guard loss.
            session.request('native.action.cancel', dict(action_id=entered['action_id']))
        finally: release(session, 'after_unit_1', nonce)
        receipt = pending.result(timeout=8)['result']
    arm(session, 'disabled'); check_receipt(receipt, 2, cancelled=True)
    current = settled(baseline, 2, 0)
    if any(e['operation'] == 'drag_move' for e in events_after(session, baseline, instance)):
        raise AssertionError('geometry interruption delivered a movement suffix')
    record('geometry_change', geometry_baseline, preparation_refusal=preparation_receipt,
        held_input_cut='destination_change_then_explicit_cancel_after_down', receipt=receipt, public_state=current)

    baseline_all = len(session.events()); prefixes = []; artifacts = []
    for prefix in range(TOTAL_UNITS + 1):
        command('drag_reset'); request = payload(); baseline = len(session.events())
        point_name = 'input_prepared' if prefix == 0 else 'after_unit_' + str(prefix-1)
        nonce = arm(session, point_name)
        with ThreadPoolExecutor(max_workers=1) as executor:
            pending = executor.submit(session.request, 'native.action', request)
            try:
                entered = await_barrier(session.fault_root, point_name, nonce, timeout=3)
                session.request('native.action.cancel', dict(action_id=entered['action_id']))
            finally: release(session, point_name, nonce)
            receipt = pending.result(timeout=8)['result']
        arm(session, 'disabled'); check_receipt(receipt, prefix, cancelled=True)
        current = settled(baseline, prefix, 1 if prefix == TOTAL_UNITS else None)
        released, artifact = sample('cancel-' + str(prefix)); artifacts.append(artifact)
        if released['combined_left_down']: raise AssertionError('cancelled drag still holds the left button')
        replay_no_input(request, receipt)
        prefixes.append(dict(prefix=prefix, receipt=receipt, public_state=current))
    record('cancel_each_prefix', baseline_all, artifacts=artifacts, prefixes=prefixes)

    # Permanently unknowable post-down target loss is mandatory OFFLINE evidence
    # under K03. The live counterpart exits after preparation, before any emission,
    # so it can prove real process invalidation without creating an irrecoverable
    # application-outcome fence. The gate requires both evidence planes.
    from macos_phase4_unknowns import CONTRACT_ID
    command('drag_reset'); request = payload(); baseline = len(session.events()); nonce = arm(session, 'input_prepared')
    with ThreadPoolExecutor(max_workers=1) as executor:
        pending = executor.submit(session.request, 'native.action', request)
        try:
            await_barrier(session.fault_root, 'input_prepared', nonce, timeout=3)
            before, before_artifact = sample('before-exit')
            if before['combined_left_down'] or before['hid_left_down']:
                raise CaseBlocked('exit cut cannot start while input is held')
            session.process.terminate(); session.process.wait(timeout=3)
        finally: release(session, 'input_prepared', nonce)
        receipt = pending.result(timeout=8)['result']
    arm(session, 'disabled'); require_refused(receipt)
    if receipt.get('outcome') != 'refused' or receipt.get('cleanup') != 'complete':
        raise AssertionError('pre-dispatch target exit did not finish with clean refusal')
    after, after_artifact = sample('after-exit')
    if after['combined_left_down'] or after['hid_left_down']:
        raise AssertionError('pre-dispatch target exit left input held')
    check_events = events_after(session, baseline, instance)
    if inputs(check_events) or any(e['operation'] in ('drag_down', 'drag_move', 'drag_release', 'drop_commit') for e in check_events):
        raise AssertionError('pre-dispatch target exit produced input or a drop')
    record('target_exit', baseline, artifacts=[before_artifact, after_artifact], receipt=receipt,
        target_returncode=session.process.returncode, cut='after_preparation_before_first_unit',
        qualification_contract=CONTRACT_ID, post_dispatch_coverage='required_offline', retried=False)
