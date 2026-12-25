"""Paired crash/held-input qualification. Importing this module performs no IO.

Live cuts must finish through public recovery or a known cancelled prefix. Actual
watchdog death/uncertain ownership is mandatory offline evidence, never waived.
"""
import hashlib
import itertools
import json
import subprocess
import time
import uuid
from concurrent.futures import ThreadPoolExecutor
from macos_phase4_unknowns import CONTRACT_ID
from macos_phase4_live import CaseBlocked, OracleIncomplete
from macos_phase4_positive import focus, events_after, inputs, wait_until
from macos_phase4_drag import point

CRASH_CUTS = {'client_after_call': 'after_call', 'worker_after_call': 'after_call',
              'supervisor_before_receipt': 'before_receipt', 'supervisor_after_receipt': 'after_receipt'}
MODIFIERS = [('command', 55, 0x100000), ('shift', 56, 0x20000),
             ('option', 58, 0x80000), ('control', 59, 0x40000)]


def held_plans():
    """Every modifier subset, plus both double-click downs and ordinary drag."""
    for count in range(5):
        for subset in itertools.combinations(MODIFIERS, count):
            keys = [item[1] for item in subset] + [90]
            units = [('down', key) for key in keys] + [('up', key) for key in reversed(keys)]
            yield 'keys-' + ('-'.join(m[0] for m in subset) or 'plain'), list(subset), units
    yield 'double_click', [], [('move', None), ('down', 'left'), ('up', 'left'),
                              ('move', None), ('down', 'left'), ('up', 'left')]
    yield 'drag', [], [('move', None), ('down', 'left'), ('move', None),
                      ('move', None), ('move', None), ('up', 'left')]


def expected_events(units, prefix):
    owned = []; events = []
    for kind, key in units[:prefix]:
        if kind == 'move': continue
        events.append((kind, key))
        if kind == 'down': owned.append(key)
        else: owned.remove(key)
    return events + [('up', key) for key in reversed(owned)], owned


def check_held_record(record):
    prefix, total, receipt = record['prefix'], record['total'], record['receipt']
    if type(prefix) is not int or type(total) is not int or not 0 <= prefix <= total:
        raise AssertionError('invalid held-input prefix')
    if receipt.get('dispatch') != ('dispatched' if prefix else 'not_dispatched') \
            or receipt.get('emitted_units') != prefix or receipt.get('cleanup') != 'complete' \
            or receipt.get('outcome') != ('completed' if prefix == total else 'cancelled') \
            or receipt.get('verification') not in ('unverified', 'unknown'):
        raise AssertionError('held-input outcome lacks an exact clean cancelled prefix')
    if type(record.get('cancel_ack_seconds')) not in (int, float) or not 0 <= record['cancel_ack_seconds'] <= .250:
        raise AssertionError('control acknowledgment exceeded 250ms')
    if record.get('owned_at_cut'):
        latency = record.get('release_seconds')
        if type(latency) not in (int, float) or not 0 <= latency <= .250:
            raise AssertionError('independent owned release exceeded 250ms')
    if record.get('replay_emitted') is not False or record.get('input_up') is not True:
        raise AssertionError('input unresolved or duplicate replay')


def check_crash_record(record):
    name = record['variant']; before = record['historical_before']; after = record['historical_after']
    recovery = record['reconciliation']; public = record['public_receipt']
    action = before.get('action_id')
    if before.get('dispatch_permit_committed') is not True:
        raise AssertionError('crash cut lacks a durable dispatch permit')
    if name not in CRASH_CUTS or not action or record['barrier'].get('point') != CRASH_CUTS[name] \
            or record['barrier'].get('action_id') != action or after.get('action_id') != action \
            or recovery.get('action_id') != action or before.get('report') != after.get('report'):
        raise AssertionError('crash evidence changed action/history or cut')
    witness=record.get('exit_witness',{})
    if name=='client_after_call':
        if witness.get('client_returncode') != -15: raise AssertionError('owned client did not terminate')
    elif witness.get('exit_code')!='86' or any(not witness.get(k) or witness.get(k)!=record['barrier'].get(k)
            for k in ('pid','process_start','action_id','nonce','point')):
        raise AssertionError('missing process-bound self-exit witness')
    if record.get('retried') is not False or record.get('submits') != 1 or record.get('accepts') != 1 \
            or public.get('state') != 'accepted' or not public.get('evidence_ids') \
            or recovery.get('acceptance') != 'accepted' or recovery.get('recovery_fence_remains') is not False:
        raise AssertionError('crash did not recover through unique public causal evidence')


def crash_recovery(session, instance):
    from macos_phase4_fault_cases import lost_acknowledgment
    trace = []
    for name, cut in CRASH_CUTS.items():
        baseline = len(session.events())
        record = lost_acknowledgment(session, instance, name, cut)
        check_crash_record(record)
        record.update(qualification_contract=CONTRACT_ID, permanent_uncertainty='required_offline')
        trace.append(record)
        (session.case_dir/'recovery-trace.json').write_text(json.dumps(trace, indent=2)+'\n')
        session.variants.append(dict(variant=name, status='pass', oracle_independent=True,
            artifact_paths=['oracle.jsonl', 'recovery-trace.json'], baseline_sequence=baseline,
            observed_sequence=len(session.events())))


def held_cleanup(session, instance):
    from macos_phase4_fault_cases import arm, release
    from macos_phase4_faults import await_barrier
    probe = session.fixture.parent/'macos-driver-input-probe'
    if not probe.is_file() or probe.is_symlink(): raise CaseBlocked('missing source-bound input sampler')
    digest = hashlib.sha256(probe.read_bytes()).hexdigest()
    trace = []

    def sample(label):
        if hashlib.sha256(probe.read_bytes()).hexdigest() != digest: raise CaseBlocked('sampler changed')
        data = json.loads(subprocess.run([str(probe)], capture_output=True, text=True, check=True, timeout=2).stdout)
        states = data.get('keys', {})
        if data.get('schema') != 'macos.driver.fixture_input_sample' or set(states) != {str(k) for k in [54,55,56,60,58,61,59,62,90]}:
            raise OracleIncomplete('missing independent key state')
        values = [data.get(k) for k in ('combined_left_down','hid_left_down','combined_right_down','hid_right_down')]
        for value in states.values():
            if not isinstance(value,dict) or set(value) != {'combined','hid'}: raise OracleIncomplete('malformed key state')
            values.extend(value.values())
        if any(type(value) is not bool for value in values): raise OracleIncomplete('invalid independent input state')
        (session.case_dir/('held-'+label+'.json')).write_text(json.dumps(dict(sample=data,executable_sha256=digest))+'\n')
        if any(values): raise CaseBlocked('input held; preserve ownership and stop')

    sample('initial')
    for name, modifiers, units in held_plans():
        records = []; baseline_all = len(session.events())
        for prefix in range(len(units)+1):
            o = session.observe()
            node = session.node(o, 'fixture.keyboard-input' if name.startswith('keys-') else 'fixture.pointer-pad')
            if name.startswith('keys-'): focus(session,node,instance)
            request = dict(kind='hotkey' if modifiers else 'key', ref=node['ref'], key='physical:90',
                idempotency_key=str(uuid.uuid4()),timeout_ms=5000,
                delivery=dict(delivery='foreground_input',allow_foreground=True))
            if modifiers: request['modifiers'] = [m[0] for m in modifiers]
            if name in ('double_click','drag'):
                request.pop('key'); p = point(node,o['generation'])
                if name == 'drag': request.update(kind='drag',source=p,destination=p)
                else: request.update(kind='click',geometry=p['geometry'],button='left',click_count=2)
            baseline = len(session.events()); cut = 'input_prepared' if prefix == 0 else 'after_unit_'+str(prefix-1)
            nonce = arm(session,cut)
            with ThreadPoolExecutor(max_workers=1) as pool:
                pending = pool.submit(session.request,'native.action',request)
                try:
                    entered = await_barrier(session.fault_root,cut,nonce,timeout=3)
                    start = time.monotonic_ns()
                    session.request('native.action.cancel',dict(action_id=entered['action_id']))
                    ack = (time.monotonic_ns()-start)/1e9
                finally: release(session,cut,nonce)
                receipt = pending.result(timeout=8)['result']
            arm(session,'disabled')
            expected, owned = expected_events(units,prefix)
            def observed():
                result=[]; release_times=[]
                for event in events_after(session,baseline,instance):
                    if event['operation']!='input_event': continue
                    value=json.loads(event['value']); kind=value.get('type'); key=value.get('key_code')
                    if kind in (1,2): entry=('down' if kind==1 else 'up','left')
                    elif kind in (10,11): entry=('down' if kind==10 else 'up',key)
                    elif kind==12 and key in {m[1] for m in MODIFIERS}:
                        mask=next(m[2] for m in MODIFIERS if m[1]==key)
                        entry=('down' if value['flags'] & mask else 'up',key)
                    elif kind in (3,4): raise AssertionError('unexpected right-button event')
                    else: continue
                    result.append(entry)
                    if event.get('monotonic_ns',0)>=start and entry[0]=='up': release_times.append(event['monotonic_ns'])
                if result!=expected: raise AssertionError('independent input differs from prefix plus owned releases')
                if len(release_times)<len(owned): raise AssertionError('owned releases lack post-cancel timestamps')
                return release_times or True
            times=wait_until(observed)
            sample(name+'-'+str(prefix))
            settled=len(session.events())
            replay=session.request('native.action',request)['result']
            if replay.get('action_id')!=receipt.get('action_id') or replay.get('emitted_units')!=prefix:
                raise AssertionError('held-input replay changed durable identity')
            record=dict(prefix=prefix,total=len(units),receipt=receipt,cancel_ack_seconds=ack,
                owned_at_cut=owned,release_seconds=(max(times)-start)/1e9 if owned and isinstance(times,list) else None,
                input_up=True,replay_emitted=bool(inputs(events_after(session,settled,instance))))
            check_held_record(record); records.append(record)
        trace.append(dict(variant=name,qualification_contract=CONTRACT_ID,
            control_watchdog_loss='required_offline',prefixes=records))
        (session.case_dir/'held-trace.json').write_text(json.dumps(trace,indent=2)+'\n')
        session.variants.append(dict(variant=name,status='pass',oracle_independent=True,
            artifact_paths=['oracle.jsonl','held-trace.json','held-initial.json']+
                ['held-'+name+'-'+str(p)+'.json' for p in range(len(units)+1)],
            baseline_sequence=baseline_all,observed_sequence=len(session.events())))
