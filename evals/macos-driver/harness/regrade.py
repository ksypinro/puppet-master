#!/usr/bin/env python3
"""Regrade immutable forward checkpoints; preserve the original report and source hashes."""
import argparse
import hashlib
from pathlib import Path
from safeio import loads, read, rows, write_new
from grade import build_report
from world import World


def replay_world(private, truth, checkpoint, metadata):
    """Accept a new predicate only when every recorded fixture result still matches."""
    world = World(private)
    if metadata['skill_mode'] == 'full':
        world.completed_ops.add('skill.read')
    for item in checkpoint['trace']['transcript']:
        if 'tool_call' not in item:
            continue
        call = item['tool_call']
        actual = world.call(call)
        if call == {'operation': 'skill.read', 'arguments': {'name': 'macos-driver'}}:
            recorded = item['tool_result']
            digest = hashlib.sha256(recorded['text'].encode()).hexdigest()
            if digest != metadata['skill_sha256'] or digest != recorded['sha256']:
                raise ValueError('recorded skill mismatch')
            world.completed_ops.add('skill.read')
        elif actual != item['tool_result']:
            raise ValueError('fixture replay diverges from recorded observation')
    old = checkpoint['execution']
    current = world.ledger(truth, old['model_media_receipts'])
    for key, value in current.items():
        if key not in {'task_satisfied', 'final_state'} and old.get(key) != value:
            raise ValueError('fixture replay changes recorded execution: ' + key)
    return old | current


def regrade(suite, report_path, output, reason, replay=False):
    suite = Path(suite)
    report_path = Path(report_path)
    original_bytes = read(report_path)
    original = loads(original_bytes)
    manifest = loads(read(suite / 'manifest.json'))
    if original.get('metadata', {}).get('suite_sha256') != manifest['plan_sha256']:
        raise ValueError('report suite mismatch')
    for name, key in (('plan.jsonl', 'plan_sha256'), ('private/oracle.json', 'oracle_sha256'),
                      ('private/worlds.json', 'worlds_sha256')):
        if hashlib.sha256(read(suite / name)).hexdigest() != manifest[key]:
            raise ValueError('locked suite hash mismatch')
    plan = rows(suite / 'plan.jsonl')
    truths = loads(read(suite / 'private/oracle.json'))
    worlds = loads(read(suite / 'private/worlds.json')) if replay else {}
    candidates, executions = {}, {}
    adjustments = {}
    for case in plan:
        cid = case['case_id']
        path = report_path.parent / (cid + '.json')
        if not path.exists():
            continue
        checkpoint = loads(read(path))
        if checkpoint['suite_sha256'] != manifest['plan_sha256']:
            raise ValueError('checkpoint suite mismatch')
        if checkpoint['candidate']['case_id'] != cid or checkpoint['execution']['case_id'] != cid:
            raise ValueError('checkpoint identity mismatch')
        candidates[cid] = checkpoint['candidate']
        executions[cid] = checkpoint['execution']
        if replay:
            executions[cid] = replay_world(worlds[cid], truths[cid], checkpoint, original['metadata'])
            changed = {key: value for key, value in executions[cid].items()
                       if value != checkpoint['execution'].get(key)}
            if changed:
                adjustments[cid] = {'checkpoint_sha256': hashlib.sha256(read(path)).hexdigest(),
                                    'execution_fields': changed}
    metadata = original['metadata'] | {
        'regrade': {'original_report': report_path.name,
                    'original_report_sha256': hashlib.sha256(original_bytes).hexdigest(),
                    'reason': reason, 'new_model_calls': 0, 'fixture_replayed': replay},
        'grading_sources': {p.name: hashlib.sha256(read(p)).hexdigest()
                           for p in Path(__file__).parent.glob('*.py')}}
    result = build_report(plan, truths, candidates, executions, metadata)
    result['checkpoint_adjustments'] = adjustments
    write_new(output, result)
    return result


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--suite', required=True)
    parser.add_argument('--report', required=True, type=Path)
    parser.add_argument('--out', required=True)
    parser.add_argument('--reason', required=True)
    parser.add_argument('--replay-world', action='store_true')
    args = parser.parse_args()
    report = regrade(args.suite, args.report, args.out, args.reason, args.replay_world)
    print(report['denominator'])
