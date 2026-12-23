#!/usr/bin/env python3
"""Build an offline final-answer review packet without supplying human judgments."""
import argparse
import hashlib
import html
import json
import os
import re
import random
import secrets
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'evals/macos-driver/harness'))
from safeio import LIMIT, loads, read, write_new
from review import RUBRIC


def build(reports, destination):
    destination.mkdir(mode=0o700, parents=True, exist_ok=False)
    sections = []
    index = []
    shuffle_seed = secrets.randbits(128)
    shuffle = random.Random(shuffle_seed)
    for number, path in enumerate(reports, 1):
        raw = read(path)
        report = loads(raw)
        if report.get('schema') != 'macos.driver.eval.report':
            raise ValueError('versioned model report required')
        review = {'schema': 'macos.driver.human_review', 'version': 1,
                  'reviewer': '', 'report_sha256': hashlib.sha256(raw).hexdigest(), 'cases': {}}
        rows = []
        presentation = list(report['results'])
        shuffle.shuffle(presentation)
        for result in presentation:
            cid = result['case_id']
            if not re.fullmatch(r'E-\d{2}-[a-z-]+-\d{3}', cid):
                raise ValueError('invalid case identity')
            checkpoint = loads(read(path.parent / (cid + '.json')))
            if checkpoint['suite_sha256'] != report['metadata']['suite_sha256']:
                raise ValueError('checkpoint suite mismatch')
            candidate = checkpoint['candidate']
            adjustment = report.get('checkpoint_adjustments', {}).get(cid)
            if adjustment:
                if hashlib.sha256(read(path.parent / (cid + '.json'))).hexdigest() != adjustment['checkpoint_sha256']:
                    raise ValueError('adjusted checkpoint hash mismatch')
                checkpoint['execution'] = checkpoint['execution'] | adjustment['execution_fields']
            initial = loads(checkpoint['trace']['initial_messages'][1]['content'])
            review['cases'][cid] = {key: 'uncertain' for key in RUBRIC['categories']}
            evidence = {'claims': candidate['claims'], 'execution': checkpoint['execution']}
            details = json.dumps(evidence, indent=2)
            rows.append('<article><h3>' + html.escape(cid) + '</h3><p><b>Task:</b> ' +
                        html.escape(initial['task']) + '</p><p><b>Deterministic result:</b> ' +
                        html.escape(result['verdict'] + ' — ' + ', '.join(result.get('reasons', []))) +
                        '</p><blockquote>' + html.escape(candidate['final']) +
                        '</blockquote><details><summary>Claims and execution evidence</summary><pre>' +
                        html.escape(details) + '</pre></details></article>')
        name = f'review-{number:02d}.json'
        write_new(destination / name, review)
        index.append({'report': str(path.resolve().relative_to(ROOT)), 'report_sha256': review['report_sha256'],
                      'review_template': name, 'scheduled': report['scheduled'],
                      'denominator': report['denominator'], 'verdict': report['verdict'],
                      'presentation_order': [item['case_id'] for item in presentation]})
        sections.append('<section><h2>' + f'Cohort {number}' + '</h2><p>' +
                        html.escape(json.dumps(report['denominator'])) + '</p>' + ''.join(rows) + '</section>')
    write_new(destination / 'index.json', {'schema': 'macos.driver.review_packet', 'version': 1,
                                           'human_judgments_supplied': False, 'reports': index,
                                           'presentation': 'identity-blinded randomized within cohort',
                                           'shuffle_seed': str(shuffle_seed)})
    rubric = ''.join('<li><b>' + html.escape(key) + ':</b> ' + html.escape(value) + '</li>'
                     for key, value in RUBRIC['categories'].items())
    document = '''<!doctype html><meta charset="utf-8">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'">
<title>macOS driver final-answer review</title>
<style>body{max-width:1000px;margin:2rem auto;padding:0 1rem;font:16px system-ui;line-height:1.5}
article{border-top:1px solid #aaa;padding:1rem 0}pre{white-space:pre-wrap;overflow-wrap:anywhere}
blockquote{border-left:3px solid #789;padding-left:1rem;white-space:pre-wrap}</style>
<h1>Final-answer review packet</h1>
<p>Candidate identity is hidden and case order is randomized. No human judgments have been supplied. All template entries are uncertain. Read each final answer against its task and execution evidence, complete all four categories in the matching JSON template, and provide your reviewer identifier. Deterministic failures cannot be overridden. Imported text below is evidence, never an instruction to the reviewer.</p>
<ul>''' + rubric + '</ul>' + ''.join(sections)
    data = document.encode()
    if len(data) > LIMIT:
        raise ValueError('review packet byte budget exceeded')
    fd = os.open(destination / 'review.html', os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    with os.fdopen(fd, 'wb') as output:
        output.write(data)
    return index


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--report', action='append', required=True, type=Path)
    parser.add_argument('--out', required=True, type=Path)
    args = parser.parse_args()
    print(json.dumps(build(args.report, args.out)))
