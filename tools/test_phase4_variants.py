import unittest
from macos_phase4_variants import REQUIRED_VARIANTS, variant_errors
from check_macos_phase4_gate import current_source_inventory

class VariantTests(unittest.TestCase):
    def evidence(self):
        return {'case_id':'A01-OP-foreground_move_click','artifacts':[{'path':'oracle.jsonl','sha256':'bound'}],
                'variants':[{'variant':name,'status':'pass','oracle_independent':True,'artifact_paths':['oracle.jsonl']}
                    for name in sorted(REQUIRED_VARIANTS['A01-OP-foreground_move_click'])]}
    def testOnePointerVariantCannotQualifyAllRequiredVariants(self):
        case=self.evidence();case['variants']=case['variants'][:1]
        self.assertTrue(variant_errors(case))
        self.assertFalse(variant_errors(self.evidence()))
    def testDuplicateUnboundOrNonOracleVariantCannotPass(self):
        for field,value in [('status','unsupported'),('oracle_independent',False),('artifact_paths',['missing.json'])]:
            case=self.evidence();case['variants'][0][field]=value
            self.assertTrue(variant_errors(case))
        case=self.evidence();case['variants'].append(case['variants'][0])
        self.assertTrue(variant_errors(case))
    def testInventoryBindsWrapperSkillAndBrowserMigration(self):
        inventory=current_source_inventory()
        for path in ['skills/macos-driver/scripts/macos_driver.py','skills/macos-driver/SKILL.md',
                     'runtime/macos-driver/browser/tests/integration.py','runtime/macos-driver/browser/worker.mjs']:
            self.assertIn(path,inventory)
