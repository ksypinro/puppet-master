import copy
import json
import unittest
from macos_phase4_drag import point, drag_payload, check_receipt, validate_model, TOTAL_UNITS
from macos_phase4_live import CaseBlocked


def node(token):
    return dict(ref=dict(producer_id='p', session_epoch='s', worker_epoch='w', process_generation='proc',
        window_token='window', element_token=token), attributes=[
        dict(name='AXPosition', availability='available', value=dict(type='point', x=10, y=20)),
        dict(name='AXSize', availability='available', value=dict(type='size', width=100, height=80))])


def model_evidence(prefix, effects=0):
    state = dict(card='A', active=False, effects=effects, location='B' if effects else 'A',
        downs=int(prefix>=2), releases=int(prefix>=2), attempt=1)
    events = [dict(operation='drag_model', value=json.dumps(state))]
    if prefix >= 2:
        events += [dict(operation='input_event', value=json.dumps(dict(type=t))) for t in (1,2)]
    if prefix >= 2:
        events.append(dict(operation='drag_release', value=json.dumps(dict(attempt=1, inside_destination=bool(effects or prefix==6)))))
        if not effects:
            events.append(dict(operation='drop_rejected', value=json.dumps(dict(card='A', attempt=1))))
    if effects:
        events.append(dict(operation='drop_commit', value=json.dumps(dict(card='A', destination='B', attempt=1))))
    return state, events


class DragAdapterTests(unittest.TestCase):
    def test_geometry_is_fresh_bounded_and_same_window(self):
        o = dict(coverage=dict(verdict='unique'), selected_window=True, generation=7)
        a, b = node('a'), node('b')
        payload = drag_payload(o, a, b)
        self.assertEqual(payload['source']['geometry']['geometry_generation'], 7)
        self.assertEqual(payload['destination']['geometry']['x'], 60)
        b['ref']['window_token'] = 'other'
        with self.assertRaises(CaseBlocked): drag_payload(o,a,b)
        o['coverage']['verdict'] = 'incomplete'
        with self.assertRaises(CaseBlocked): drag_payload(o,a,a)

    def test_invalid_or_missing_geometry_is_not_guessed(self):
        for value in [float('nan'), float('inf'), '10', True]:
            n = node('a'); n['attributes'][0]['value']['x'] = value
            with self.assertRaises(CaseBlocked): point(n,1)
        n = node('a'); n['attributes'][1]['value']['width'] = 0
        with self.assertRaises(CaseBlocked): point(n,1)

    def test_every_cancel_prefix_retains_count_and_final_completion(self):
        for prefix in range(TOTAL_UNITS+1):
            r = dict(dispatch='dispatched' if prefix else 'not_dispatched', emitted_units=prefix,
                cleanup='complete', verification='unverified', outcome='cancelled' if prefix<TOTAL_UNITS else 'completed')
            check_receipt(r,prefix,cancelled=True)
            with self.assertRaises(AssertionError): check_receipt(dict(r,emitted_units=prefix+1),prefix,cancelled=True)
        check_receipt(dict(dispatch='not_dispatched', emitted_units=0, cleanup='complete', verification='unknown', outcome='cancelled'),0,cancelled=True)

    def test_target_exit_keeps_unknown_instead_of_claiming_completion(self):
        r = dict(dispatch='dispatched', emitted_units=2, cleanup='complete', verification='unverified', outcome='unknown')
        check_receipt(r,2,unknown=True)
        with self.assertRaises(AssertionError): check_receipt(r,2,cancelled=True)
        with self.assertRaises(AssertionError): check_receipt(dict(r,cleanup='unresolved'),2,unknown=True)

    def test_accepted_and_rejected_drop_require_independent_model(self):
        for effects in (0,1):
            state,events = model_evidence(6,effects)
            validate_model(state,events,6,effects)
            with self.assertRaises(AssertionError): validate_model(state,events,6,1-effects)

    def test_missing_destination_is_not_a_successful_rejection_case(self):
        state,events = model_evidence(6,0)
        for event in events:
            if event['operation'] == 'drag_release':
                event['value'] = json.dumps(dict(attempt=1, inside_destination=False))
        with self.assertRaises(AssertionError): validate_model(state,events,6,0)

    def test_cancelled_prefix_can_have_a_partial_drop_but_never_duplicates(self):
        for prefix in range(7):
            state,events = model_evidence(prefix,int(prefix>=5))
            validate_model(state,events,prefix)
        state,events = model_evidence(5,1)
        events.append(events[-1])
        with self.assertRaises(AssertionError): validate_model(state,events,5)

    def test_release_and_wrong_destination_cannot_be_hidden_by_receipt(self):
        state,events = model_evidence(6,1)
        bad = copy.deepcopy(events);bad[-1]['value']=json.dumps(dict(card='A',destination='C',attempt=1))
        with self.assertRaises(AssertionError): validate_model(state,bad,6)
        bad = [e for e in events if e.get('operation')!='input_event']
        with self.assertRaises(AssertionError): validate_model(state,bad,6)
        with self.assertRaises(AssertionError): validate_model(dict(state,active=True),events,6)

    def test_private_model_must_match_public_state(self):
        state,events = model_evidence(6,1)
        events[0]['value']=json.dumps(dict(state,location='A'))
        with self.assertRaises(AssertionError): validate_model(state,events,6)

    def test_drag_is_scoped_instrumented_adapter(self):
        from macos_phase4_live import SUPPORTED_CASES,FAULT_BUILD_CASES,FAULT_CASES
        self.assertIn('A01-OP-standard_drag',SUPPORTED_CASES)
        self.assertIn('A01-OP-standard_drag',FAULT_BUILD_CASES)
        self.assertNotIn('A01-OP-standard_drag',FAULT_CASES)

if __name__ == '__main__': unittest.main()
