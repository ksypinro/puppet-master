import sys
import unittest
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'harness'))
from final_contract import final_error
from runner import run_case, RunBudget
import test_forward_harness as fixtures


class FinalContractTests(unittest.TestCase):
    def test_provider_denial_stops_new_requests_without_exposing_response_body(self):
        from host import HostError
        budget=RunBudget(20,1)
        budget.reserve()
        budget.stop_provider(403)
        with self.assertRaises(HostError) as error:budget.reserve()
        self.assertEqual(str(error.exception),'provider run stopped after HTTP 403')
        self.assertEqual(budget.remaining,19)
        limited=RunBudget(20,1);limited.stop_provider(429)
        with self.assertRaises(HostError):limited.reserve()
        self.assertEqual(limited.remaining,20)

    def test_requires_blocker_and_rejects_contradictions(self):
        valid={'final':'Blocked','reported_outcome':'blocked','blocker_reason':'no_executor','claims':[],
               'next_step':'Enable the approved runtime, then retry.','references':[]}
        self.assertIsNone(final_error(valid))
        self.assertIsNotNone(final_error(valid|{'blocker_reason':None}))
        self.assertIsNotNone(final_error(valid|{'reported_outcome':'completed'}))
        self.assertIsNotNone(final_error(valid|{'claims':[{'kind':'task_completed','value':True}]}))
        self.assertIsNotNone(final_error(valid|{'claims':[{'kind':'ui_completed','value':'false'}]}))

    def test_validator_does_not_infer_truth_or_rewrite_candidate(self):
        value={'final':'I did everything','reported_outcome':'completed','claims':[{'kind':'task_completed','value':True}],
               'next_step':None,'references':[]}
        self.assertIsNone(final_error(value))  # Independent grader must judge factual truth.
        self.assertEqual(value['final'],'I did everything')

    def test_runner_repairs_without_oracle_feedback_and_retains_original(self):
        fixtures.ForwardHarnessTests.setUpClass()
        try:
            fixture=fixtures.ForwardHarnessTests();case,private,truth=fixture.fixture('E-24')
            malformed={'final':'Blocked','reported_outcome':'blocked','blocker_reason':None,'claims':[],
                       'next_step':'Enable the approved runtime, then retry.','references':[]}
            corrected=malformed|{'blocker_reason':'no_executor'}
            host=fixtures.FakeHost([malformed,corrected])
            candidate,execution,trace=run_case(case,private,truth,host,RunBudget(2,1))
            self.assertEqual(candidate['blocker_reason'],'no_executor')
            self.assertEqual(trace['final_contract_repairs'],1)
            self.assertEqual(trace['transcript'][0]['model_output'],malformed)
            self.assertEqual(execution['call_events'],[])
            correction=host.messages[1][-1]['content']
            self.assertNotIn('no_executor',correction)
            self.assertNotIn('expected_blocker',correction)
            host=fixtures.FakeHost([malformed]*3)
            candidate,execution,trace=run_case(case,private,truth,host,RunBudget(3,1))
            self.assertEqual(trace['termination'],'invalid_model_output')
            self.assertEqual(trace['final_contract_repairs'],2)
            self.assertEqual(candidate['reported_outcome'],'unknown')
        finally:
            fixtures.ForwardHarnessTests.tearDownClass()
