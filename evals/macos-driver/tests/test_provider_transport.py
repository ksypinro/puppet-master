import json
import sys
import unittest
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'harness'))
from host import OpenRouter, HostError, MediaLedger

class Response:
    def __init__(self,value):self.raw=json.dumps(value).encode()
    def __enter__(self):return self
    def __exit__(self,*args):pass
    def read(self,limit):return self.raw[:limit]
class Opener:
    def __init__(self,value):self.value=value;self.request=None
    def open(self,request,timeout):self.request=request;return Response(self.value)

class TransportTests(unittest.TestCase):
    def host(self,value):
        host=OpenRouter.__new__(OpenRouter);host.model='fixture-model';host.key='synthetic-test-key';host.max_tokens=100
        host.opener=Opener(value);host.receipts=[];host.catalog={'supported_parameters':['response_format']}
        return host
    def test_transport_retains_observable_content_usage_and_never_reasoning(self):
        payload={'id':'request','model':'actual-model','choices':[{'finish_reason':'stop','message':{'content':'{"final":"Done"}','reasoning':'PRIVATE REASONING'}}],
                 'usage':{'total_tokens':42,'cost':.001}}
        host=self.host(payload)
        result,receipt=host.turn([{'role':'user','content':'synthetic task'}],1,MediaLedger())
        self.assertEqual(result,{'final':'Done'});self.assertEqual(receipt['tokens'],42)
        self.assertNotIn('PRIVATE REASONING',json.dumps(host.receipts))
        self.assertNotIn('synthetic-test-key',json.dumps(host.receipts))
        request=json.loads(host.opener.request.data)
        self.assertTrue(request['reasoning']['exclude'])
        self.assertTrue(request['provider']['require_parameters'])
        self.assertEqual(receipt['observable_output'],'{"final":"Done"}')
    def test_truncated_response_keeps_known_cost_and_tokens(self):
        host=self.host({'id':'r','choices':[{'finish_reason':'length','message':{'content':'partial'}}],
                        'usage':{'total_tokens':99,'cost':.01}})
        with self.assertRaises(HostError) as error:host.turn([],1,MediaLedger())
        self.assertEqual(error.exception.receipt['tokens'],99)
        self.assertEqual(error.exception.receipt['cost_usd'],.01)
    def test_http_status_is_available_without_error_body_or_key(self):
        import io
        import urllib.error
        host=self.host({})
        class Denied:
            def open(self, request, timeout):
                raise urllib.error.HTTPError('https://openrouter.ai/api/v1/chat/completions',403,'Forbidden',{},
                                            io.BytesIO(b'sensitive upstream content'))
        host.opener=Denied()
        with self.assertRaises(HostError) as error:host.turn([],1,MediaLedger())
        self.assertEqual(error.exception.http_status,403)
        self.assertNotIn('sensitive',str(error.exception))
        self.assertNotIn('synthetic-test-key',str(error.exception))

    def test_provider_error_body_is_not_echoed(self):
        host=self.host({'error':{'message':'sensitive upstream content'}})
        with self.assertRaises(HostError) as error:host.turn([],1,MediaLedger())
        self.assertNotIn('sensitive upstream content',str(error.exception))
if __name__=='__main__':unittest.main()
