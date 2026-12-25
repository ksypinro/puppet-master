import json
import unittest
from unittest.mock import patch
from macos_phase4_live import CaseBlocked
from macos_phase4_menu import continuity, resolve_item, confirmed_call, check_commits, await_modal


def observation(items=(), witness='window'):
    def node(token, role, parent=None, attrs=()):
        return dict(token=token, role=role, parent_token=parent,
            ref=dict(producer_id='p', session_epoch='s', worker_epoch='w', process_generation='proc', window_token='root', element_token=token),
            attributes=[dict(name=k, availability='available', value=dict(type='string', value=v)) for k,v in attrs])
    nodes = [node('root', 'AXWindow')]
    scopes = set()
    for i, (chain, command, title) in enumerate(items):
        scope = chain.split('/')[0]
        if scope not in scopes:
            scopes.add(scope)
            nodes += [node(scope, 'AXPopUpButton', 'root', [('AXIdentifier','fixture.menu.'+scope)]),
                node(scope+'/menu', 'AXMenu', scope),
                node(scope+'/nested-owner', 'AXMenuItem', scope+'/menu',
                     [('AXHelp', json.dumps(dict(owner='owner', chain=scope, command='open_nested')))]),
                node(scope+'/submenu', 'AXMenu', scope+'/nested-owner')]
        nodes.append(node(str(i), 'AXMenuItem', scope+('/submenu' if chain.endswith('/nested') else '/menu'),
            [('AXHelp', json.dumps(dict(owner='owner', chain=chain, command=command))), ('AXTitle', title)]))
    return dict(nodes=nodes, window_witness=witness, coverage=dict(verdict='unique'))



class MenuAdapterTests(unittest.TestCase):
    def test_scoped_duplicate_labels_resolve_exact_commands(self):
        o = observation([('left', 'a', 'Duplicate'), ('right', 'b', 'Duplicate')])
        self.assertEqual(resolve_item(o, 'owner', 'right', 'b')['ref']['element_token'], '1')
        with self.assertRaises(CaseBlocked): resolve_item(o, 'owner', 'left', 'b')

    def test_duplicate_command_identity_is_ambiguous(self):
        with self.assertRaises(CaseBlocked):
            resolve_item(observation([('left', 'a', 'A')] * 2), 'owner', 'left', 'a')

    def test_nested_chain_cannot_skip_scope(self):
        o = observation([('left/nested', 'run', 'Run')])
        with self.assertRaises(CaseBlocked): resolve_item(o, 'owner', 'left', 'run')
        self.assertIsNotNone(resolve_item(o, 'owner', 'left/nested', 'run'))

    def test_replaced_window_and_incomplete_tree_refuse(self):
        o = observation([('left', 'a', 'A')])
        with self.assertRaises(CaseBlocked): resolve_item(o, 'owner', 'left', 'a', ('another',))
        o['coverage']['verdict'] = 'incomplete'
        with self.assertRaises(CaseBlocked): resolve_item(o, 'owner', 'left', 'a')

    def test_spoofed_chain_metadata_cannot_override_public_ancestry(self):
        o = observation([('left', 'a', 'A'), ('right', 'b', 'B')])
        target = next(n for n in o['nodes'] if n['token'] == '0')
        target['parent_token'] = 'right/menu'
        with self.assertRaises(CaseBlocked): resolve_item(o, 'owner', 'left', 'a')
        target['parent_token'] = '0'
        with self.assertRaises(CaseBlocked): resolve_item(o, 'owner', 'left', 'a')
        target['parent_token'] = 'missing'
        with self.assertRaises(CaseBlocked): resolve_item(o, 'owner', 'left', 'a')

    def test_partial_unknown_and_false_verification_stop(self):
        r = dict(dispatch='dispatched', outcome='completed', cleanup='not_required', emitted_units=1, verification='unverified')
        confirmed_call(r)
        for key, value in [('dispatch', 'unknown'), ('outcome', 'cancelled'), ('cleanup', 'unknown'), ('emitted_units', 0), ('verification', 'verified')]:
            with self.assertRaises(AssertionError): confirmed_call(dict(r, **{key: value}))

    def test_callback_oracle_rejects_duplicate_and_wrong_commands(self):
        e = dict(operation='menu_commit', value='left.run')
        check_commits([e], 'menu_commit', ['left.run'])
        with self.assertRaises(AssertionError): check_commits([e,e], 'menu_commit', ['left.run'])
        with self.assertRaises(AssertionError): check_commits([e], 'menu_commit', ['right.run'])

    @patch('macos_phase4_menu.time.sleep')
    def test_delayed_modal_requires_fresh_same_identity_public_completion(self, sleep):
        o = observation(); states = iter(['pending', 'dismissed']); calls = []
        def observe():
            calls.append(1)
            return o, dict(owner='owner', sheet='sheet', state=next(states))
        self.assertEqual(await_modal(observe, 'owner', 'sheet', continuity(o), clock=lambda: 0), 'dismissed')
        self.assertEqual(len(calls), 2)

    @patch('macos_phase4_menu.time.sleep')
    def test_unknown_modal_is_bounded_without_mutation_or_retry(self, sleep):
        o = observation(); calls = []
        def observe():
            calls.append(1)
            return o, dict(owner='owner', sheet='sheet', state='pending')
        self.assertEqual(await_modal(observe, 'owner', 'sheet', continuity(o), clock=lambda: 0), 'unconfirmed')
        self.assertEqual(len(calls), 20)

    def test_other_sheet_cannot_prove_dismissal(self):
        o = observation()
        self.assertEqual(await_modal(lambda: (o, dict(owner='owner', sheet='replacement', state='dismissed')),
            'owner', 'sheet', continuity(o), clock=lambda: 0), 'identity_changed')

    def test_deadline_during_observation_cannot_claim_success(self):
        o = observation(); clock = iter([0, 0, 3])
        self.assertEqual(await_modal(lambda: (o, dict(owner='owner', sheet='sheet', state='dismissed')),
            'owner', 'sheet', continuity(o), clock=lambda: next(clock)), 'unconfirmed')

    def test_adapter_requires_explicit_instrumented_build(self):
        from macos_phase4_live import FAULT_BUILD_CASES, SUPPORTED_CASES, FAULT_CASES
        self.assertIn('A01-OP-menu_modal', SUPPORTED_CASES)
        self.assertIn('A01-OP-menu_modal', FAULT_BUILD_CASES)
        self.assertNotIn('A01-OP-menu_modal', FAULT_CASES)

if __name__ == '__main__': unittest.main()
