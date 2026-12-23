"""Nine owned scroll/reveal variants. Decisions use public observations only.

Private viewport/event records independently check effects after each step. This
module is inert on import; only an explicitly scoped live runner invokes it.
"""
import json
import math
import time
import uuid
from concurrent.futures import ThreadPoolExecutor

from macos_phase4_live import attribute, CaseBlocked, OracleIncomplete
from macos_phase4_positive import wait_until, events_after, inputs
from macos_phase4_refusals import require_refused

INNER = 'fixture.scroll.inner'
OUTER = 'fixture.scroll.outer'


def viewport(node, observation):
    value = attribute(node, 'AXValue')
    if not value or value.get('type') != 'string':
        raise CaseBlocked('scroll viewport has no public state')
    state = json.loads(value['value'])
    for field in ('offset', 'maximum'):
        if type(state.get(field)) not in (int, float) or not math.isfinite(state[field]):
            raise OracleIncomplete('invalid viewport extent')
    if not 0 <= state['offset'] <= state['maximum'] or state['axis'] not in ('vertical', 'horizontal'):
        raise OracleIncomplete('invalid viewport axis or offset')
    if type(state.get('at_start')) is not bool or type(state.get('at_end')) is not bool \
            or state['at_start'] != (state['offset'] == 0) or state['at_end'] != (state['offset'] == state['maximum']):
        raise OracleIncomplete('inconsistent viewport edge evidence')
    keys = state.get('visible_keys')
    if not isinstance(keys, list) or len(keys) > 200 or any(not isinstance(k, str) or not k or len(k) > 256 for k in keys):
        raise OracleIncomplete('invalid visible neighborhood')
    ref = node['ref']
    witness = observation.get('container_witnesses', {}).get(ref['element_token'])
    if not witness or not observation.get('window_witness') or type(observation.get('generation')) is not int:
        raise CaseBlocked('scroll observation lacks retained container/window continuity')
    identity = tuple(ref[k] for k in ('producer_id', 'session_epoch', 'worker_epoch', 'process_generation'))
    return dict(state=state, identity=identity + (observation['window_witness'], witness),
                generation=observation['generation'], node=node)


def completed_step(receipt, expected_units):
    if receipt.get('dispatch') != 'dispatched' or receipt.get('outcome') != 'completed' \
            or receipt.get('cleanup') != 'complete' or receipt.get('emitted_units') != expected_units:
        raise AssertionError('scroll step is partial, uncertain or unclean; stop without replay')


def bounded_search(observe, step, target='row173', maximum_steps=32, timeout=45, clock=time.monotonic):
    """Caller loop over public viewport evidence; never consumes a private oracle."""
    if not 1 <= maximum_steps <= 64 or not 0 < timeout <= 120:
        raise ValueError('invalid search budget')
    deadline = clock() + timeout
    identity = None
    generation = None
    previous = None
    seen = set()
    no_progress = 0
    completed = 0
    while clock() < deadline:
        current = observe()
        if clock() >= deadline:
            return 'deadline', completed
        if identity is None:
            identity = current['identity']
        if current['identity'] != identity or (generation is not None and current['generation'] <= generation):
            return 'stale_container', completed
        generation = current['generation']
        state = current['state']
        matches = state['visible_keys'].count(target)
        if matches:
            return ('found' if matches == 1 else 'ambiguous'), completed
        signature = (state['offset'], tuple(state['visible_keys']))
        no_progress = no_progress + 1 if signature == previous else 0
        if no_progress >= 2:
            return 'no_progress', completed
        if signature != previous and signature in seen:
            return 'repeated_viewport', completed
        seen.add(signature)
        previous = signature
        if state['at_end']:
            return 'edge_reached', completed
        if completed >= maximum_steps:
            return 'budget_exhausted', completed
        if clock() >= deadline:
            return 'deadline', completed
        # Any exception propagates. Never retry this step or restart this search.
        step(current['node'])
        completed += 1
    return 'deadline', completed


def command(session, instance, kind):
    baseline = len(session.events())
    command_id = session.command(kind, instance)
    wait_until(lambda: any(e['operation'] == 'scroll_command' and e['value'] == command_id
                          for e in events_after(session, baseline, instance)))


def oracle(session, instance):
    baseline = len(session.events())
    command(session, instance, 'scroll_snapshot')
    records = events_after(session, baseline, instance)
    states = {}
    for event in records:
        if event['operation'] == 'viewport' and event.get('control_id') in (INNER, OUTER):
            states[event['control_id']] = json.loads(event['value'])
    if set(states) != {INNER, OUTER}:
        raise OracleIncomplete('independent viewport snapshot is incomplete')
    return states


def observed(session, identifier=INNER):
    observation = session.observe()
    return viewport(session.node(observation, identifier), observation)


def wheel_fields(axis='vertical', amount=120):
    return dict(scroll_axis=axis, scroll_direction='down' if axis == 'vertical' else 'right',
                scroll_amount=amount, scroll_units='pixels',
                delivery={'delivery': 'foreground_input', 'allow_foreground': True})


def assert_targeted_movement(before, after, target, progressing=True):
    other = OUTER if target == INNER else INNER
    if before[other]['offset'] != after[other]['offset']:
        raise AssertionError('wheel changed the unintended nested container')
    if before[target]['container_identity'] != after[target]['container_identity']:
        raise AssertionError('scroll effect belongs to a replacement container')
    if progressing and after[target]['offset'] <= before[target]['offset']:
        raise AssertionError('intended viewport did not progress')
    if not progressing and after[target]['offset'] != before[target]['offset']:
        raise AssertionError('frozen viewport unexpectedly progressed')


def execute_scroll(session, instance):
    from macos_phase4_fault_cases import arm, release
    from macos_phase4_faults import await_barrier
    trace = []

    def record(name, baseline, **details):
        trace.append(dict(variant=name, **details))
        (session.case_dir / 'scroll-trace.json').write_text(json.dumps(trace, indent=2) + '\n')
        session.variants.append(dict(variant=name, status='pass', oracle_independent=True,
            artifact_paths=['oracle.jsonl', 'scroll-trace.json'], baseline_sequence=baseline,
            observed_sequence=len(session.events())))

    def reset():
        command(session, instance, 'scroll_reset')

    def step(node, axis='vertical', amount=120, frozen=False):
        before = oracle(session, instance)
        receipt = session.action(node, 'scroll', **wheel_fields(axis, amount))
        completed_step(receipt, 1 + math.ceil(amount / 120))
        target = INNER if axis == 'vertical' else OUTER
        if not frozen:
            wait_until(lambda: oracle(session, instance)[target]['offset'] > before[target]['offset'])
        after = oracle(session, instance)
        assert_targeted_movement(before, after, target, not frozen)
        return receipt, after

    for name, identifier, axis in [('inner_vertical', INNER, 'vertical'), ('outer_horizontal', OUTER, 'horizontal')]:
        reset(); node = observed(session, identifier)['node']; baseline = len(session.events())
        receipt, after = step(node, axis)
        record(name, baseline, receipt=receipt, viewport=after)

    reset(); baseline = len(session.events())
    result, count = bounded_search(lambda: observed(session), lambda node: step(node, amount=360))
    if result != 'found' or count == 0:
        raise AssertionError('bounded search did not reveal virtual row 173')
    final = oracle(session, instance)
    if final[INNER]['visible_keys'].count('row173') != 1:
        raise AssertionError('private virtual model does not confirm unique row 173')
    # Also exercise a genuine advertised semantic reveal, independently of wheel search.
    reset(); observation = session.observe(); anchor = session.node(observation, 'fixture.scroll.reveal173')
    if 'AXScrollToVisible' not in anchor.get('actions', []):
        raise CaseBlocked('fixture/runtime does not advertise AXScrollToVisible')
    reveal = session.action(anchor, 'reveal')
    if reveal.get('dispatch') != 'dispatched' or reveal.get('verification') != 'verified':
        raise AssertionError('advertised reveal failed its viewport postcondition')
    final = oracle(session, instance)
    if final[INNER]['visible_keys'].count('row173') != 1 or final[OUTER]['offset'] != 0:
        raise AssertionError('semantic reveal moved the wrong viewport')
    record('row173', baseline, search_steps=count, reveal=reveal, viewport=final)

    reset(); command(session, instance, 'scroll_freeze'); baseline = len(session.events())
    result, count = bounded_search(lambda: observed(session), lambda node: step(node, frozen=True))
    if (result, count) != ('no_progress', 2):
        raise AssertionError('frozen viewport did not stop at the declared no-progress bound')
    record('no_progress', baseline, outcome=result, steps=count)

    reset(); command(session, instance, 'scroll_end'); baseline = len(session.events())
    result, count = bounded_search(lambda: observed(session), lambda node: step(node), target='row1')
    if (result, count) != ('edge_reached', 0) or inputs(events_after(session, baseline, instance)):
        raise AssertionError('proven edge emitted another scroll')
    record('edge', baseline, outcome=result)

    reset(); observation = session.observe(); old = session.node(observation, 'fixture.scroll.slot.0')
    before_key = attribute(old, 'AXValue'); baseline = len(session.events())
    step(session.node(observation, INNER), amount=240)
    fresh = session.observe(); new = session.node(fresh, 'fixture.scroll.slot.0')
    if before_key == attribute(new, 'AXValue'):
        raise AssertionError('fixture did not recycle a visible row view')
    refusal = session.action(old, 'press'); require_refused(refusal)
    if refusal.get('error_code') != 'STALE_REFERENCE':
        raise AssertionError('old row reference was not invalidated by fresh observation')
    record('reused_row', baseline, old_key=before_key, new_key=attribute(new, 'AXValue'), refusal=refusal)

    reset(); command(session, instance, 'scroll_ambiguous'); baseline = len(session.events())
    result, count = bounded_search(lambda: observed(session), lambda node: step(node))
    if (result, count) != ('ambiguous', 0) or inputs(events_after(session, baseline, instance)) \
            or oracle(session, instance)[INNER]['visible_keys'].count('row173') != 2:
        raise AssertionError('ambiguous visible keys did not stop without input')
    record('ambiguous_target', baseline, outcome=result)

    for name, point in [('partial_wheel', 'after_unit_1'), ('changed_container', 'input_prepared')]:
        reset(); node = observed(session)['node']; before = oracle(session, instance)
        baseline = len(session.events()); nonce = arm(session, point)
        payload = dict(kind='scroll', ref=node['ref'], idempotency_key=str(uuid.uuid4()), timeout_ms=5000,
                       **wheel_fields(amount=360))
        with ThreadPoolExecutor(max_workers=1) as executor:
            pending = executor.submit(session.request, 'native.action', payload)
            try:
                entered = await_barrier(session.fault_root, point, nonce, timeout=3)
                if name == 'partial_wheel':
                    wait_until(lambda: any(e['operation'] == 'scroll_received' for e in events_after(session, baseline, instance)))
                    session.request('native.action.cancel', dict(action_id=entered['action_id']))
                else:
                    command(session, instance, 'scroll_replace')
            finally:
                release(session, point, nonce)
            receipt = pending.result(timeout=8)['result']
        arm(session, 'disabled')
        after = oracle(session, instance)
        wheels = [e for e in inputs(events_after(session, baseline, instance)) if e.get('type') == 22]
        if name == 'partial_wheel':
            if receipt.get('outcome') != 'cancelled' or receipt.get('emitted_units') != 2 \
                    or receipt.get('cleanup') != 'complete' or len(wheels) != 1:
                raise AssertionError('partial wheel failed to retain exactly one delivered wheel unit')
            assert_targeted_movement(before, after, INNER)
            # Same durable key is a status replay, never a full-distance retry.
            settled = len(session.events())
            replay = session.request('native.action', payload)['result']
            if replay.get('action_id') != receipt.get('action_id') or replay.get('emitted_units') != 2 \
                    or inputs(events_after(session, settled, instance)):
                raise AssertionError('partial wheel replay changed the action or emitted a suffix')
        else:
            require_refused(receipt)
            fresh = observed(session)
            if wheels or after[INNER]['offset'] != 0 or fresh['state']['container_identity'] == before[INNER]['container_identity']:
                raise AssertionError('changed-container cut mutated a replacement or failed to replace')
        record(name, baseline, receipt=receipt, viewport=after)
