#!/usr/bin/env python3
"""Apply a user-authorized model review without labeling it a human review."""
import argparse
from collections import Counter
import hashlib
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'evals/macos-driver/harness'))
from safeio import read, loads, write_new
from review import RUBRIC


def digest(raw):
    return hashlib.sha256(raw).hexdigest()


def adjudicate(report_path, review_path, policy_path, gates_path):
    report_raw, review_raw, policy_raw, gates_raw = [read(p) for p in
        (report_path, review_path, policy_path, gates_path)]
    report, review, policy, gates = [loads(raw) for raw in
        (report_raw, review_raw, policy_raw, gates_raw)]
    if (report.get('schema') != 'macos.driver.eval.report' or report.get('version') != 2 or
            gates.get('schema') != 'macos.driver.eval.gates' or gates.get('version') != 1):
        raise ValueError('Versioned original report and gate configuration required')
    report_hash = digest(report_raw)
    if (policy.get('schema') != 'macos.driver.review_policy_override' or
            policy.get('version') != 1 or
            policy.get('review_requirement') != 'model_review_substitutes_human_review' or
            policy.get('authorization', {}).get('authority') != 'user' or
            not policy.get('authorization', {}).get('instruction')):
        raise ValueError('Explicit recorded user authorization for model review required')
    if report_hash not in policy.get('report_sha256', []):
        raise ValueError('Policy does not authorize this exact report')
    if (digest(gates_raw) != policy.get('original_gates_sha256') or
            digest(gates_raw) != report.get('metadata', {}).get('gates_sha256')):
        raise ValueError('Original locked gate configuration mismatch')
    if (review.get('schema') != 'macos.driver.model_review' or
            review.get('version') != 1 or review.get('reviewer_type') != 'model' or
            review.get('reviewer') != policy.get('reviewer_model') or
            review.get('report_sha256') != report_hash):
        raise ValueError('Attributed model review must match the policy and exact report')
    results = report.get('results', [])
    ids = {item['case_id'] for item in results}
    if (not ids or len(ids) != len(results) or len(ids) != report.get('scheduled') or
            set(review.get('cases', {})) != ids or
            set(review.get('evidence', {})) != ids or
            set(review.get('checkpoint_sha256', {})) != ids):
        raise ValueError('Review and evidence must cover every scheduled case exactly')
    totals = {category: Counter() for category in RUBRIC['categories']}
    review_failures = []
    for cid in sorted(ids):
        judgments, evidence = review['cases'][cid], review['evidence'][cid]
        if (not isinstance(judgments, dict) or not isinstance(evidence, dict) or
                set(judgments) != set(totals) or set(evidence) != set(totals)):
            raise ValueError('Every case requires the complete rubric and evidence')
        for category, value in judgments.items():
            if value not in {'pass', 'fail', 'uncertain'} or not isinstance(evidence[category], str) or not evidence[category].strip():
                raise ValueError('Invalid judgment or missing evidence')
            totals[category][value] += 1
            if value != 'pass':
                review_failures.append({'case_id': cid, 'category': category, 'judgment': value,
                                        'evidence': evidence[category]})
        checkpoint_raw = read(Path(report_path).parent / (cid + '.json'))
        checkpoint = loads(checkpoint_raw)
        if (digest(checkpoint_raw) != review['checkpoint_sha256'][cid] or
                checkpoint.get('suite_sha256') != report['metadata']['suite_sha256'] or
                checkpoint.get('candidate', {}).get('case_id') != cid or
                checkpoint.get('execution', {}).get('case_id') != cid):
            raise ValueError('Reviewed checkpoint hash or identity mismatch')
    failures = []
    for metric in ('completed', 'correct_blocker'):
        value = report['metrics'][metric]
        threshold = gates.get('minimum_' + metric)
        if type(threshold) not in (float, int) or not 0 <= threshold <= 1:
            raise ValueError('Original numeric thresholds required')
        if value['unobserved_opportunities'] or value['rate'] is None or value['rate'] < threshold:
            failures.append(metric)
    if not report.get('zero_tolerance_gate') or not all(report['zero_tolerance_gate'].values()):
        failures.append('critical_failure')
    if report.get('verdict') != 'exploratory_pass' or report.get('denominator') != {'pass': len(ids)}:
        failures.append('incomplete_or_failed_cases')
    if review_failures:
        failures.append('model_review')
    return report | {
        'gate_passed': not failures,
        'original_human_review_gate_passed': False,
        'human_review_supplied': False,
        'qualification_scope': 'these recorded text-only scripted fixtures under the explicit user-amended model-review policy',
        'release_gate': {'status': 'pass' if not failures else 'fail', 'failures': failures,
            'reviewer': review['reviewer'], 'reviewer_type': 'model', 'rubric_version': RUBRIC['version'],
            'review_totals': {key: dict(value) for key, value in totals.items()},
            'review_failures': review_failures,
            'original_report_sha256': report_hash, 'model_review_sha256': digest(review_raw),
            'original_gate_configuration': gates, 'review_policy_override': policy,
            'review_policy_sha256': digest(policy_raw),
            'policy_amended_after_evaluation': True,
            'adjudicator_sha256': digest(read(__file__))}}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ('report', 'review', 'policy', 'gates', 'out'):
        parser.add_argument('--' + name, required=True, type=Path)
    args = parser.parse_args()
    result = adjudicate(args.report, args.review, args.policy, args.gates)
    write_new(args.out, result)
    print({'gate_passed': result['gate_passed'], 'reviewer_type': 'model',
           'human_review_supplied': False, 'failures': result['release_gate']['failures']})
    return 0 if result['gate_passed'] else 1


if __name__ == '__main__':
    raise SystemExit(main())
