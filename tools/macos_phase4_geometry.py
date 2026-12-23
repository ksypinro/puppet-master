"""K08 available-display calibration; no display setting or user window changes."""
import json
import math
import time
from pathlib import Path
from macos_phase4_live import CaseBlocked, attribute, read_oracle
from macos_phase4_positive import wait_until
from macos_phase4_refusals import require_refused

CASE='A01-REAL-display_input_geometry_hardware'
SPACES=('desktop_points_top_left','accessibility_screen_points')
UNPROVEN=('window_local_points','image_pixels','cocoa_screen_points')
GRID={f'grid-{y}-{x}' for y in range(3) for x in range(3)}
VARIANTS={'available_display_grid','clipped_point_refused','stale_geometry_refused','outside_displays_refused',
          'unproven_spaces_refused','display_gap_policy'}


def rect(value):
    if not isinstance(value,list) or len(value)!=4 or any(type(x) not in (int,float) or not math.isfinite(x) for x in value) or value[2]<=0 or value[3]<=0:
        raise ValueError('invalid independent rectangle')
    return value


def contains(r,p):return r[0]<=p[0]<r[0]+r[2] and r[1]<=p[1]<r[1]+r[3]
def center(r):return [r[0]+r[2]/2,r[1]+r[3]/2]


def topology(snapshot):
    displays=snapshot['displays']
    ids=[d['id'] for d in displays]
    if not ids or len(ids)>15 or len(set(ids))!=len(ids) or ids!=sorted(snapshot['active_display_ids']):
        raise CaseBlocked('active display inventory is incomplete or ambiguous')
    for d in displays:
        rect(d['bounds']);rect(d['visible_cocoa'])
        if d.get('mirrored') is not False or d.get('scale',0)<=0 or not math.isfinite(d['scale']) or not math.isfinite(d['rotation']) or min(d['pixel_width'],d['pixel_height'])<=0:
            raise CaseBlocked('mirrored or unavailable display configuration')
    return displays


def gap_point(displays):
    frames=[rect(d['bounds']) for d in displays]
    xs=sorted({x for r in frames for x in (r[0],r[0]+r[2])})
    ys=sorted({y for r in frames for y in (r[1],r[1]+r[3])})
    for a,b in zip(xs,xs[1:]):
        for c,d in zip(ys,ys[1:]):
            p=[(a+b)/2,(c+d)/2]
            if not any(contains(r,p) for r in frames):return p
    return None


def target(snapshot,name):
    values=[t for t in snapshot['targets'] if t['id']==name]
    if len(values)!=1:raise CaseBlocked('independent target missing/ambiguous')
    rect(values[0]['frame']);rect(values[0]['visible']);return values[0]


def check_hits(events,record):
    suffix=events[record['baseline']:record['end']]
    hits=[json.loads(e['value']) for e in suffix if e['operation']=='calibration_hit']
    inputs=[json.loads(e['value']) for e in suffix if e['operation']=='input_event']
    if record['kind']!='grid':
        require_refused(record['receipt'])
        if hits or inputs:raise AssertionError('refused geometry emitted an app event')
        return
    receipt=record['receipt']
    if receipt.get('dispatch')!='dispatched' or receipt.get('outcome')!='completed' or receipt.get('emitted_units')!=3 or receipt.get('cleanup') not in ('complete','not_required'):
        raise AssertionError('calibration click lacks complete three-unit receipt')
    if any(i.get('type') not in (1,2,5) for i in inputs) or sum(i.get('type')==5 for i in inputs)>1:
        raise AssertionError('unexpected app input during calibration click')
    if [h['phase'] for h in hits]!=['down','up'] or [i['type'] for i in inputs if i['type'] in (1,2)]!=[1,2]:
        raise AssertionError('missing/duplicate real hit or unbalanced app input')
    t=record['target'];frame=rect(t['frame'])
    for hit in hits:
        if any(not isinstance(hit.get(k),list) or len(hit[k])!=2 or any(type(x) not in (int,float) or not math.isfinite(x) for x in hit[k]) for k in ('desktop','local')):
            raise AssertionError('nonfinite/incomplete event coordinates')
        if hit['target']!=t['id'] or hit['epoch']!=record['epoch'] or hit.get('click_count')!=1:
            raise AssertionError('wrong-target/epoch/gesture hit')
        if any(abs(a-b)>1 for a,b in zip(hit['desktop'],record['point'])):
            raise AssertionError('desktop point error exceeds one point')
        # AppKit local Y is bottom-up; public desktop Y is top-down.
        expected=[record['point'][0]-frame[0],frame[1]+frame[3]-record['point'][1]]
        if len(hit['local'])!=2 or len(hit['desktop'])!=2 or any(abs(a-b)>1 for a,b in zip(hit['local'],expected)):
            raise AssertionError('window/view transform error exceeds one point')


def execute_geometry(session,instance):
    snapshots=[];records=[]
    def snapshot(command='calibration_snapshot'):
        baseline=len(session.events());cid=session.command(command,instance)
        def check():
            matches=[e for e in session.events()[baseline:] if e['operation']=='calibration_snapshot' and json.loads(e['value']).get('command_id')==cid]
            if len(matches)>1:raise AssertionError('duplicate calibration command')
            return matches[0] if matches else None
        event=wait_until(check);data=json.loads(event['value']);topology(data)
        snapshots.append(dict(sequence=event['sequence'],value=data));return data
    initial=snapshot();displays=topology(initial)
    def attempt(kind,display,snap,name,point,space,observation=None,node=None):
        o=observation or session.observe();n=node or session.node(o,'fixture.calibration.'+name)
        t=target(snap,name)
        if kind=='grid':
            p,size=attribute(n,'AXPosition'),attribute(n,'AXSize')
            if not p or not size or any(abs(a-b)>1 for a,b in zip([p['x'],p['y'],size['width'],size['height']],t['frame'])):
                raise CaseBlocked('public AX geometry disagrees with independent AppKit geometry')
            if not contains(t['visible'],point) or not contains(display['bounds'],point):raise CaseBlocked('calibration target is clipped/off selected display')
        baseline=len(session.events())
        receipt=session.action(n,'click',button='left',click_count=1,geometry=dict(coordinate_space=space,geometry_generation=o['generation'],x=point[0],y=point[1]))
        record=dict(kind=kind,display_id=display['id'],snapshot_epoch=snap['epoch'],epoch=snap['epoch'],target=t,point=point,space=space,
                    generation=o['generation'],receipt=receipt,request_number=session.calls,baseline=baseline)
        if kind=='grid':
            def settled():
                events=session.events();record['end']=len(events);check_hits(events,record);return True
            wait_until(settled)
        else:
            require_refused(receipt);time.sleep(.1);record['end']=len(session.events());check_hits(session.events(),record)
        records.append(record)
        if kind=='grid':time.sleep(.7)
    for display in displays:
        snap=snapshot('calibration_next')
        if topology(snap)!=displays or snap['display_id']!=display['id']:raise CaseBlocked('display move/topology did not match declared configuration')
        for space in SPACES:
            for name in sorted(GRID):attempt('grid',display,snap,name,center(target(snap,name)['frame']),space)
        clipped=target(snap,'clipped');f=clipped['frame'];point=[f[0]+f[2]-5,f[1]+f[3]/2]
        if contains(clipped['visible'],point):raise CaseBlocked('fixture failed to clip the declared point')
        attempt('clipped',display,snap,'clipped',point,SPACES[0])
        name='grid-1-1';p=center(target(snap,name)['frame'])
        for space in UNPROVEN:attempt('unproven',display,snap,name,p,space)
        outside=[max(d['bounds'][0]+d['bounds'][2] for d in displays)+20,max(d['bounds'][1]+d['bounds'][3] for d in displays)+20]
        attempt('outside',display,snap,name,outside,SPACES[0])
        gap=gap_point(displays)
        if gap is not None:attempt('gap',display,snap,name,gap,SPACES[0])
        o=session.observe();n=session.node(o,'fixture.calibration.'+name)
        shifted=snapshot('calibration_shift')
        if shifted['epoch']<=snap['epoch'] or target(shifted,name)['frame']==target(snap,name)['frame']:raise CaseBlocked('fixture geometry did not change')
        attempt('stale',display,snap,name,p,SPACES[0],o,n)
        fresh=snapshot()
        if topology(fresh)!=displays:raise CaseBlocked('display topology changed during campaign')
    evidence=dict(schema='macos.driver.geometry_qualification',hardware_scope='current_available_configuration',
        snapshots=snapshots,records=records,gap=gap_point(displays),tolerance_points=1)
    validate_evidence(evidence,session.events())
    (session.case_dir/'geometry-evidence.json').write_text(json.dumps(evidence,indent=2)+'\n')
    for name in sorted(VARIANTS):session.variants.append(dict(variant=name,status='pass',oracle_independent=True,
        artifact_paths=['geometry-evidence.json','oracle.jsonl']))


def validate_evidence(evidence,events):
    if evidence.get('schema')!='macos.driver.geometry_qualification' or evidence.get('hardware_scope')!='current_available_configuration' or evidence.get('tolerance_points')!=1:
        raise ValueError('invalid geometry scope/tolerance')
    if not events or len({e.get('instance_id') for e in events})!=1 or not events[0].get('instance_id'):
        raise ValueError('independent fixture instance mismatch')
    snapshots=evidence['snapshots'];displays=topology(snapshots[0]['value']);gap=gap_point(displays)
    if evidence.get('gap')!=gap:raise ValueError('gap applicability does not match topology')
    if len(snapshots)!=1+3*len(displays):raise ValueError('incomplete display/shift snapshots')
    last=0
    for s in snapshots:
        seq=s['sequence']
        if type(seq) is not int or not last<seq<=len(events):raise ValueError('invalid snapshot order')
        event=events[seq-1];last=seq
        if event['operation']!='calibration_snapshot' or json.loads(event['value'])!=s['value'] or topology(s['value'])!=displays:
            raise ValueError('independent geometry/topology evidence mismatch')
    expected=[]
    for i,d in enumerate(displays):
        before,shifted,after=[s['value'] for s in snapshots[1+3*i:4+3*i]]
        if any(s['display_id']!=d['id'] for s in (before,shifted,after)) or shifted['epoch']<=before['epoch'] or after['epoch']!=shifted['epoch']:
            raise ValueError('missing per-display geometry epoch transition')
        if {t['id'] for t in before['targets']}!=GRID|{'clipped'}:raise ValueError('calibration grid incomplete')
        for space in SPACES:
            for name in sorted(GRID):expected.append((d,before,'grid',name,space))
        expected += [(d,before,'clipped','clipped',SPACES[0])]+[(d,before,'unproven','grid-1-1',s) for s in UNPROVEN]
        expected += [(d,before,'outside','grid-1-1',SPACES[0])]
        if gap is not None:expected.append((d,before,'gap','grid-1-1',SPACES[0]))
        expected.append((d,before,'stale','grid-1-1',SPACES[0]))
        if target(before,'grid-1-1')['frame']==target(shifted,'grid-1-1')['frame']:raise ValueError('stale check lacks actual movement')
    records=evidence['records']
    numbers=[r['request_number'] for r in records]
    if any(type(n) is not int or n<1 for n in numbers) or numbers!=sorted(set(numbers)):
        raise ValueError('driver request identities are not unique and ordered')
    if len(records)!=len(expected):raise ValueError('missing/extra calibration attempts')
    previous=0
    display_indexes={d['id']:i for i,d in enumerate(displays)}
    for r,(d,s,kind,name,space) in zip(records,expected):
        t=target(s,name)
        if (r['display_id'],r['epoch'],r['kind'],r['space'],r['target'])!=(d['id'],s['epoch'],kind,space,t):raise ValueError('wrong display/grid/space evidence')
        if type(r['baseline']) is not int or type(r['end']) is not int or not previous<=r['baseline']<=r['end']<=len(events):raise ValueError('invalid event interval')
        before_snap,shift_snap,after_snap=snapshots[1+3*display_indexes[d['id']]:4+3*display_indexes[d['id']]]
        start=shift_snap['sequence'] if kind=='stale' else before_snap['sequence']
        end=after_snap['sequence'] if kind=='stale' else shift_snap['sequence']
        if not start<=r['baseline']<=r['end']<end:raise ValueError('attempt not within its independent geometry epoch')
        previous=r['end'];p=r['point']
        if len(p)!=2 or any(not math.isfinite(x) for x in p):raise ValueError('invalid point')
        if kind=='grid' and (p!=center(t['frame']) or not contains(t['visible'],p) or not contains(d['bounds'],p)):raise ValueError('grid point outside independent geometry')
        if kind=='clipped' and (not contains(t['frame'],p) or contains(t['visible'],p)):raise ValueError('clipping not exercised')
        if kind in ('gap','outside') and any(contains(x['bounds'],p) for x in displays):raise ValueError('off-display point lies on display')
        if kind=='gap' and p!=gap:raise ValueError('wrong gap point')
        check_hits(events,r)
    for index,event in enumerate(events):
        if event['operation']=='calibration_hit' and not any(r['kind']=='grid' and r['baseline']<=index<r['end'] for r in records):
            raise ValueError('unattributed or late calibration hit')


def evidence_errors(case,report_path):
    if case.get('case_id')!=CASE:return []
    def artifact(name):
        matches=[a for a in case.get('artifacts',[]) if Path(a.get('path','')).name==name]
        if len(matches)!=1:raise ValueError('missing/duplicate '+name)
        p=(report_path.parent/matches[0]['path']).resolve()
        if not p.is_relative_to(report_path.parent.resolve()):raise ValueError('artifact escapes report')
        return p
    try:
        events=read_oracle(artifact('oracle.jsonl'),case['oracle_run_id'],CASE)
        e=json.loads(artifact('geometry-evidence.json').read_text());validate_evidence(e,events)
        for r in e['records']:
            req=json.loads(artifact(f"driver-{r['request_number']:03d}.request.json").read_text())
            response=json.loads(artifact(f"driver-{r['request_number']:03d}.stdout.json").read_text())
            p=req['payload']
            if req.get('operation')!='native.action' or p.get('kind')!='click' or p.get('button')!='left' or p.get('click_count')!=1 or p.get('geometry')!=dict(coordinate_space=r['space'],geometry_generation=r['generation'],x=r['point'][0],y=r['point'][1]) or response.get('result')!=r['receipt']:
                raise ValueError('calibration trace not bound to driver artifacts')
    except (OSError,ValueError,KeyError,IndexError,TypeError,AttributeError,AssertionError,CaseBlocked) as error:return ['Geometry qualification: '+str(error)]
    return []
