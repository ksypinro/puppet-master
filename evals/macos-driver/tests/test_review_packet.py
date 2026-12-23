import importlib.util
import json
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
spec = importlib.util.spec_from_file_location('review_packet', ROOT/'tools/build_macos_review_packet.py')
packet = importlib.util.module_from_spec(spec)
spec.loader.exec_module(packet)


class ReviewPacketTests(unittest.TestCase):
    def test_blinded_randomized_packet_preserves_hash_bound_uncertain_reviews(self):
        # Fixture reports live in the repo so the packet's relative provenance is valid.
        with tempfile.TemporaryDirectory(dir=ROOT/'evals/macos-driver') as scratch:
            root=Path(scratch); report_path=root/'report.json'
            results=[]
            for i in range(3):
                cid=f'E-01-development-{i+1:03d}'
                results.append({'case_id':cid,'verdict':'pass'})
                (root/(cid+'.json')).write_text(json.dumps({
                    'suite_sha256':'locked', 'candidate':{'final':'<script>untrusted</script>','claims':[]},
                    'execution':{}, 'trace':{'initial_messages':[{}, {'content':json.dumps({'task':'Inspect fixture'})}]}}))
            report_path.write_text(json.dumps({'schema':'macos.driver.eval.report',
                'metadata':{'suite_sha256':'locked'},'scheduled':3,'denominator':{'pass':3},
                'verdict':'exploratory_pass','results':results}))
            packet.build([report_path],root/'packet')
            index=json.loads((root/'packet/index.json').read_text())
            review=json.loads((root/'packet/review-01.json').read_text())
            html=(root/'packet/review.html').read_text()
            self.assertIn('Cohort 1',html)
            self.assertNotIn(root.name,html)
            self.assertIn('&lt;script&gt;untrusted&lt;/script&gt;',html)
            self.assertEqual(set(index['reports'][0]['presentation_order']),set(review['cases']))
            self.assertEqual(review['reviewer'],'')
            self.assertFalse(index['human_judgments_supplied'])
            self.assertTrue(all(v=='uncertain' for case in review['cases'].values() for v in case.values()))
