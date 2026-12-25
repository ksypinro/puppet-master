import unittest
from macos_phase4_scroll import bounded_search, completed_step, assert_targeted_movement, INNER, OUTER


class ScrollSearchTests(unittest.TestCase):
    def run_search(self, offsets, keys=None, identities=None, generations=None, end=False, budget=32):
        calls = []
        samples = []
        for i, offset in enumerate(offsets):
            samples.append(dict(identity=(identities or ['same'] * len(offsets))[i],
                generation=(generations or list(range(1, len(offsets) + 1)))[i], node=i,
                state=dict(offset=offset, visible_keys=(keys or [[]] * len(offsets))[i], at_end=end)))
        iterator = iter(samples)
        result = bounded_search(lambda: next(iterator), calls.append, maximum_steps=budget, clock=lambda: 0)
        return result, calls

    def test_finds_virtual_row_after_fresh_steps(self):
        self.assertEqual(self.run_search([0, 120, 240], [[], [], ['row173']]), (('found', 2), [0, 1]))

    def test_frozen_viewport_stops_after_two_steps(self):
        self.assertEqual(self.run_search([0, 0, 0]), (('no_progress', 2), [0, 1]))

    def test_duplicate_and_edge_emit_nothing(self):
        self.assertEqual(self.run_search([0], [['row173', 'row173']]), (('ambiguous', 0), []))
        self.assertEqual(self.run_search([100], end=True), (('edge_reached', 0), []))

    def test_replacement_and_stale_generation_stop(self):
        self.assertEqual(self.run_search([0, 120], identities=['old', 'new'])[0], ('stale_container', 1))
        self.assertEqual(self.run_search([0, 120], generations=[1, 1])[0], ('stale_container', 1))

    def test_budget_includes_final_observation(self):
        self.assertEqual(self.run_search([0, 120], budget=1)[0], ('budget_exhausted', 1))
        self.assertEqual(self.run_search([0, 120], [[], ['row173']], budget=1)[0], ('found', 1))

    def test_repeated_viewport_stops(self):
        self.assertEqual(self.run_search([0, 120, 0])[0], ('repeated_viewport', 2))

    def test_deadline_after_observation_prevents_step(self):
        times = iter([0, 0, 46])
        calls = []
        self.assertEqual(bounded_search(lambda: {}, calls.append, clock=lambda: next(times)), ('deadline', 0))
        self.assertEqual(calls, [])

    def test_uncertain_step_is_not_retried(self):
        calls = []
        def step(node):
            calls.append(node)
            completed_step(dict(dispatch='dispatched', outcome='cancelled', cleanup='complete', emitted_units=2), 4)
        with self.assertRaises(AssertionError):
            bounded_search(lambda: dict(identity='same', generation=1, node=1,
                state=dict(offset=0, visible_keys=[], at_end=False)), step, clock=lambda: 0)
        self.assertEqual(calls, [1])

    def test_complete_receipt_requires_exact_prefix_and_cleanup(self):
        receipt = dict(dispatch='dispatched', outcome='completed', cleanup='complete', emitted_units=4)
        completed_step(receipt, 4)
        for key, value in [('dispatch', 'unknown'), ('outcome', 'unknown'), ('cleanup', 'unknown'), ('emitted_units', 2)]:
            with self.assertRaises(AssertionError):
                completed_step(dict(receipt, **{key: value}), 4)

    def test_private_oracle_rejects_wrong_container(self):
        before = {INNER: dict(offset=0, container_identity='inner'), OUTER: dict(offset=0, container_identity='outer')}
        after = {INNER: dict(offset=120, container_identity='inner'), OUTER: dict(offset=0, container_identity='outer')}
        assert_targeted_movement(before, after, INNER)
        after[OUTER]['offset'] = 120
        with self.assertRaises(AssertionError):
            assert_targeted_movement(before, after, INNER)

if __name__ == '__main__':
    unittest.main()
