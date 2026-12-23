#!/usr/bin/env python3
"""Render saved driver evidence as bounded JSON or a standalone offline HTML page."""
import argparse
import html
import json
import os
from safeio import loads, read, write_new

MAX_INPUT=16*1024*1024
DETAIL_FIELDS={'target_id','pid','process_start_time_ns','window_id','window_title','document_generation',
 'connection_generation','snapshot_id','artifact_id','source','unit','interval_ms','dispatch','outcome','verification',
 'media_type','delivered','operation','destination_hash','content_digest','frame_id','pts_ns','capture_id'}

def scalar(value):
    if isinstance(value,str):return value[:2048]
    if value is None or type(value) in (int,float,bool):return value
    return '[structured value omitted]'

def render(envelope):
    if not isinstance(envelope,dict) or envelope.get('schema') not in ('macos.driver.evidence_replay','macos.driver.replay'):
        raise ValueError('expected a saved driver evidence replay envelope')
    if type(envelope.get('schema_version',1)) is not int or envelope.get('schema_version',1)!=1:raise ValueError('unsupported replay envelope version')
    replay=envelope.get('result',envelope)
    if not isinstance(replay,dict) or replay.get('mode')!='evidence_playback' or replay.get('executor')!='absent':
        raise ValueError('timeline requires evidence_playback with executor absent')
    for field in ('events','actions','artifacts','gaps'):
        if not isinstance(replay.get(field,[]),list) or len(replay.get(field,[]))>500:raise ValueError('invalid bounded '+field)
    events=[];seen=set()
    for event in replay.get('events',[]):
        if not isinstance(event,dict) or type(event.get('sequence')) is not int or event['sequence'] in seen:
            raise ValueError('malformed or duplicate replay event')
        seen.add(event['sequence'])
        details=event.get('details',{})
        if isinstance(details,str):
            try: details=loads(details)
            except (ValueError,RecursionError):details={}
        evidence={k:scalar(v) for k,v in details.items() if k in DETAIL_FIELDS} if isinstance(details,dict) else {}
        events.append({k:scalar(event.get(k)) for k in ('sequence','timestamp','monotonic_ns','clock','run_id','session_id',
                         'episode_id','event_type','action_id','request_id')} |
                      {'evidence':evidence,'details':'not_rendered_untrusted_data','target':'details_omitted'})
    events.sort(key=lambda row:row['sequence'])
    actions=[{k:scalar(a.get(k)) for k in ('action_id','state','dispatch','outcome','verification')}
             for a in replay.get('actions',[]) if isinstance(a,dict)]
    artifacts=[{k:scalar(a.get(k)) for k in ('artifact_id','request_id','relative_path','mime_type','size_bytes','sha256','created_at')}
               for a in replay.get('artifacts',[]) if isinstance(a,dict)]
    gaps=[scalar(x) for x in replay.get('gaps',[])]
    for action in actions:
        if action['outcome'] in (None,'unknown','outcome_unknown'):
            gap='action_outcome_unknown:'+str(action['action_id'])
            if gap not in gaps:gaps.append(gap)
    requests=[]
    for request_id in sorted({str(e.get('request_id')) for e in events} | {str(a.get('request_id')) for a in artifacts}):
        requests.append({'request_id':request_id,'event_indices':[i for i,e in enumerate(events) if str(e.get('request_id'))==request_id],
                         'artifact_indices':[i for i,a in enumerate(artifacts) if str(a.get('request_id'))==request_id]})
    return {'schema':'macos.driver.timeline','version':1,'mode':'offline_read_only','executor':'absent',
            'source':scalar(replay.get('source')),'complete':replay.get('complete') is True and not gaps,
            'gaps':gaps,'requests':requests,'events':events,'actions':actions,'artifacts':artifacts,
            'redaction':'allowlisted_metadata_only; raw media not embedded',
            'clock_policy':'sequence determines order; cross-clock durations are not inferred'}

def render_html(timeline):
    esc=lambda v:html.escape(json.dumps(v,ensure_ascii=True) if not isinstance(v,str) else v,quote=True)
    requests=''.join('<li>'+esc(r['request_id'])+' '+ ' '.join('<a href="#events-'+str(i)+'">event '+str(i)+'</a>' for i in r['event_indices'])+' '+ ' '.join('<a href="#artifacts-'+str(i)+'">artifact '+str(i)+'</a>' for i in r['artifact_indices'])+'</li>' for r in timeline.get('requests',[]))
    sections=['<section><h2>Requests and evidence</h2><ul>'+requests+'</ul></section>']
    for field in ('gaps','actions','events','artifacts'):
        rows=''.join('<li id="'+field+'-'+str(i)+'"><pre>'+esc(value)+'</pre></li>' for i,value in enumerate(timeline[field]))
        sections.append('<section><h2>'+field.title()+'</h2><ol>'+rows+'</ol></section>')
    return ('<!doctype html><html lang="en"><meta charset="utf-8">'
            '<meta http-equiv="Content-Security-Policy" content="default-src \'none\'; style-src \'unsafe-inline\'; base-uri \'none\'; form-action \'none\'">'
            '<title>macOS driver offline evidence</title><style>body{font:16px system-ui;max-width:1100px;margin:2rem auto;padding:1rem}'
            'pre{white-space:pre-wrap;overflow-wrap:anywhere}li{padding:.5rem;border-bottom:1px solid #aaa}</style>'
            '<h1>Offline evidence timeline</h1><p>Executor absent. Artifacts are references only. '
            'Event sequence determines order; clocks are not interchangeable.</p><p>Complete: '+esc(timeline['complete'])+'</p>'
            +''.join(sections)+'</html>')

def main():
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--input',required=True);p.add_argument('--out');p.add_argument('--html',action='store_true');a=p.parse_args()
    timeline=render(loads(read(a.input,MAX_INPUT)))
    if a.html:
        output=render_html(timeline)
        if not a.out:p.error('--html requires --out')
        fd=os.open(a.out,os.O_WRONLY|os.O_CREAT|os.O_EXCL|os.O_NOFOLLOW,0o600)
        with os.fdopen(fd,'w') as file:file.write(output)
    elif a.out:write_new(a.out,timeline)
    else:print(json.dumps(timeline,indent=2))
if __name__=='__main__':main()
