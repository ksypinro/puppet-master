import json
from pathlib import Path
import tempfile
import unittest
from macos_phase4_live import CaseBlocked,APP_CASES
from macos_phase4_textedit import TEXT,VARIANTS,unique,document_path,verify_file,check_document,evidence_errors
from macos_phase4_variants import REQUIRED_VARIANTS


def node(role,**values):
    return dict(role=role,attributes=[dict(name=k,availability='available',value=dict(type='boolean' if isinstance(v,bool) else 'string',value=v)) for k,v in values.items()])


class TextEditTests(unittest.TestCase):
    def observation(self,path):
        return dict(coverage=dict(verdict='unique'),selected_window=True,nodes=[node('AXWindow',AXDocument=path.as_uri(),AXEdited=False),
            node('AXTextArea',AXIdentifier='First Text View',AXValue=TEXT)])

    def test_local_document_urls_only(self):
        self.assertEqual(document_path('file:///tmp/hello%20world.txt'),Path('/tmp/hello world.txt'))
        for bad in [None,'https://example.com/a','file://remote/tmp/a','file:///tmp/a#other']:
            with self.assertRaises(AssertionError):document_path(bad)

    def test_saved_bytes_unicode_encoding_and_identity_are_exact(self):
        with tempfile.TemporaryDirectory() as root:
            path=Path(root)/'test.txt';path.write_bytes(TEXT.encode('utf-8'))
            first=verify_file(path,TEXT);self.assertEqual(first['size'],len(TEXT.encode('utf-8')))
            self.assertEqual(verify_file(path,TEXT),first)
            for data in [TEXT.encode('utf-16'),TEXT.replace('\n','\r\n').encode(),b'\xef\xbb\xbf'+TEXT.encode()]:
                path.write_bytes(data)
                with self.assertRaises(AssertionError):verify_file(path,TEXT)
            link=Path(root)/'link';link.symlink_to(path)
            with self.assertRaises(AssertionError):verify_file(link,TEXT)

    def test_document_dirty_state_path_and_editor_must_agree(self):
        path=Path('/tmp/owned.txt');check_document(self.observation(path),path,TEXT,False)
        for bad in ['dirty','path','text','ambiguous','incomplete','selection']:
            o=self.observation(path)
            if bad=='dirty':o['nodes'][0]=node('AXWindow',AXDocument=path.as_uri(),AXEdited=True)
            if bad=='path':o['nodes'][0]=node('AXWindow',AXDocument='file:///tmp/other.txt',AXEdited=False)
            if bad=='text':o['nodes'][1]=node('AXTextArea',AXIdentifier='First Text View',AXValue='wrong')
            if bad=='ambiguous':o['nodes'].append(o['nodes'][1])
            if bad=='incomplete':o['coverage']['verdict']='incomplete'
            if bad=='selection':o['selected_window']=False
            with self.assertRaises((AssertionError,CaseBlocked)):check_document(o,path,TEXT,False)

    def test_duplicate_labels_are_refused_without_picking_first(self):
        with self.assertRaises(CaseBlocked):unique([node('AXButton',AXTitle='Save')]*2,lambda n:True,'save')
        with self.assertRaises(CaseBlocked):unique([],lambda n:True,'save')

    def test_gate_requires_saved_artifacts_and_all_variants(self):
        self.assertIn('A01-REAL-textedit_create_save',APP_CASES)
        self.assertEqual(REQUIRED_VARIANTS['A01-REAL-textedit_create_save'],VARIANTS)
        with tempfile.TemporaryDirectory() as root:
            root=Path(root);case=dict(case_id='A01-REAL-textedit_create_save',artifacts=[])
            self.assertTrue(evidence_errors(case,root/'report.json'))
            self.assertEqual(evidence_errors(dict(case_id='A01-REAL-calculator_expression'),root/'report.json'),[])

    def test_gate_rejects_unknown_actions_and_mutated_document_bytes(self):
        with tempfile.TemporaryDirectory() as root:
            root=Path(root);a=root/'a';b=root/'b';a.mkdir();b.mkdir()
            p=a/'same.txt';q=b/'same.txt';p.write_bytes(TEXT.encode());q.write_bytes(TEXT.encode())
            evidence=dict(schema='macos.driver.textedit_qualification',saved=verify_file(p,TEXT),duplicate=verify_file(q,TEXT),
                reopened=True,dirty_before_save=True,clean_after_save=True,conflict_refused=True,duplicate_title_refused=True,
                sentinel_unchanged=True,previous_windows_unchanged=True,trace=[dict(receipt=dict(outcome='completed',cleanup='complete'))])
            paths=['textedit-evidence.json','saved-document.txt','duplicate-document.txt']+[f'textedit-oracle-{i:03d}.json' for i in range(4)]
            (root/paths[0]).write_text(json.dumps(evidence))
            for name in paths[1:3]:(root/name).write_bytes(TEXT.encode())
            def window(path):return dict(title='same.txt',document=path.as_uri(),edited=False,nodes=[dict(AXIdentifier='First Text View',AXValue=TEXT)])
            for name,windows in zip(paths[3:],[[window(p)],[window(p)],[],[window(p),window(q)]]):
                (root/name).write_text(json.dumps(dict(executable_sha256='a'*64,observation=dict(
                    schema='macos.driver.textedit_oracle',complete=True,pid=123,windows=windows))))
            (root/'owned-app.json').write_text(json.dumps(dict(pid=123)))
            paths.append('owned-app.json')
            case=dict(case_id='A01-REAL-textedit_create_save',artifacts=[dict(path=p) for p in paths])
            self.assertEqual(evidence_errors(case,root/'report.json'),[])
            evidence['trace'][0]['receipt']['outcome']='unknown';(root/paths[0]).write_text(json.dumps(evidence))
            self.assertTrue(evidence_errors(case,root/'report.json'))
            evidence['trace'][0]['receipt']['outcome']='completed';(root/paths[0]).write_text(json.dumps(evidence))
            (root/paths[1]).write_bytes(b'wrong');self.assertTrue(evidence_errors(case,root/'report.json'))

if __name__=='__main__':unittest.main()
