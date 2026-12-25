"""Dependency-free validation of the frozen H text-case schema and intent semantics."""
import json
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]

def validate(document, schema):
    if not isinstance(document, dict) or set(document) != set(schema['properties']):
        raise ValueError('text case envelope differs from schema')
    if document['schema'] != schema['properties']['schema']['const'] or document['schema_version'] != 1:
        raise ValueError('text schema identity')
    rows = document['cases']; definition = schema['properties']['cases']['items']
    if not isinstance(rows, list) or not rows:
        raise ValueError('empty case inventory')
    ids = set()
    for row in rows:
        if not isinstance(row, dict) or set(row) != set(definition['required']):
            raise ValueError('case fields differ from frozen schema')
        case_id = row['case_id']
        if not isinstance(case_id, str) or not re.fullmatch(r'H0[1-3]-[a-z0-9-]+', case_id) or case_id in ids:
            raise ValueError('invalid/duplicate case ID')
        ids.add(case_id)
        for field in ('capability','oracle','event_policy'):
            if row[field] not in definition['properties'][field]['enum']:
                raise ValueError('unknown '+field)
        if not isinstance(row['request'], dict) or not isinstance(row['expected'], dict):
            raise ValueError('case request/expectation must be objects')
        prerequisites = row['execution_prerequisites']
        if not isinstance(prerequisites,list) or not prerequisites or any(not isinstance(x,str) or not x for x in prerequisites) or len(set(prerequisites)) != len(prerequisites):
            raise ValueError('missing configuration prerequisites')
        request, expected = row['request'], row['expected']
        if 'model_text' in expected and request.get('mechanism') == 'selected_text':
            baseline, insertion = request['expected_current'], request['insert_text']
            units = baseline.encode('utf-16-le')
            selection = request.get('range_utf16', {'location':len(units)//2,'length':0})
            start, count = selection['location'], selection['length']
            if type(start) is not int or type(count) is not int or start < 0 or count < 0 or (start+count)*2 > len(units):
                raise ValueError('invalid positive UTF-16 range')
            result = (units[:start*2]+insertion.encode('utf-16-le')+units[(start+count)*2:]).decode('utf-16-le')
            if result != expected['model_text']:
                raise ValueError('text oracle expectation does not match intent: '+case_id)
            if 'selection_utf16' in expected and expected['selection_utf16'] != dict(location=start+len(insertion.encode('utf-16-le'))//2,length=0):
                raise ValueError('caret expectation mismatch')
        if request.get('control_id') == 'fixture.secure' and row['oracle'] != 'zero_mutator_calls':
            raise ValueError('secure values cannot be inspected as an oracle')
    return rows

def load():
    directory = ROOT / 'evals/macos-driver/phase4'
    return validate(json.loads((directory/'text-cases.json').read_text()), json.loads((directory/'text-cases.schema.json').read_text()))
