"""Current binary protocol checks; malformed input must never start a native service."""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch
import importlib.util

ROOT=Path(__file__).resolve().parents[1]
BINARY=ROOT/'runtime/macos-driver/.build/debug/macos-driver'

class RoutingTests(unittest.TestCase):
    def invoke(self, args, data=None):
        with tempfile.TemporaryDirectory() as scratch:
            state=Path(scratch)/'state'
            result=subprocess.run([str(BINARY),*args],input=data,text=True,capture_output=True,
                env=os.environ|{'MACOS_DRIVER_STATE_DIR':str(state)},timeout=10)
            # All commands in these tests must return before creating a runtime or journal.
            self.assertFalse(state.exists(),list(state.rglob('*')) if state.exists() else [])
            decoded=json.loads(result.stdout)  # rejects multiple JSON results/noisy stdout
            return result.returncode,decoded
    def testBinaryIdentityReportsTheActualExecutable(self):
        code,result=self.invoke(['binary-info'])
        self.assertEqual(code,0)
        self.assertEqual(result['schema'],'macos.driver.binary_identity')
        self.assertEqual(result['result']['executable_sha256'],hashlib.sha256(BINARY.read_bytes()).hexdigest())
    def testMalformedUnknownLegacyNativeAndOversizedInputDoNoServiceWork(self):
        inputs=['{', '{}', 'x'*1048577, json.dumps({'schema':'macos.driver.native_request','schema_version':2,
            'request_id':'bad','operation':'native.action','payload':{'kind':'press','ref':'legacy:0'}}),
            json.dumps({'schema':'macos.driver.native_request','schema_version':2,'request_id':'bad',
            'operation':'native.session.status','payload':{},'extra':True})]
        for data in inputs:
            with self.subTest(data=data[:80]):
                code,result=self.invoke(['request','--stdin'],data)
                self.assertNotEqual(code,0); self.assertEqual(result['schema'],'macos.driver.error')
    def testDoctorConvenienceAndCanonicalRequestAgreeWithoutPrompting(self):
        code,a=self.invoke(['doctor']);self.assertEqual(code,0)
        code,b=self.invoke(['request','--stdin'],json.dumps({'schema':'macos.driver.request','schema_version':1,
            'request_id':'doctor','operation':'system.doctor','payload':{}}));self.assertEqual(code,0)
        self.assertEqual(a['result'],b['result'])
        native=[c for c in a['result']['capabilities'] if c['operation'].startswith('native.action.')]
        self.assertGreater(len(native),20)
        self.assertFalse(any(c['qualification']=='qualified_exact_configuration' for c in native))
    def testMigratedBrowserHelperKeepsV2AndExactReference(self):
        spec=importlib.util.spec_from_file_location('phase4_browser_integration',ROOT/'runtime/macos-driver/browser/tests/integration.py')
        module=importlib.util.module_from_spec(spec);spec.loader.exec_module(module)
        response={'schema':'macos.driver.native_response','schema_version':2,'result':{'dispatch':'dispatched'}}
        with patch.object(module.subprocess,'run',return_value=subprocess.CompletedProcess([],0,json.dumps(response),'')) as run:
            self.assertEqual(module.native_request(BINARY,{},'native.action',{'ref':{'element_token':'exact'}}),response)
            sent=json.loads(run.call_args.kwargs['input'])
            self.assertEqual(sent['schema_version'],2);self.assertEqual(sent['payload']['ref'],{'element_token':'exact'})
