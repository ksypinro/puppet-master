import copy
import json
import unittest
from macos_phase4_text_cases import ROOT, load, validate

class TextCaseTests(unittest.TestCase):
    def test_inventory_schema_unicode_intents_and_prerequisites(self):
        rows = load()
        self.assertGreaterEqual(len(rows),14)
        for capability in ('insert','append','clipboard'):
            cases = [row for row in rows if row['capability']==capability]
            self.assertTrue(any('model_text' in row['expected'] for row in cases))
            self.assertTrue(any('dispatch' in row['expected'] or 'result' in row['expected'] for row in cases))
    def test_wrong_expected_text_duplicate_id_and_secure_oracle_are_rejected(self):
        directory=ROOT/'evals/macos-driver/phase4'
        original=json.loads((directory/'text-cases.json').read_text()); schema=json.loads((directory/'text-cases.schema.json').read_text())
        for mutation in ('wrong_text','duplicate','secure'):
            doc=copy.deepcopy(original)
            if mutation=='wrong_text':doc['cases'][0]['expected']['model_text']='wrong'
            elif mutation=='duplicate':doc['cases'].append(copy.deepcopy(doc['cases'][0]))
            else:doc['cases'][0]['request']['control_id']='fixture.secure'
            with self.assertRaises(ValueError):validate(doc,schema)

class TextOracleTests(unittest.TestCase):
    def test_model_readback_cannot_mask_missing_duplicate_or_wrong_instance_effect(self):
        from macos_phase4_live import assert_text_effect, OracleIncomplete
        events = [dict(operation='model_text_changed', control_id='fixture.text-view', instance_id='w', value='DraftX'),
                  dict(operation='text_selection',control_id='fixture.text-view',instance_id='w',value='6:0')]
        assert_text_effect(events,0,'DraftX',6,'w')
        with self.assertRaises(AssertionError):assert_text_effect(events,0,'DraftX',6,'other')
        with self.assertRaises(AssertionError):assert_text_effect([events[0],*events],0,'DraftX',6,'w')
        with self.assertRaises(OracleIncomplete):assert_text_effect(events[:1],0,'DraftX',6,'w')
