import unittest
from macos_phase4_refusals import require_refused,payload
from macos_phase4_positive import assert_no_effect

class RefusalEvidenceTests(unittest.TestCase):
    def testUncertainOrEmittedRefusalNeverCountsAsZeroEffect(self):
        require_refused({'dispatch':'not_dispatched','emitted_units':0})
        for result in [{'dispatch':'unknown','emitted_units':0},{'dispatch':'not_dispatched','emitted_units':1},{'dispatch':'dispatched','emitted_units':0}]:
            with self.assertRaises(AssertionError):require_refused(result)
    def testKeyboardPayloadDoesNotConfuseKeyWithIdempotencyKey(self):
        result=payload({'ref':{}},'key','once',key='right')
        self.assertEqual(result['key'],'right');self.assertEqual(result['idempotency_key'],'once')
    def testReplayPayloadKeepsIssuedIdentityAndOriginalKey(self):
        ref={'element_token':'issued','process_generation':'original'}
        result=payload({'ref':ref},'press','once-only')
        self.assertEqual(result['ref'],ref);self.assertEqual(result['idempotency_key'],'once-only')
        self.assertEqual(result['delivery']['delivery'],'semantic_ax')
    def testWrongTargetAndInterferenceAreNotSilentlyIgnored(self):
        for operation in ['interference','control_replaced','submit','draft_changed']:
            with self.assertRaises(AssertionError):assert_no_effect([{'operation':operation}])


class LabelResolutionTests(unittest.TestCase):
    def testIncompleteAndDuplicateLabelsNeverResolve(self):
        from macos_phase4_refusals import resolve_unique_label
        from macos_phase4_live import CaseBlocked
        node={'ref':{'element_token':'issued'},'attributes':[{'name':'AXTitle','availability':'available','value':{'type':'string','value':'Duplicate'}}]}
        for observation in [dict(coverage={'verdict':'incomplete'},nodes=[node]),
                            dict(coverage={'verdict':'unique'},nodes=[node,node]),
                            dict(coverage={'verdict':'unique'},nodes=[dict(node,continuation_token='more')])]:
            with self.assertRaises(CaseBlocked):resolve_unique_label(observation,'Duplicate')
        self.assertEqual(resolve_unique_label(dict(coverage={'verdict':'unique'},nodes=[node]),'Duplicate'),node)
