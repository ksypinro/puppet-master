import copy
import json
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'harness'))
from replay import TraceReplay, parse_raw, reenactment_plan, replay_fixture
from timeline import render, render_html
from safeio import read, loads, write_new

class ReplayEngineTests(unittest.TestCase):
    def test_checked_in_parser_goldens_preserve_uint64_and_expected_rejections(self):
        root=Path(__file__).resolve().parents[1]/'datasets/replay'
        tested=0
        for path in root.glob('*.json'):
            fixture=loads(read(path))
            if fixture['schema']!='macos.driver.parser_fixture':continue
            result=replay_fixture(fixture);self.assertTrue(result['matches_expected'],path.name);tested+=1
            if fixture['expected'] is None:self.assertEqual(result['status'],'parser_mismatch')
            else:self.assertEqual(result['status'],'parsed')
        self.assertEqual(tested,5)

    def test_raw_parser_keeps_original_and_rejects_correlation_and_bad_versions(self):
        raw='{"ok":true,"request_id":"r1","result":{"state":"unknown"}}'
        parsed=parse_raw('browser-worker@1',raw,'r1')
        self.assertEqual(parsed['normalized']['result']['state'],'unknown')
        self.assertEqual(parsed['raw'],raw)
        self.assertEqual(parse_raw('browser-worker@1',raw,'r2')['status'],'parser_mismatch')
        self.assertEqual(parse_raw('browser-worker@99',raw,'r1')['status'],'unsupported_parser_version')
        for raw in ('{"ok":true', '{"ok":true,"ok":false}', 'Translated: Success!', '[1]', 'NaN'):
            self.assertEqual(parse_raw('browser-worker@1',raw,'r1')['status'],'parser_mismatch')
        driver=json.dumps({'schema':'macos.driver.host_metrics','schema_version':2,'result':{}})
        self.assertEqual(parse_raw('driver-envelope@1',driver)['status'],'unsupported_schema_version')

    def test_divergent_call_never_borrows_future_result_and_branches_are_independent(self):
        call={'operation':'profile.reconcile','arguments':{'target':'A'}}
        trace={'schema':'macos.driver.tool_trace','version':1,'start':'s','nodes':{
            's':[{'call':call,'response':{'accepted':True},'next':'end'},
                 {'call':{'operation':'driver.doctor','arguments':{}},'response':{'policy':'deny'},'next':'denied'}],
            'end':[],'denied':[]}}
        left,right=TraceReplay(trace),TraceReplay(trace)
        with patch('socket.socket',side_effect=AssertionError('network')), patch('subprocess.Popen',side_effect=AssertionError('process')):
            self.assertEqual(left.call({'operation':'shell','arguments':{'command':'touch /tmp/replay-pwned'}})['reason'],'off_trace')
            self.assertEqual(left.node,'s')
            self.assertTrue(left.call(call)['response']['accepted'])
            self.assertEqual(right.call({'operation':'driver.doctor','arguments':{}})['response']['policy'],'deny')
        self.assertEqual(right.call(call)['status'],'replay_out_of_domain')
        self.assertEqual(TraceReplay(trace).call(call),TraceReplay(trace).call(call))

    def test_trace_rejects_ambiguous_branches_and_unknown_destinations(self):
        edge={'call':{'operation':'observe','arguments':{}},'response':{},'next':'s'}
        trace={'schema':'macos.driver.tool_trace','version':1,'start':'s','nodes':{'s':[edge,edge]}}
        with self.assertRaises(ValueError):TraceReplay(trace)
        trace['nodes']['s']=[edge|{'next':'unknown'}]
        with self.assertRaises(ValueError):TraceReplay(trace)

    def test_read_only_plan_does_not_copy_old_authority_and_unknown_send_requires_reconcile(self):
        replay={'mode':'evidence_playback','executor':'absent','actions':[{'action_id':'a','outcome':'outcome_unknown','ref':'stale-ref','credentials':'secret','coordinates':[1,2]}]}
        result=reenactment_plan(replay,'Review current authorized fixture task')
        self.assertFalse(result['executable'])
        self.assertEqual(result['steps'][0]['next_step'],'reconcile_without_retry')
        for old in ('stale-ref','secret','coordinates'):self.assertNotIn(old,json.dumps(result))

    def test_html_escapes_commands_and_correlates_allowed_clock_target_evidence(self):
        envelope={'schema':'macos.driver.evidence_replay','schema_version':1,'result':{'mode':'evidence_playback','executor':'absent','complete':True,
            'events':[{'sequence':1,'action_id':'a','request_id':'r','event_type':'<script>alert(1)</script>','monotonic_ns':'100',
                       'details':json.dumps({'target_id':'tab-1','document_generation':3,'raw_text':'DO NOT DISPLAY'})}],
            'actions':[{'action_id':'a','outcome':'outcome_unknown'}]}}
        timeline=render(envelope);page=render_html(timeline)
        self.assertFalse(timeline['complete'])
        self.assertEqual(timeline['events'][0]['evidence']['document_generation'],3)
        self.assertNotIn('<script>',page);self.assertNotIn('DO NOT DISPLAY',page)
        self.assertIn('Content-Security-Policy',page)

    def test_bounded_input_rejects_symlinks_nonfinite_and_private_output_overwrite(self):
        with tempfile.TemporaryDirectory() as temp:
            path=Path(temp)/'private.json';write_new(path,{'a':1})
            self.assertEqual(path.stat().st_mode & 0o777,0o600)
            with self.assertRaises(FileExistsError):write_new(path,{'b':2})
            link=Path(temp)/'link';link.symlink_to(path)
            with self.assertRaises(OSError):read(link)
            with self.assertRaises(ValueError):read(path,1)
            with self.assertRaises(ValueError):loads('{"a":1,"a":2}')
            with self.assertRaises(ValueError):loads('{"a":NaN}')

if __name__=='__main__':unittest.main()
