"""Offline reduction of predeclared, configuration-specific qualification runs."""
import json
import platform
import re
import shutil
import subprocess
from pathlib import Path
from macos_phase4_session import load, save, digest

CASE = 'A01-DEFER-os_device_matrix'
VARIANTS = {'declared_configurations', 'per_configuration_operations', 'environment_stability', 'portable_evidence'}
ROOT = Path(__file__).resolve().parents[1]


def required_cases():
    rows = json.loads((ROOT/'docs/macos-driver/phase-4-plan/acceptance-matrix.json').read_text())['rows']
    return {r['case_id'] for r in rows if r['required']} - {CASE}


def host_identity():
    def read(*args):
        return subprocess.check_output(args, text=True, timeout=5).strip()
    return dict(platform=platform.platform(), machine=platform.machine(),
                os_build=read('/usr/bin/sw_vers', '-buildVersion'),
                model=read('/usr/sbin/sysctl', '-n', 'hw.model'))


def validate_plan(plan):
    if not isinstance(plan, dict) or set(plan) != {'schema', 'release_id', 'configurations'} or plan['schema'] != 'macos.driver.device_plan':
        raise ValueError('explicit release coverage plan required')
    if not isinstance(plan['release_id'], str) or not plan['release_id'].strip():
        raise ValueError('release identity required')
    configs = plan['configurations']
    if not isinstance(configs, list) or not configs:
        raise ValueError('release-promised configurations must be declared')
    ids, hosts = set(), set()
    for c in configs:
        if not isinstance(c, dict) or set(c) != {'id', 'host'} or not isinstance(c['id'], str) or not re.fullmatch(r'[a-zA-Z0-9_-]{1,80}', c['id']):
            raise ValueError('invalid configuration identity')
        h = c['host']
        if not isinstance(h, dict) or set(h) != {'platform', 'machine', 'os_build', 'model'} or any(not isinstance(v, str) or not v.strip() for v in h.values()):
            raise ValueError('exact OS build, architecture and device model required')
        key = tuple(sorted(h.items()))
        if c['id'] in ids or key in hosts:
            raise ValueError('duplicate configuration or hardware identity')
        ids.add(c['id']); hosts.add(key)
    return configs


def binding(plan_path, config_id):
    plan = load(plan_path)
    matches = [c for c in validate_plan(plan) if c['id'] == config_id]
    if len(matches) != 1 or matches[0]['host'] != host_identity():
        raise ValueError('host does not match predeclared configuration')
    return dict(plan_sha256=digest(plan_path), configuration_id=config_id, host=matches[0]['host'])


def contained(root, raw):
    if not isinstance(raw, str) or Path(raw).is_absolute() or '..' in Path(raw).parts:
        raise ValueError('relative contained evidence path required')
    p = root / raw
    chain = [p]
    while chain[-1] != root:
        chain.append(chain[-1].parent)
    if any(q.is_symlink() for q in chain) or not p.resolve().is_relative_to(root.resolve()):
        raise ValueError('symlink or escaping evidence')
    return p


def validate_campaign(root, scope_hash=None):
    from check_macos_phase4_gate import load_report, current_source_inventory, artifact_errors
    from macos_phase4_catalog import case_suite
    from macos_phase4_unknowns import safety_test_errors
    m = load(root/'device-manifest.json'); plan = load(root/'device-plan.json')
    configs = validate_plan(plan)
    if m.get('schema') != 'macos.driver.device_campaign' or m.get('plan_sha256') != digest(root/'device-plan.json'):
        raise ValueError('coverage plan binding differs')
    if scope_hash is not None and m.get('scope_sha256') != scope_hash:
        raise ValueError('import scope differs')
    if not isinstance(m.get('reports'), list) or not m['reports']:
        raise ValueError('configuration reports missing')
    wanted = required_cases(); seen = {c['id']: set() for c in configs}; offline = set(); paths = set(); run_ids = set()
    hosts = {c['id']: c['host'] for c in configs}; hashes = current_source_inventory()
    rows = {r['case_id']: r for r in json.loads((ROOT/'docs/macos-driver/phase-4-plan/acceptance-matrix.json').read_text())['rows']}
    for entry in m['reports']:
        path = contained(root, entry['path'])
        if str(path) in paths or digest(path) != entry['sha256']:
            raise ValueError('duplicate or changed report')
        paths.add(str(path)); report, errors = load_report(path)
        if errors: raise ValueError('; '.join(errors))
        b = report.get('device_binding_before'); after = report.get('device_binding_after')
        if not isinstance(b, dict) or b != after or b.get('plan_sha256') != m['plan_sha256'] or b.get('configuration_id') not in hosts:
            raise ValueError('run lacks stable predeclared device binding')
        cid = b['configuration_id']; host = hosts[cid]
        if b.get('host') != host or any(report['host'].get(k) != host[k] for k in ('platform', 'machine')):
            raise ValueError('report environment differs from configuration')
        if report.get('source_hashes_after') != hashes or report.get('verdict') != 'pass' or not report.get('run_id') or report['run_id'] in run_ids:
            raise ValueError('stale, unsuccessful or duplicate run')
        run_ids.add(report['run_id'])
        if report['suite'] == 'offline':
            commands = report.get('execution', {}).get('commands', [])
            if cid in offline or len(commands) != 2 or {c['case_id'] for c in commands} != {'offline-swiftpm-suite', 'offline-phase4-python-suite'}:
                raise ValueError('one complete offline proof required per configuration')
            for command in commands:
                if command.get('exit_code') != 0 or type(command.get('test_count')) is not int or command['test_count'] <= 0:
                    raise ValueError('offline suite failed or empty')
                for stream in ('stdout', 'stderr'):
                    p = contained(path.parent, command[stream+'_artifact'])
                    if digest(p) != command[stream+'_sha256']: raise ValueError('offline log changed')
                if command['case_id'] == 'offline-swiftpm-suite' and safety_test_errors(contained(path.parent, command['stdout_artifact']).read_text()):
                    raise ValueError('expected-unknown safety proof missing')
            offline.add(cid); continue
        inputs = report.get('preflight_input_hashes')
        if not inputs or inputs != report.get('postflight_input_hashes') or report.get('execution', {}).get('build_exit_code') != 0:
            raise ValueError('built inputs changed or build failed')
        binaries = {Path(k).name: v for k, v in inputs.items() if Path(k).name in {'macos-driver', 'macos-driver-fixture'}}
        if len(binaries) != 2 or any(not isinstance(v, str) or not re.fullmatch('[0-9a-f]{64}', v) for v in binaries.values()):
            raise ValueError('build fingerprints missing')
        if report.get('preflight', {}).get('scope_valid') is not True or not report.get('scope_authorization_id'):
            raise ValueError('authorized live scope evidence missing')
        archived = report.get('device_binaries', {})
        if set(archived) != set(binaries): raise ValueError('portable binary evidence missing')
        for name, fingerprint in binaries.items():
            item = archived[name]
            if item.get('sha256') != fingerprint or digest(contained(path.parent, item['path'])) != fingerprint:
                raise ValueError('portable binary differs from built inputs')
        for case in report['cases']:
            name = case['case_id']
            if name not in wanted or name in seen[cid] or case.get('status') != 'pass':
                raise ValueError('missing, duplicate, recursive or nonpassing case')
            if report['suite'] not in {case_suite(rows[name]), 'regression'}:
                raise ValueError('wrong case suite')
            errors = artifact_errors(case, path)
            if errors: raise ValueError('; '.join(errors))
            seen[cid].add(name)
    if offline != set(hosts) or any(v != wanted for v in seen.values()):
        raise ValueError('every declared configuration needs offline proof and all 35 nonaggregate cases; exclusions do not pass')
    return dict(release_id=plan['release_id'], configurations=[dict(id=c['id'], host=c['host'], cases=sorted(seen[c['id']])) for c in configs], qualified_scope='declared OS builds/architectures/device models and underlying adapter routes only')


def package(plan, reports, output, scope_hash):
    validate_plan(load(plan))
    output.mkdir(mode=0o700, parents=False)
    shutil.copyfile(plan, output/'device-plan.json'); (output/'device-plan.json').chmod(0o600)
    entries = []
    for i, report in enumerate(reports):
        if output.resolve().is_relative_to(report.parent.resolve()): raise ValueError('campaign must be outside all source report directories')
        if any(p.is_symlink() for p in report.parent.rglob('*')): raise ValueError('symlink in report bundle')
        target = output/'runs'/str(i)
        shutil.copytree(report.parent, target)
        for p in target.rglob('*'):
            p.chmod(0o700 if p.is_dir() else 0o600)
        entries.append(dict(path=str((target/report.name).relative_to(output)), sha256=digest(target/report.name)))
    save(output/'device-manifest.json', dict(schema='macos.driver.device_campaign', plan_sha256=digest(output/'device-plan.json'), scope_sha256=scope_hash, reports=entries))
    summary = validate_campaign(output, scope_hash); save(output/'device-summary.json', summary)
    return summary


def import_case(campaign, output, scope_hash, driver, fixture):
    summary = validate_campaign(campaign, scope_hash)
    if load(campaign/'device-summary.json') != summary: raise ValueError('coverage summary differs')
    target = output/CASE
    if any(p.is_symlink() for p in campaign.rglob('*')): raise ValueError('symlink campaign')
    shutil.copytree(campaign, target)
    artifacts = []
    for p in target.rglob('*'):
        p.chmod(0o700 if p.is_dir() else 0o600)
        if p.is_file(): artifacts.append(dict(path=str(p.relative_to(output)), sha256=digest(p)))
    return dict(status='pass', oracle_independent=True, reason='all predeclared configurations passed underlying case oracles', artifacts=artifacts,
                variants=[dict(variant=v, status='pass', oracle_independent=True, artifact_paths=[CASE+'/device-summary.json']) for v in sorted(VARIANTS)])


def evidence_errors(case, report_path):
    if case.get('case_id') != CASE: return []
    try:
        roots = [contained(report_path.parent, a['path']).parent for a in case['artifacts'] if Path(a['path']).name == 'device-manifest.json']
        if len(roots) != 1: raise ValueError('one coverage manifest required')
        root = roots[0]; bound = {contained(report_path.parent, a['path']) for a in case['artifacts']}
        if any(p.is_symlink() or p.is_file() and p not in bound for p in root.rglob('*')): raise ValueError('unbound coverage evidence')
        if validate_campaign(root) != load(root/'device-summary.json'): raise ValueError('coverage summary differs')
    except (OSError, ValueError, KeyError, TypeError, AssertionError) as error:
        return ['OS/device coverage: '+str(error)]
    return []
