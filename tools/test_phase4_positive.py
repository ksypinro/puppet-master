import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch
import macos_phase4_live as live
import macos_phase4_positive as positive
from macos_phase4_variants import variant_errors

def setUpModule():
    """Keep session journals out of the real Application Support directory."""
    root = tempfile.TemporaryDirectory()
    unittest.addModuleCleanup(root.cleanup)
    patcher = patch.object(live, 'JOURNAL_ROOT', Path(root.name) / 'j')
    patcher.start()
    unittest.addModuleCleanup(patcher.stop)


class PositiveAdapterTests(unittest.TestCase):
    def testFixtureRequestsUseTheDocumentedStdinRoute(self):
        with tempfile.TemporaryDirectory() as root:
            case=Path(root)/'case';case.mkdir();scratch=Path(root)/'owned';scratch.mkdir()
            with patch.object(live.tempfile,'mkdtemp',return_value=str(scratch)):
                session=live.FixtureSession(Path('/driver'),Path('/fixture'),case,'case')
            result=subprocess.CompletedProcess([],0,json.dumps({'result':{'state':'stopped'}}),'')
            with patch.object(live.subprocess,'run',return_value=result) as run:
                session.request('native.session.status',{})
            self.assertEqual(run.call_args.args[0],['/driver','request','--stdin'])
            envelope=json.loads(run.call_args.kwargs['input'])
            self.assertEqual(envelope['operation'],'native.session.status')
            self.assertEqual(envelope['schema_version'],2)
    def testObservationMetadataDoesNotMaskWrongOrDuplicateModelEffects(self):
        metadata=[dict(operation='focus',value='focused',instance_id='w'),dict(operation='input_event',value='{}',instance_id='w')]
        effect=dict(operation='pointer_single',value='accepted',instance_id='w')
        live.assert_effect([*metadata,effect],0,'pointer_single','accepted','w')
        for events in [[*metadata,effect,effect],[*metadata,dict(effect,instance_id='other')],[*metadata,dict(effect,operation='apply')]]:
            with self.assertRaises(AssertionError):live.assert_effect(events,0,'pointer_single','accepted','w')
    def testRefusalRejectsInputEvenWithoutModelEffect(self):
        positive.assert_no_effect([dict(operation='focus')])
        for operation in ['input_event','apply','pointer_single','model_text_changed']:
            with self.assertRaises(AssertionError):positive.assert_no_effect([dict(operation=operation)])
    def testPositiveReceiptDoesNotAcceptUnknownDispatchOrTruncatedPrefix(self):
        positive.require_receipt(dict(dispatch='dispatched',outcome='completed',emitted_units=6),6)
        for receipt in [dict(dispatch='unknown',outcome='unknown'),dict(dispatch='dispatched',outcome='completed',emitted_units=5)]:
            with self.assertRaises(AssertionError):positive.require_receipt(receipt,6)
    def testWrongWindowInputCannotSupplyVariantEvidence(self):
        class Session:
            def events(self):return [dict(instance_id='other',operation='input_event',value='{}')]
        with self.assertRaises(AssertionError):positive.events_after(Session(),0,'owned')
    def testVariantRecordsRemainBoundToTheCopiedOracle(self):
        class Session:
            variants=[]
            def events(self):return [dict(operation='instance')]
        session=Session()
        positive.variant(session,'move',0)
        case={'case_id':'A01-OP-foreground_move_click','variants':session.variants,'artifacts':[{'path':'oracle.jsonl'}]}
        self.assertTrue(variant_errors(case)) # Missing left-single/double/right is never promoted.
        self.assertEqual(session.variants[0]['observed_sequence'],1)

class FixtureCommandTests(unittest.TestCase):
    def testCommandIsPrivateOnceIdentifiedAndNeverSentToDriver(self):
        with tempfile.TemporaryDirectory() as root:
            case=Path(root)/'case';case.mkdir();scratch=Path(root)/'owned';scratch.mkdir()
            with patch.object(live.tempfile,'mkdtemp',return_value=str(scratch)):
                session=live.FixtureSession(Path('/driver'),Path('/fixture'),case,'case')
            session.command_dir.mkdir(mode=0o700)
            command_id=session.command('snapshot_clipboard','owned-window')
            path=session.command_dir/'command.json';record=json.loads(path.read_text())
            self.assertEqual(record,{'id':command_id,'kind':'snapshot_clipboard','instance_id':'owned-window'})
            self.assertEqual(path.stat().st_mode&0o077,0)
            self.assertFalse(list(case.glob('*.request.json')))
            with self.assertRaises(ValueError):session.command('arbitrary-code','owned-window')
    def testClipboardSnapshotRequiresStableCompleteOwnedEvidence(self):
        class Session:
            def __init__(self,complete):self.sent=False;self.complete=complete
            def command(self,kind,instance):self.sent=True;return 'command'
            def events(self):
                return [] if not self.sent else [dict(operation='clipboard_snapshot',instance_id='owned',
                    value=json.dumps(dict(command_id='command',complete=self.complete,items=[{'hashes':{'text':'digest'}}])))]
        self.assertEqual(positive.clipboard_snapshot(Session(True),'owned')['items'],[{'hashes':{'text':'digest'}}])
        with self.assertRaises(live.CaseBlocked):positive.clipboard_snapshot(Session(False),'owned')

class SatisfiedFocusTests(unittest.TestCase):
    def testAlreadyFocusedNeedsVerifiedZeroUnitReceiptAndExplicitAllowance(self):
        receipt=dict(dispatch='not_dispatched',outcome='already_satisfied',verification='verified',emitted_units=0)
        positive.require_receipt(receipt,verified=True,allow_already_satisfied=True)
        with self.assertRaises(AssertionError):positive.require_receipt(receipt,verified=True)
        with self.assertRaises(AssertionError):positive.require_receipt(dict(receipt,emitted_units=1),verified=True,allow_already_satisfied=True)

class ProfileWireTests(unittest.TestCase):
    def testNativeProfileUsesItsVersionOneRequestEnvelope(self):
        with tempfile.TemporaryDirectory() as root:
            case=Path(root)/'case';case.mkdir();scratch=Path(root)/'owned';scratch.mkdir()
            with patch.object(live.tempfile,'mkdtemp',return_value=str(scratch)):
                session=live.FixtureSession(Path('/driver'),Path('/fixture'),case,'case')
            result=subprocess.CompletedProcess([],0,json.dumps({'result':{'state':'prepared'}}),'')
            with patch.object(live.subprocess,'run',return_value=result) as run:
                session.request('profile.native.prepare',{})
            envelope=json.loads(run.call_args.kwargs['input'])
            self.assertEqual(envelope['schema'],'macos.driver.request')
            self.assertEqual(envelope['schema_version'],1)
