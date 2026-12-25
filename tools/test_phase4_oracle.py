import json
import tempfile
import unittest
from pathlib import Path
from macos_phase4_live import read_oracle, assert_effect, OracleIncomplete

class OracleTests(unittest.TestCase):
    def test_wrong_target_duplicate_reset_and_missing_evidence(self):
        def event(n, **kwargs):
            return dict(schema='macos.driver.fixture_oracle', schema_version=1, run_id='r', case_id='c',
                        instance_id='w', control_instance_id='control-a', control_id='apply', sequence=n,
                        operation='apply', value='1', truncated=False, **kwargs)
        with tempfile.TemporaryDirectory() as root:
            path = Path(root) / 'oracle.jsonl'
            for records in [[event(1), event(2)], [event(1)]]:
                path.write_text(''.join(json.dumps(x)+'\n' for x in records))
                rows = read_oracle(path, 'r', 'c')
                if len(rows) == 2:
                    with self.assertRaises(AssertionError): assert_effect(rows, 0, 'apply', '1', 'w')
                else:
                    with self.assertRaises(AssertionError): assert_effect(rows, 0, 'apply', '1', 'replacement-window')
            invalid = event(1); invalid['truncated'] = True
            path.write_text(json.dumps(invalid)+'\n')
            with self.assertRaises(OracleIncomplete): read_oracle(path, 'r', 'c')
            path.write_bytes(b'{"partial":')
            with self.assertRaises(OracleIncomplete): read_oracle(path, 'r', 'c')
            with self.assertRaises(OracleIncomplete): assert_effect([], 1, 'apply', '1')

    def test_case_scoped_reset_is_an_event_not_evidence_deletion(self):
        events = [dict(operation='apply', value='1', instance_id='w'),
                  dict(operation='case_reset', value='fixture_state_only', instance_id='w'),
                  dict(operation='apply', value='1', instance_id='w')]
        assert_effect(events, 2, 'apply', '1', 'w')
        self.assertEqual(len(events), 3)
