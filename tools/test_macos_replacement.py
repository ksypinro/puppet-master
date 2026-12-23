import unittest
from qualify_macos_replacement import stale_action


class ReplacementTests(unittest.TestCase):
    def observation(self):
        return {'snapshot_id': 'snapshot-1', 'window_title': 'Fixture',
                'process': {'pid': 42, 'bundle_id': 'org.fixture', 'start_time_ns': '100'},
                'elements': [{'children': [{'identifier': 'fixture.apply', 'title': 'Apply',
                                           'ref': 'snapshot-1:0/1', 'role': 'AXButton'}]}]}

    def test_old_reference_is_preserved_without_rebinding(self):
        action = stale_action(self.observation())
        self.assertEqual(action['target']['ref'], 'snapshot-1:0/1')
        self.assertEqual(action['target']['pid'], 42)
        self.assertEqual(action['target']['process_start_time_ns'], '100')
        self.assertEqual(action['action'], {'kind': 'press'})

    def test_missing_or_ambiguous_button_is_refused(self):
        for count in (0, 2):
            observation = self.observation()
            children = observation['elements'][0]['children']
            observation['elements'][0]['children'] = children * count
            with self.subTest(count=count), self.assertRaises(AssertionError):stale_action(observation)


if __name__ == '__main__':unittest.main()
