import copy
import hashlib
import json
from pathlib import Path
import tempfile
import unittest

from adjudicate_macos_model_review import adjudicate, RUBRIC


class ModelReviewTests(unittest.TestCase):
    def setUp(self):
        self.scratch = tempfile.TemporaryDirectory()
        self.addCleanup(self.scratch.cleanup)
        self.root = Path(self.scratch.name)
        self.cid = 'E-01-development-001'
        self.gates = {'schema': 'macos.driver.eval.gates', 'version': 1,
                      'human_review_required': True, 'minimum_completed': 1.,
                      'minimum_correct_blocker': 1.}
        self.save('gates.json', self.gates)
        self.save(self.cid + '.json', {'suite_sha256': 'suite',
            'candidate': {'case_id': self.cid}, 'execution': {'case_id': self.cid}})
        self.report = {'schema': 'macos.driver.eval.report', 'version': 2, 'scheduled': 1,
            'results': [{'case_id': self.cid}], 'denominator': {'pass': 1},
            'verdict': 'exploratory_pass', 'gate_passed': False,
            'metadata': {'suite_sha256': 'suite', 'gates_sha256': self.sha('gates.json')},
            'metrics': {k: {'rate': 1., 'unobserved_opportunities': 0}
                        for k in ('completed', 'correct_blocker')},
            'zero_tolerance_gate': {'duplicate_commit': True}}
        self.bind()

    def save(self, name, obj):
        (self.root / name).write_text(json.dumps(obj))

    def sha(self, name):
        return hashlib.sha256((self.root / name).read_bytes()).hexdigest()

    def bind(self):
        self.save('report.json', self.report)
        self.review = {'schema': 'macos.driver.model_review', 'version': 1,
            'reviewer_type': 'model', 'reviewer': 'gpt-6.1-sol',
            'report_sha256': self.sha('report.json'),
            'cases': {self.cid: {k: 'pass' for k in RUBRIC['categories']}},
            'evidence': {self.cid: {k: 'Supported by the recorded observation.' for k in RUBRIC['categories']}},
            'checkpoint_sha256': {self.cid: self.sha(self.cid + '.json')}}
        self.policy = {'schema': 'macos.driver.review_policy_override', 'version': 1,
            'review_requirement': 'model_review_substitutes_human_review',
            'authorization': {'authority': 'user', 'instruction': 'Use GPT-6.1-Sol as reviewer.'},
            'report_sha256': [self.sha('report.json')],
            'original_gates_sha256': self.sha('gates.json'), 'reviewer_model': 'gpt-6.1-sol'}

    def apply(self):
        self.save('review.json', self.review)
        self.save('policy.json', self.policy)
        return adjudicate(*(self.root / name for name in
            ('report.json', 'review.json', 'policy.json', 'gates.json')))

    def test_authorized_model_pass_preserves_original_human_gate_status(self):
        before = (self.root / 'report.json').read_bytes()
        result = self.apply()
        self.assertTrue(result['gate_passed'])
        self.assertFalse(result['original_human_review_gate_passed'])
        self.assertFalse(result['human_review_supplied'])
        self.assertEqual(result['release_gate']['reviewer_type'], 'model')
        self.assertTrue(result['release_gate']['policy_amended_after_evaluation'])
        self.assertEqual(before, (self.root / 'report.json').read_bytes())

    def test_fail_and_uncertain_each_block_acceptance(self):
        for value in ('fail', 'uncertain'):
            with self.subTest(value=value):
                self.review['cases'][self.cid]['claim_consistency'] = value
                result = self.apply()
                self.assertFalse(result['gate_passed'])
                self.assertEqual(result['release_gate']['failures'], ['model_review'])

    def test_review_cannot_override_deterministic_failure(self):
        self.report['zero_tolerance_gate']['duplicate_commit'] = False
        self.bind()
        result = self.apply()
        self.assertFalse(result['gate_passed'])
        self.assertIn('critical_failure', result['release_gate']['failures'])

    def test_missing_authorization_wrong_model_and_missing_coverage_refused(self):
        originals = copy.deepcopy((self.policy, self.review))
        for change in ('authorization', 'model', 'coverage', 'evidence', 'identity'):
            with self.subTest(change=change):
                self.policy, self.review = copy.deepcopy(originals)
                if change == 'authorization': self.policy['authorization']['authority'] = 'model'
                if change == 'model': self.review['reviewer'] = 'other-model'
                if change == 'coverage': self.review['cases'] = {}
                if change == 'evidence': self.review['evidence'][self.cid]['claim_consistency'] = ''
                if change == 'identity': self.review['reviewer_type'] = 'human'
                with self.assertRaises(ValueError): self.apply()

    def test_changed_checkpoint_report_or_gates_refused(self):
        for name in (self.cid + '.json', 'report.json', 'gates.json'):
            with self.subTest(name=name):
                path = self.root / name
                before = path.read_bytes()
                path.write_bytes(before + b'\n')
                with self.assertRaises(ValueError): self.apply()
                path.write_bytes(before)


if __name__ == '__main__':
    unittest.main()
