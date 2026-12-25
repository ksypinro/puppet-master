import copy
import json
from pathlib import Path
import tempfile
import unittest
from macos_phase4_geometry import CASE, SPACES, UNPROVEN, GRID, VARIANTS, topology, gap_point, center, contains, check_hits, validate_evidence, evidence_errors
from macos_phase4_live import CaseBlocked, SUPPORTED_CASES
from macos_phase4_variants import REQUIRED_VARIANTS


def display(i=1,x=0,y=0):
    return dict(id=i,bounds=[x,y,1000,800],visible_cocoa=[x,y,1000,760],scale=2,rotation=0,pixel_width=2000,pixel_height=1600,mirrored=False)


def example(displays=None):
    displays=displays or [display()];events=[];snapshots=[];records=[];epoch=0
    def event(op,data):
        events.append(dict(operation=op,value=json.dumps(data),sequence=len(events)+1,instance_id='owned'))
    def targets(d,shift=0):
        result=[]
        for row in range(3):
            for col in range(3):
                frame=[d['bounds'][0]+50+100*col+shift,d['bounds'][1]+50+100*row+shift,40,40]
                result.append(dict(id=f'grid-{row}-{col}',frame=frame,visible=frame,local_size=[40,40]))
        result.append(dict(id='clipped',frame=[50,400,120,40],visible=[50,400,60,40],local_size=[120,40]))
        return result
    def snapshot(d,shift=0):
        data=dict(epoch=epoch,displays=displays,active_display_ids=[x['id'] for x in displays],display_id=d['id'],targets=targets(d,shift))
        event('calibration_snapshot',data);snapshots.append(dict(sequence=len(events),value=data));return data
    snapshot(displays[0])
    def attempt(d,s,kind,name,space,p):
        t=next(t for t in s['targets'] if t['id']==name);baseline=len(events)
        receipt=dict(dispatch='not_dispatched',outcome='refused',emitted_units=0,cleanup='not_required')
        if kind=='grid':
            receipt=dict(dispatch='dispatched',outcome='completed',emitted_units=3,cleanup='complete')
            for phase,ty in [('down',1),('up',2)]:
                event('input_event',dict(type=ty));event('calibration_hit',dict(target=name,phase=phase,epoch=s['epoch'],click_count=1,desktop=p,local=[20,20]))
        records.append(dict(kind=kind,display_id=d['id'],epoch=s['epoch'],target=t,point=p,space=space,generation=1,receipt=receipt,
            request_number=len(records)+1,baseline=baseline,end=len(events)))
    for d in displays:
        epoch+=1;s=snapshot(d)
        for space in SPACES:
            for name in sorted(GRID):attempt(d,s,'grid',name,space,center(next(t for t in s['targets'] if t['id']==name)['frame']))
        attempt(d,s,'clipped','clipped',SPACES[0],[165,420])
        p=center(next(t for t in s['targets'] if t['id']=='grid-1-1')['frame'])
        for space in UNPROVEN:attempt(d,s,'unproven','grid-1-1',space,p)
        attempt(d,s,'outside','grid-1-1',SPACES[0],[max(d['bounds'][0]+d['bounds'][2] for d in displays)+20,1000])
        gap=gap_point(displays)
        if gap:attempt(d,s,'gap','grid-1-1',SPACES[0],gap)
        epoch+=1;snapshot(d,12)
        attempt(d,s,'stale','grid-1-1',SPACES[0],p);snapshot(d,12)
    return dict(schema='macos.driver.geometry_qualification',hardware_scope='current_available_configuration',snapshots=snapshots,
        records=records,gap=gap_point(displays),tolerance_points=1),events


class GeometryQualificationTests(unittest.TestCase):
    def test_complete_grid_current_configuration_and_multiple_displays(self):
        for displays in [[display()],[display(1,-1200,-100),display(2,0,0)]]:
            e,events=example(displays);validate_evidence(e,events)
            self.assertEqual(len([r for r in e['records'] if r['kind']=='grid']),18*len(displays))

    def test_gap_detection_negative_origins_and_contiguous_topology(self):
        self.assertIsNone(gap_point([display()]))
        self.assertIsNone(gap_point([display(1,-1000),display(2,0)]))
        ds=[display(1,-1200),display(2,0)];p=gap_point(ds)
        self.assertIsNotNone(p);self.assertFalse(any(contains(d['bounds'],p) for d in ds))
        self.assertFalse(contains([0,0,10,10],[10,5]))

    def test_incomplete_mirrored_or_nonfinite_topology_refuses(self):
        e,_=example();baseline=e['snapshots'][0]['value']
        for kind in ('missing','duplicate','mirror','scale','rotation','bounds'):
            s=copy.deepcopy(baseline)
            if kind=='missing':s['active_display_ids']=[1,2]
            if kind=='duplicate':s['displays']*=2
            if kind=='mirror':s['displays'][0]['mirrored']=True
            if kind=='scale':s['displays'][0]['scale']=float('nan')
            if kind=='rotation':s['displays'][0]['rotation']=float('inf')
            if kind=='bounds':s['displays'][0]['bounds'][2]=0
            with self.assertRaises((ValueError,CaseBlocked)):topology(s)

    def test_missing_duplicate_and_wrong_space_samples_fail(self):
        e,events=example()
        for kind in ('missing','duplicate','space','display','epoch','tolerance','gap'):
            bad=copy.deepcopy(e)
            if kind=='missing':bad['records'].pop()
            if kind=='duplicate':bad['records'][1]=bad['records'][0]
            if kind=='space':bad['records'][0]['space']='image_pixels'
            if kind=='display':bad['records'][0]['display_id']=999
            if kind=='epoch':bad['records'][-1]['baseline']=0
            if kind=='tolerance':bad['tolerance_points']=10
            if kind=='gap':bad['gap']=[0,0]
            with self.assertRaises((ValueError,AssertionError)):validate_evidence(bad,events)

    def test_wrong_target_duplicate_hit_nonfinite_and_coordinate_error_fail(self):
        e,events=example();r=e['records'][0]
        index=next(i for i,x in enumerate(events) if x['operation']=='calibration_hit')
        for kind in ('target','point','local','nan','phase','count','epoch'):
            bad=copy.deepcopy(events);hit=json.loads(bad[index]['value'])
            if kind=='target':hit['target']='other'
            if kind=='point':hit['desktop'][0]+=2
            if kind=='local':hit['local'][1]+=2
            if kind=='nan':hit['desktop'][0]=float('nan')
            if kind=='phase':hit['phase']='up'
            if kind=='count':hit['click_count']=2
            if kind=='epoch':hit['epoch']+=1
            bad[index]['value']=json.dumps(hit)
            with self.assertRaises(AssertionError):check_hits(bad,r)

    def test_refusal_with_event_or_unknown_receipt_fails(self):
        e,events=example();r=copy.deepcopy(next(r for r in e['records'] if r['kind']=='clipped'))
        r['baseline']=e['records'][0]['baseline'];r['end']=e['records'][0]['end']
        with self.assertRaises(AssertionError):check_hits(events,r)
        r=copy.deepcopy(e['records'][0]);r['receipt']['outcome']='unknown'
        with self.assertRaises(AssertionError):check_hits(events,r)

    def test_changed_topology_or_foreign_instance_cannot_pass(self):
        e,events=example();bad=copy.deepcopy(e);bad['snapshots'][-1]['value']['displays'][0]['scale']=1
        with self.assertRaises((ValueError,CaseBlocked)):validate_evidence(bad,events)
        events[-1]['instance_id']='foreign'
        with self.assertRaises(ValueError):validate_evidence(e,events)

    def test_late_hits_and_reused_request_identity_fail(self):
        e,events=example();bad=copy.deepcopy(e);bad['records'][1]['request_number']=bad['records'][0]['request_number']
        with self.assertRaises(ValueError):validate_evidence(bad,events)
        events.append(dict(operation='calibration_hit',value='{}',sequence=len(events)+1,instance_id='owned'))
        with self.assertRaises(ValueError):validate_evidence(e,events)

    def test_registration_and_gate_raw_request_binding(self):
        self.assertIn(CASE,SUPPORTED_CASES);self.assertEqual(REQUIRED_VARIANTS[CASE],VARIANTS)
        with tempfile.TemporaryDirectory() as d:
            root=Path(d);e,events=example()
            for event in events:event.update(schema='macos.driver.fixture_oracle',schema_version=1,run_id='run',case_id=CASE,truncated=False)
            (root/'oracle.jsonl').write_text(''.join(json.dumps(x)+'\n' for x in events))
            (root/'geometry-evidence.json').write_text(json.dumps(e))
            for r in e['records']:
                p=dict(kind='click',button='left',click_count=1,geometry=dict(coordinate_space=r['space'],geometry_generation=r['generation'],x=r['point'][0],y=r['point'][1]))
                (root/f"driver-{r['request_number']:03d}.request.json").write_text(json.dumps(dict(operation='native.action',payload=p)))
                (root/f"driver-{r['request_number']:03d}.stdout.json").write_text(json.dumps(dict(result=r['receipt'])))
            case=dict(case_id=CASE,oracle_run_id='run',artifacts=[dict(path=p.name) for p in root.iterdir()])
            self.assertEqual(evidence_errors(case,root/'report.json'),[])
            (root/'driver-001.stdout.json').write_text(json.dumps(dict(result={})))
            self.assertTrue(evidence_errors(case,root/'report.json'))
            self.assertTrue(evidence_errors(dict(case_id=CASE,artifacts=[]),root/'report.json'))

if __name__=='__main__':unittest.main()
