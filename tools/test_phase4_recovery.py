import copy
import json
from pathlib import Path
import tempfile
import unittest
from macos_phase4_recovery import (CRASH_CUTS, held_plans, expected_events,
                                   check_crash_record, check_held_record)
from macos_phase4_unknowns import CONTRACT_ID, PAIRED_CASES, recovery_trace_errors
from macos_phase4_live import FAULT_BUILD_CASES, SUPPORTED_CASES
from macos_phase4_variants import REQUIRED_VARIANTS


class RecoveryTests(unittest.TestCase):
    def held(self, prefix=1, total=2):
        return dict(prefix=prefix,total=total,receipt=dict(dispatch='dispatched' if prefix else 'not_dispatched',
            emitted_units=prefix,cleanup='complete',outcome='completed' if prefix==total else 'cancelled',
            verification='unverified'),cancel_ack_seconds=.01,owned_at_cut=[124] if prefix==1 else [],
            release_seconds=.02,input_up=True,replay_emitted=False)

    def crash(self,name='worker_after_call'):
        status=dict(action_id='a',dispatch_permit_committed=True,report=dict(dispatch='unknown',outcome='unknown'))
        return dict(variant=name,barrier=dict(point=CRASH_CUTS[name],action_id='a',pid='123',process_start='1',nonce='n'),
            exit_witness=dict(client_returncode=-15) if name=='client_after_call' else
                dict(point=CRASH_CUTS[name],action_id='a',pid='123',process_start='1',nonce='n',exit_code='86'),
            historical_before=status,historical_after=copy.deepcopy(status),
            reconciliation=dict(action_id='a',acceptance='accepted',recovery_fence_remains=False),
            public_receipt=dict(state='accepted',evidence_ids=['causal']),submits=1,accepts=1,retried=False,
            qualification_contract=CONTRACT_ID,permanent_uncertainty='required_offline')

    def test_all_modifier_subsets_and_pointer_prefixes_are_required(self):
        plans=list(held_plans());self.assertEqual(len(plans),18)
        self.assertEqual({n for n,_,_ in plans},REQUIRED_VARIANTS['A01-NEG-cleanup_after_cancel'])
        self.assertEqual(sum(len(u)+1 for _,_,u in plans),126)
        for _,_,units in plans:
            for prefix in range(len(units)+1):
                events,owned=expected_events(units,prefix)
                downs=[k for d,k in events if d=='down'];ups=[k for d,k in events if d=='up']
                self.assertEqual(sorted(map(str,downs)),sorted(map(str,ups)))
                self.assertEqual(events[len([u for u in units[:prefix] if u[0]!='move']):],
                                 [('up',k) for k in reversed(owned)])

    def test_unknown_cleanup_replay_or_slow_release_cannot_pass(self):
        check_held_record(self.held())
        for field,value in [('cleanup','unknown'),('outcome','unknown'),('emitted_units',2),('verification','verified')]:
            record=self.held();record['receipt'][field]=value
            with self.assertRaises(AssertionError): check_held_record(record)
        for field,value in [('release_seconds',.251),('cancel_ack_seconds',.251),('release_seconds',None),
                            ('input_up',False),('replay_emitted',True),('prefix',True)]:
            record=self.held();record[field]=value
            with self.assertRaises(AssertionError): check_held_record(record)

    def test_crash_requires_immutable_history_unique_public_receipt_and_no_fence(self):
        check_crash_record(self.crash())
        for field,value in [('retried',True),('submits',2),('accepts',0)]:
            record=self.crash();record[field]=value
            with self.assertRaises(AssertionError): check_crash_record(record)
        record=self.crash();record['historical_after']['report']={'outcome':'completed'}
        with self.assertRaises(AssertionError): check_crash_record(record)
        for field,value in [('acceptance','unknown'),('recovery_fence_remains',True)]:
            record=self.crash();record['reconciliation'][field]=value
            with self.assertRaises(AssertionError): check_crash_record(record)

    def test_gate_requires_every_crash_cut_and_contract(self):
        with tempfile.TemporaryDirectory() as root:
            root=Path(root);path=root/'recovery-trace.json';trace=[self.crash(n) for n in CRASH_CUTS]
            case=dict(case_id='A01-NEG-crash_after_possible_dispatch',artifacts=[dict(path=path.name)])
            path.write_text(json.dumps(trace));self.assertEqual(recovery_trace_errors(case,root/'report'),[])
            for bad in [trace[:-1],trace+[trace[0]],[dict(r,qualification_contract='waived') for r in trace]]:
                path.write_text(json.dumps(bad));self.assertTrue(recovery_trace_errors(case,root/'report'))

    def test_gate_requires_every_held_prefix(self):
        with tempfile.TemporaryDirectory() as root:
            root=Path(root);path=root/'held-trace.json'
            trace=[dict(variant=n,qualification_contract=CONTRACT_ID,control_watchdog_loss='required_offline',
                prefixes=[dict(self.held(p,len(u)),owned_at_cut=expected_events(u,p)[1]) for p in range(len(u)+1)]) for n,_,u in held_plans()]
            case=dict(case_id='A01-NEG-cleanup_after_cancel',artifacts=[dict(path=path.name)])
            path.write_text(json.dumps(trace));self.assertEqual(recovery_trace_errors(case,root/'report'),[])
            trace[0]['prefixes'].pop();path.write_text(json.dumps(trace))
            self.assertTrue(recovery_trace_errors(case,root/'report'))

    def test_both_rows_require_instrumented_build_and_paired_safety(self):
        for case in ('A01-NEG-crash_after_possible_dispatch','A01-NEG-cleanup_after_cancel'):
            self.assertIn(case,SUPPORTED_CASES);self.assertIn(case,FAULT_BUILD_CASES);self.assertIn(case,PAIRED_CASES)

if __name__=='__main__': unittest.main()
