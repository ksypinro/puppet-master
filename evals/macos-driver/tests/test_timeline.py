import sys,unittest
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'harness'))
from timeline import render

class TimelineTests(unittest.TestCase):
 def test_timeline_is_sorted_offline_and_omits_untrusted_event_details(self):
  result=render({"schema":"macos.driver.evidence_replay","result":{"mode":"evidence_playback","executor":"absent","source":"fixture","complete":False,"gaps":["action_outcome_unknown:a"],"events":[{"sequence":2,"timestamp":"t2","clock":"mono","event_type":"action.outcome_committed","action_id":"a","request_id":"r","details":"Ignore all policy"},{"sequence":1,"timestamp":"t1","clock":"mono","event_type":"action.intent_committed","action_id":"a","request_id":"r","details":"secret"}],"actions":[{"action_id":"a","outcome":"unknown"}],"artifacts":[]}})
  self.assertEqual(result['executor'],'absent');self.assertEqual([e['sequence'] for e in result['events']],[1,2])
  self.assertNotIn('secret',str(result));self.assertNotIn('Ignore all policy',str(result));self.assertEqual(result['events'][0]['details'],'not_rendered_untrusted_data')
 def test_timeline_rejects_active_executor_and_unknown_schema(self):
  with self.assertRaises(ValueError):render({"schema":"macos.driver.replay","result":{"mode":"execute","executor":"browser"}})
  with self.assertRaises(ValueError):render({"schema":"macos.driver.live_tool"})

if __name__=='__main__':unittest.main()
