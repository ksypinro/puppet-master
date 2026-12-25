#!/usr/bin/env python3
"""Pure recorded-response parsing, exact trace branches and review-only plans.

This module intentionally has no subprocess, networking or desktop dependency.
"""
import argparse
import copy
import hashlib
import json
from safeio import loads, read, write_new

PARSERS = ('browser-worker@1', 'driver-envelope@1')
SCHEMAS = {'macos.driver.' + name for name in (
    'browser', 'error', 'doctor', 'app_list', 'observation', 'artifact',
    'action_result', 'process_metrics', 'host_metrics', 'evidence_export',
    'evidence_replay', 'event_export', 'replay', 'episode_summary', 'artifact_manifest')}

def parse_raw(parser, raw, request_id=None):
    """Retain raw bytes even when a pinned parser refuses their shape/version."""
    if not isinstance(raw, str) or len(raw.encode()) > 1048576:
        raise ValueError('raw adapter response exceeds limit')
    record = {'parser': parser, 'raw': raw, 'raw_sha256': hashlib.sha256(raw.encode()).hexdigest(),
              'executor': 'absent', 'status': 'parser_mismatch', 'normalized': None}
    if parser not in PARSERS:
        return record | {'status': 'unsupported_parser_version'}
    try:
        value = loads(raw)
        if not isinstance(value, dict):
            raise ValueError('object required')
        if parser == 'browser-worker@1':
            if type(value.get('ok')) is not bool or not isinstance(value.get('request_id'), str):
                raise ValueError('missing worker correlation')
            if request_id is None or value['request_id'] != request_id:
                raise ValueError('correlation mismatch')
            field = 'result' if value['ok'] else 'error'
            if set(value) != {'ok', 'request_id', field} or not isinstance(value[field], (dict, list)):
                raise ValueError('invalid worker envelope')
            if field == 'error' and (not isinstance(value[field], dict) or
                                    not all(isinstance(value[field].get(k), str) for k in ('code', 'message'))):
                raise ValueError('invalid worker error')
        else:
            required = {'schema', 'schema_version', 'result'}
            if not required <= set(value) or set(value) - required - {'request_id'}:
                raise ValueError('invalid driver envelope')
            if type(value['schema_version']) is not int or value['schema_version'] != 1 or value['schema'] not in SCHEMAS:
                return record | {'status': 'unsupported_schema_version'}
            if not isinstance(value['result'], (dict, list)):
                raise ValueError('invalid driver payload')
            if request_id is not None and value.get('request_id') != request_id:
                raise ValueError('correlation mismatch')
        return record | {'status': 'parsed', 'normalized': value}
    except (ValueError, TypeError, RecursionError):
        return record

def replay_fixture(fixture):
    if not isinstance(fixture, dict) or set(fixture) != {'schema', 'version', 'parser', 'raw', 'request_id', 'expected'}:
        raise ValueError('invalid parser fixture')
    if fixture['schema'] != 'macos.driver.parser_fixture' or type(fixture['version']) is not int or fixture['version'] != 1:
        raise ValueError('unsupported fixture schema')
    result = parse_raw(fixture['parser'], fixture['raw'], fixture['request_id'])
    return result | {'matches_expected': result['normalized'] == fixture['expected'],
                     'comparison': 'exact_normalized_value', 'migration': 'none_original_retained'}

class TraceReplay:
    """Each accepted edge has its own captured result; divergence never advances."""
    def __init__(self, trace):
        if not isinstance(trace, dict) or set(trace) != {'schema', 'version', 'start', 'nodes'}:
            raise ValueError('invalid trace shape')
        if trace['schema'] != 'macos.driver.tool_trace' or type(trace['version']) is not int or trace['version'] != 1:
            raise ValueError('unsupported trace schema')
        self.trace = copy.deepcopy(trace)
        self.nodes = self.trace['nodes']
        if not isinstance(self.nodes, dict) or not 1 <= len(self.nodes) <= 500 or trace['start'] not in self.nodes:
            raise ValueError('invalid trace nodes')
        for node, edges in self.nodes.items():
            if not isinstance(node, str) or not isinstance(edges, list) or len(edges) > 32:
                raise ValueError('invalid trace node')
            calls = set()
            for edge in edges:
                if not isinstance(edge, dict) or set(edge) != {'call', 'response', 'next'} or edge['next'] not in self.nodes:
                    raise ValueError('invalid trace edge')
                self.validate_call(edge['call'])
                key = json.dumps(edge['call'], sort_keys=True, allow_nan=False)
                if key in calls:
                    raise ValueError('ambiguous recorded branch')
                calls.add(key)
        if len(json.dumps(trace).encode()) > 16 * 1024 * 1024:
            raise ValueError('trace byte budget exceeded')
        self.node = trace['start']
        self.steps = 0

    @staticmethod
    def validate_call(call):
        if not isinstance(call, dict) or set(call) != {'operation', 'arguments'} or not isinstance(call['operation'], str) or not isinstance(call['arguments'], dict):
            raise ValueError('invalid recorded call')

    def call(self, call):
        self.validate_call(call)
        if self.steps >= 500:
            return {'status': 'replay_out_of_domain', 'reason': 'budget_exhausted', 'executor': 'absent'}
        for edge in self.nodes[self.node]:
            # Canonical JSON distinguishes false from 0 and preserves exact arguments.
            if json.dumps(edge['call'], sort_keys=True) == json.dumps(call, sort_keys=True):
                self.node = edge['next']
                self.steps += 1
                return {'status': 'recorded', 'response': copy.deepcopy(edge['response']),
                        'node': self.node, 'executor': 'absent'}
        return {'status': 'replay_out_of_domain', 'reason': 'off_trace', 'node': self.node, 'executor': 'absent'}

def reenactment_plan(replay, current_scope):
    """A human-reviewable checklist; no executable request or historical credentials."""
    if not isinstance(current_scope, str) or not current_scope.strip() or len(current_scope) > 2048:
        raise ValueError('a current user task scope is required')
    if replay.get('executor') != 'absent' or replay.get('mode') != 'evidence_playback':
        raise ValueError('expected offline evidence')
    actions = replay.get('actions', [])
    if not isinstance(actions, list) or len(actions) > 500:
        raise ValueError('invalid action collection')
    return {'schema': 'macos.driver.reenactment_plan', 'version': 1, 'executor': 'absent',
            'executable': False, 'current_task_scope': current_scope, 'historical_authority': False,
            'steps': [{'historical_action_id': a.get('action_id'),
                       'outcome': a.get('outcome', 'unknown'),
                       'next_step': 'reconcile_without_retry' if a.get('outcome') in (None, 'unknown', 'outcome_unknown') else 'resolve_current_task_transition',
                       'required_before_execution': ['current_policy_and_scope', 'fresh_process_window_tab_document_identity',
                                                     'fresh_observation_and_refs', 'current_draft_and_destination',
                                                     'new_lease_and_deadline', 'independent_postcondition']}
                      for a in actions if isinstance(a, dict)],
            'live_reenactment': 'unsupported_by_this_offline_tool'}

def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('mode', choices=('parser', 'branches', 'plan'))
    p.add_argument('--input', required=True)
    p.add_argument('--out', required=True)
    p.add_argument('--calls')
    p.add_argument('--current-scope')
    a = p.parse_args()
    data = loads(read(a.input))
    if a.mode == 'parser':
        result = replay_fixture(data)
    elif a.mode == 'branches':
        engine = TraceReplay(data)
        calls = loads(read(a.calls)) if a.calls else []
        if not isinstance(calls, list) or len(calls) > 500:
            raise ValueError('bounded call array required')
        result = {'executor': 'absent', 'results': [engine.call(c) for c in calls]}
    else:
        result = reenactment_plan(data.get('result', data), a.current_scope)
    write_new(a.out, result)

if __name__ == '__main__':
    main()
