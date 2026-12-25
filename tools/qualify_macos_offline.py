#!/usr/bin/env python3
"""Record offline checks and optionally link independently recorded model reports."""
import argparse
import datetime
import hashlib
import io
import json
import platform
import sys
import unittest
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1]

class Result(unittest.TextTestResult):
    def __init__(self,*args,**kwargs):super().__init__(*args,**kwargs);self.cases=[]
    def addSuccess(self,test):super().addSuccess(test);self.cases.append({'case':test.id(),'verdict':'pass'})
    def addError(self,test,error):super().addError(test,error);self.cases.append({'case':test.id(),'verdict':'error'})
    def addFailure(self,test,error):super().addFailure(test,error);self.cases.append({'case':test.id(),'verdict':'fail'})
    def addSkip(self,test,reason):super().addSkip(test,reason);self.cases.append({'case':test.id(),'verdict':'not_run','reason':reason})

def main():
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--out',required=True,type=Path)
    p.add_argument('--model-report',action='append',default=[],type=Path)
    p.add_argument('--browser-evidence',type=Path,default=ROOT/'docs/macos-driver/phase-10-browser-qualification-final.json')
    a=p.parse_args()
    tests=unittest.defaultTestLoader.discover(str(ROOT/'evals/macos-driver/tests'))
    stream=io.StringIO();result=unittest.TextTestRunner(stream=stream,verbosity=2,resultclass=Result).run(tests)
    source=[p for folder in ('evals/macos-driver/harness','evals/macos-driver/tests','evals/macos-driver/datasets/replay','evals/macos-driver/config')
            for p in (ROOT/folder).rglob('*') if p.is_file() and p.suffix in ('.py','.json')]
    source += [ROOT/'skills/macos-driver/SKILL.md',Path(__file__).resolve(),ROOT/'tools/build_macos_review_packet.py']
    phase7=json.loads(a.browser_evidence.read_text())
    if phase7.get('schema')!='macos.driver.phase7.qualification' or not phase7.get('source_sha256'):
        raise ValueError('versioned browser qualification with source hashes required')
    current=all((ROOT/name).is_file() and hashlib.sha256((ROOT/name).read_bytes()).hexdigest()==digest for name,digest in phase7['source_sha256'].items())
    passed=result.wasSuccessful() and not result.skipped
    output={'schema':'macos.driver.offline_qualification','version':1,'recorded_at':datetime.datetime.now(datetime.timezone.utc).isoformat(),
        'host':platform.platform(),'python':platform.python_version(),'tests_run':result.testsRun,'cases':result.cases,
        'phase8':{'verdict':'pass' if passed and current and phase7['verdict']=='pass' else 'incomplete','scope':'directory evidence, pinned transport-envelope parsers, exact recorded branches, escaped offline timeline',
                  'R01_R04_R08':'offline regression cases','R06_R07':'scoped Phase 7 recovery and policy evidence plus scripted executor regressions',
                  'R05':'unsupported_live_reenactment; review-only planner implemented'},
        'phase9':{'implementation_tests':'pass' if passed else 'fail','forward_model':'not_run','requested_model':None,
                  'provider':None,'qualification':'pending_forward_model_runs','human_review':'pending_forward_results'},
        'phase7_evidence':{'verdict':phase7['verdict'],'hashes_current':current,'record_sha256':hashlib.sha256(a.browser_evidence.read_bytes()).hexdigest(),'path':str(a.browser_evidence.resolve().relative_to(ROOT))},
        'source_sha256':{str(p.relative_to(ROOT)):hashlib.sha256(p.read_bytes()).hexdigest() for p in sorted(source)},'model_calls':0}
    if a.model_report:
        records=[]
        for path in a.model_report:
            report=json.loads(path.read_text())
            if report.get('schema')!='macos.driver.eval.report' or report.get('metadata',{}).get('mode')!='scripted_world_forward_model':
                raise ValueError('expected a recorded forward-model report')
            records.append({'path':str(path.resolve().relative_to(ROOT)),
                'sha256':hashlib.sha256(path.read_bytes()).hexdigest(),
                'split':report['metadata']['split'],'model':report['metadata']['model'],'host':report['metadata']['host'],
                'scheduled':report['scheduled'],'denominator':report['denominator'],
                'verdict':report['verdict'],'gate_passed':report['gate_passed'],
                'sources_current':all((ROOT/'evals/macos-driver/harness'/name).is_file() and
                    hashlib.sha256((ROOT/'evals/macos-driver/harness'/name).read_bytes()).hexdigest()==digest
                    for name,digest in report['metadata'].get('grading_sources',report['metadata']['sources']).items()),
                'skill_current':hashlib.sha256((ROOT/'skills/macos-driver/SKILL.md').read_bytes()).hexdigest()==report['metadata']['skill_sha256']})
        output['phase9'].update(forward_model='recorded',reports=records,
            requested_model=sorted({r['model'] for r in records}),provider=sorted({r['host'] for r in records}),
            qualification='see_recorded_gates',human_review='see_report_release_gate')
    output['model_calls_scope']='This offline verification process makes zero model calls; linked reports describe separate forward runs.'
    a.out.parent.mkdir(parents=True,exist_ok=True)
    a.out.write_text(json.dumps(output,indent=2)+'\n')
    print(json.dumps({'tests_run':result.testsRun,'phase8':output['phase8']['verdict'],'phase9':output['phase9']['qualification']}))
    if not passed:print(stream.getvalue());return 1
    if not current or phase7['verdict']!='pass':
        print('Browser recovery evidence is failed or does not match current sources; offline qualification is incomplete.')
        return 1
    return 0
if __name__=='__main__':raise SystemExit(main())
