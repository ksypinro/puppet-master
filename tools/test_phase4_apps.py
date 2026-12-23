import unittest
from unittest import mock
from macos_phase4_apps import display,require_mode,OwnedAppProcess
from macos_phase4_live import CaseBlocked


def node(role,**attributes):
    return dict(role=role,child_count=1 if role=='AXScrollArea' else 0,attributes=[dict(name=k,availability='available',value=v) for k,v in attributes.items()])


def text(value,y):
    return node('AXStaticText',AXValue=dict(type='string',value=value),AXPosition=dict(x=10,y=y),AXSize=dict(width=20,height=10))


class RealAppGuardTests(unittest.TestCase):
    def testResultIsBoundToInputDisplayInsteadOfNumericLookingHistory(self):
        container=node('AXScrollArea',AXIdentifier=dict(type='string',value='StandardInputView'),
            AXPosition=dict(x=0,y=50),AXSize=dict(width=100,height=30))
        observation=dict(nodes=[text('12+8',20),container,text('\u200e20',55)])
        self.assertEqual(display(observation),'20')
        observation['nodes'].append(text('60',55))
        with self.assertRaises(CaseBlocked):display(observation)
    def testModeMustBeUniqueAndExact(self):
        basic=node('AXButton',AXIdentifier=dict(type='string',value='Mode: basic; unitConversion: false'))
        require_mode(dict(nodes=[basic]),'Mode: basic; unitConversion: false')
        for nodes in [[],[basic,basic]]:
            with self.assertRaises(CaseBlocked):require_mode(dict(nodes=nodes),'Mode: basic; unitConversion: false')
        with self.assertRaises(CaseBlocked):require_mode(dict(nodes=[basic]),'Mode: scientific; unitConversion: false')
    def testUnknownIdentityNeverAuthorizesTermination(self):
        session=mock.Mock();session.apps.return_value=[dict(pid=123,generation_token=None)]
        process=OwnedAppProcess(session,dict(pid=123,generation_token='owned'))
        with mock.patch('macos_phase4_apps.os.kill') as kill:
            self.assertIsNone(process.poll())
            with self.assertRaises(RuntimeError):process.terminate()
            self.assertTrue(all(call.args==(123,0) for call in kill.call_args_list))
    def testAbsentProcessAndReusedPidAreNotSignalled(self):
        session=mock.Mock();session.apps.return_value=[dict(pid=123,generation_token='new-process')]
        process=OwnedAppProcess(session,dict(pid=123,generation_token='owned'))
        with mock.patch('macos_phase4_apps.os.kill') as kill:
            self.assertEqual(process.poll(),0);process.terminate()
            self.assertTrue(all(call.args==(123,0) for call in kill.call_args_list))
        with mock.patch('macos_phase4_apps.os.kill',side_effect=ProcessLookupError):self.assertEqual(process.poll(),0)
