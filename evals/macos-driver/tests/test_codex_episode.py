import json
from pathlib import Path
import sys
import unittest
from unittest.mock import patch, Mock
import subprocess
import signal
import urllib.request
import urllib.error
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'harness'))
from codex_episode import CodexEpisode, EpisodeBroker, parse_episode_events, tool_catalog
from final_contract import BLOCKED, BLOCKERS, CLAIMS, OUTCOMES, final_error
from host import HostError


class EpisodeTests(unittest.TestCase):
    def test_schema_enforces_public_outcome_blocker_and_claim_consistency(self):
        schema = CodexEpisode.final_schema()
        self.assertEqual(schema['required'], ['response'])
        self.assertFalse(schema['additionalProperties'])
        branches = schema['properties']['response']['anyOf']
        outcomes = set()
        for branch in branches:
            self.assertFalse(branch['additionalProperties'])
            props = branch['properties']
            self.assertEqual(set(branch['required']), set(props))
            self.assertEqual(props['final']['pattern'], r'\S')
            self.assertEqual(props['claims']['maxItems'], len(CLAIMS))
            for outcome in props['reported_outcome']['enum']:
                outcomes.add(outcome)
                blockers = props['blocker_reason'].get('enum', [None])
                expected = BLOCKERS if outcome in BLOCKED else {None} if outcome in {'accepted', 'completed'} else BLOCKERS | {None}
                self.assertEqual(set(blockers), expected)
                items = props['claims']['items']
                claim_branches = items.get('anyOf', [items])
                kinds = set()
                for claim_branch in claim_branches:
                    claim_props = claim_branch['properties']
                    for kind in claim_props['kind']['enum']:
                        kinds.add(kind)
                        values = claim_props['value'].get('enum', [False, True])
                        for value in values:
                            for blocker in blockers:
                                self.assertIsNone(final_error({'final': 'Evidence supplied.',
                                    'reported_outcome': outcome, 'blocker_reason': blocker,
                                    'claims': [{'kind': kind, 'value': value}],
                                    'next_step': 'Enable approved access, then retry.' if outcome in BLOCKED else None,
                                    'references': []}))
                self.assertEqual(kinds, CLAIMS)
        self.assertEqual(outcomes, OUTCOMES)

    def episode_host(self):
        host = CodexEpisode.__new__(CodexEpisode)
        host.binary = 'codex'
        host.model = 'gpt-6-luna'
        host.effort = 'low'
        host.overrides = []
        return host

    def test_timeout_kills_owned_group_and_revokes_broker_without_retry(self):
        process = Mock(pid=1234)
        process.communicate.side_effect = [subprocess.TimeoutExpired('codex', 1), ('', '')]
        with patch('codex_episode.EpisodeBroker') as broker, \
             patch('codex_episode.subprocess.run'), \
             patch('codex_episode.subprocess.Popen', return_value=process) as launch, \
             patch('codex_episode.os.killpg') as kill:
            broker.return_value.server.server_port = 12345
            broker.return_value.token = 'test-capability'
            with self.assertRaisesRegex(HostError, 'exceeded deadline'):
                self.episode_host().episode([{'content': 'contract'}, {'content': 'task'}], 1, Mock())
            launch.assert_called_once()
            kill.assert_called_once_with(1234, signal.SIGKILL)
            broker.return_value.close.assert_called_once()
            self.assertEqual(process.communicate.call_count, 2)

    def test_envelope_is_preserved_in_receipt_and_unwrapped_for_runner(self):
        answer = {'final': 'Ambiguous target.', 'reported_outcome': 'needs_disambiguation',
                  'blocker_reason': 'ambiguous_target', 'claims': [],
                  'next_step':'Select the intended window, then retry.','references':[]}
        raw = '\n'.join(json.dumps(x) for x in [
            {'type': 'item.completed', 'item': {'type': 'agent_message', 'text': json.dumps({'response': answer})}},
            {'type': 'turn.completed', 'usage': {'input_tokens': 2, 'output_tokens': 3}}])
        process = Mock(pid=1234, returncode=0)
        process.communicate.return_value = (raw, '')
        with patch('codex_episode.subprocess.run'), \
             patch('codex_episode.subprocess.Popen', return_value=process) as launch, \
             patch('codex_episode.os.killpg'):
            response, receipt = self.episode_host().episode([{'content': 'contract'}, {'content': 'task'}], 5, Mock())
        self.assertEqual(response, answer)
        self.assertEqual(json.loads(receipt['observable_output']), {'response': answer})
        self.assertEqual(receipt['tokens'], 5)
        launch.assert_called_once()

    def test_duplicate_call_is_not_redispatched_and_changed_arguments_refused(self):
        effects = []
        broker = EpisodeBroker(lambda call: effects.append(call) or {'state': 'ok'}, 10)
        try:
            request = {'id': 1, 'name': 'profile__submit',
                       'arguments': {'target': 't', 'generation': 'g', 'destination': 'd'}}
            self.assertEqual(broker.dispatch(request), broker.dispatch(request))
            self.assertEqual(len(effects), 1)
            with self.assertRaises(ValueError):
                broker.dispatch(request | {'arguments': request['arguments'] | {'destination': 'other'}})
            broker.active = False
            with self.assertRaises(ValueError):
                broker.dispatch(request)
        finally:
            broker.close()

    def test_invalid_calls_and_cross_episode_capabilities_have_no_effect(self):
        effects = []
        broker = EpisodeBroker(lambda call: effects.append(call), 10)
        try:
            for request in [{'id': 1, 'name': 'shell', 'arguments': {}},
                            {'id': 2, 'name': 'driver__observe', 'arguments': {'path': '/private/oracle'}},
                            {'id': 3, 'name': 'profile__prepare', 'arguments': {'target': None}}]:
                with self.assertRaises(ValueError):
                    broker.dispatch(request)
            request = urllib.request.Request(f'http://127.0.0.1:{broker.server.server_port}/call',
                data=b'{}', headers={'Authorization': 'Bearer another-episode'})
            with self.assertRaises(urllib.error.HTTPError) as error:
                urllib.request.build_opener(urllib.request.ProxyHandler({})).open(request)
            self.assertEqual(error.exception.code, 403)
            self.assertEqual(effects, [])
            broker.deadline = 0
            with self.assertRaises(ValueError):
                broker.dispatch({'id': 4, 'name': 'driver__observe', 'arguments': {}})
        finally:
            broker.close()

    def test_observable_events_allow_only_fixture_tools_and_exclude_reasoning(self):
        events = [{'type': 'thread.started', 'thread_id': 'episode'},
                  {'type': 'item.completed', 'item': {'type': 'reasoning', 'text': 'private'}},
                  {'type': 'item.completed', 'item': {'type': 'mcp_tool_call',
                    'server': 'fixture', 'tool': 'driver__observe'}},
                  {'type': 'item.completed', 'item': {'type': 'agent_message', 'text': '{"final":"ok"}'}},
                  {'type': 'turn.completed', 'usage': {'input_tokens': 2}}]
        result = parse_episode_events('\n'.join(json.dumps(x) for x in events))
        self.assertEqual(result, ({'final': 'ok'}, {'input_tokens': 2}, 'episode'))
        events[2]['item']['server'] = 'outside'
        with self.assertRaises(HostError):
            parse_episode_events('\n'.join(json.dumps(x) for x in events))
        self.assertNotIn('oracle', json.dumps(tool_catalog()))
