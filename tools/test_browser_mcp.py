#!/usr/bin/env python3
"""Offline checks of the browser MCP server: tool definitions, request mapping and replies."""
import base64
import importlib.util
import json
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location('browser_mcp', ROOT / 'skills/macos-driver/scripts/browser_mcp.py')
mcp = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(mcp)


class BrowserMCPTests(unittest.TestCase):
    def test_every_tool_maps_to_a_published_operation(self):
        schema = json.loads((ROOT / 'runtime/macos-driver/Schemas/macos-driver.schema.json').read_text())['$defs']
        payloads = {}
        for entry in schema['driverRequest']['oneOf']:
            fields = entry['allOf'][1]['properties']
            payloads[fields['operation']['const']] = schema[fields['payload']['$ref'].rsplit('/', 1)[1]]
        for name, (operation, changes, _, properties, _) in mcp.TOOLS.items():
            if name == 'browser_tabs':
                continue
            accepted = payloads[operation].get('properties', {})
            self.assertLessEqual(set(properties), set(accepted), name)
            self.assertEqual(changes, 'idempotency_key' in accepted, name)
        for operation, changes, needed in mcp.TAB_ACTIONS.values():
            self.assertEqual(changes, 'idempotency_key' in payloads[operation].get('properties', {}))
            self.assertLessEqual(set(needed), set(payloads[operation].get('properties', {})))

    def test_no_argument_can_approve_a_step(self):
        for tool in mcp.catalog():
            self.assertFalse([key for key in tool['inputSchema']['properties'] if 'confirm' in key or 'approv' in key or key.startswith('_')])
        for extra in ('_user_confirmed', 'confirmed', 'idempotency_key'):
            with self.assertRaises(mcp.ToolError):
                mcp.plan('browser_pointer', {'kind': 'click', 'ref': 'e1', extra: 'x'})

    def test_requests(self):
        operation, payload = mcp.plan('browser_pointer', {'kind': 'click', 'ref': 'e1', 'x': None})
        self.assertEqual((operation, payload['ref'], 'x' in payload), ('browser.pointer', 'e1', False))
        self.assertTrue(payload['idempotency_key'])
        self.assertEqual(mcp.plan('browser_snapshot', {}), ('browser.snapshot', {}))
        self.assertEqual(mcp.plan('browser_tabs', {'action': 'select', 'target_id': 't'}), ('browser.tabs.select', {'target_id': 't'}))
        for bad in ({'action': 'close'}, {'action': 'list', 'url': 'https://example.com/'}, {'action': 'other'}, {}):
            with self.assertRaises(mcp.ToolError):
                mcp.plan('browser_tabs', bad)

    def test_page_text_and_pictures_are_presented_plainly(self):
        shown = mcp.present({'title': 'T', 'snapshot': '- button "Go" [ref=e1]'})
        self.assertTrue(shown[0]['text'].endswith('\n\n- button "Go" [ref=e1]'))
        with tempfile.TemporaryDirectory() as folder:
            picture = Path(folder) / 'a.jpg'
            picture.write_bytes(b'\xff\xd8picture')
            shown = mcp.present({'media_type': 'image/jpeg', 'path': str(picture), 'width': 3, 'sha256': 'x'})
        self.assertEqual(base64.b64decode(shown[0]['data']), b'\xff\xd8picture')
        self.assertNotIn(folder, json.dumps(shown))

    def test_protocol(self):
        class Fake:
            def request(self, operation, payload):
                raise mcp.ToolError('USER_DECLINED: The user did not approve browser.launch.')
        ask = lambda method, **params: mcp.answer({'jsonrpc': '2.0', 'id': 1, 'method': method, 'params': params}, Fake())
        self.assertEqual(ask('initialize', protocolVersion='1999-01-01')['result']['protocolVersion'], mcp.PROTOCOLS[0])
        self.assertIsNone(mcp.answer({'jsonrpc': '2.0', 'method': 'notifications/initialized'}, Fake()))
        self.assertEqual(ask('resources/list')['error']['code'], -32601)
        self.assertEqual(len(ask('tools/list')['result']['tools']), 12)
        refused = ask('tools/call', name='browser_navigate', arguments={'go': 'back'})['result']
        self.assertTrue(refused['isError'])
        self.assertIn('USER_DECLINED', refused['content'][0]['text'])
        self.assertIn('browser_open', refused['content'][0]['text'])


if __name__ == '__main__':
    unittest.main()
