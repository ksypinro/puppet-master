"""K's paired-evidence contract. This module grants no runtime recovery authority."""
import json
from pathlib import Path
import re

CONTRACT_ID = 'K-expected-unknown-v1'
# All tests use fake emitters/targets and owned temporary state. Each must actually
# pass in the same current, integrity-checked full offline qualification report.
PAIRED_CASES = {'A01-OP-standard_drag', 'A01-NEG-crash_after_possible_dispatch', 'A01-NEG-cleanup_after_cancel'}
REQUIRED_TESTS = (
    ('NativeInputDispatcherTests', 'testLostInputIPCRemainsUnknown'),
    ('NativeInputDispatcherTests', 'testLostShutdownPreservesKnownFullAndCancelledPrefixes'),
    ('NativeInputDispatcherTests', 'testMissingFirstEmissionAcknowledgementNeverProvesZeroDispatch'),
    ('NativeRecoveryQualificationTests', 'testRealControlEOFAndMalformedFramesStopHeldPrefixesWithoutReplay'),
    ('NativeRecoveryQualificationTests', 'testEveryJournalCrashBoundaryReopensWithoutInventingDispatchOrReplaying'),
    ('NativeInputInterruptionMatrixTests', 'testThrowOrMalformedAcknowledgementAfterPossibleEmissionRetainsUncertaintyAtEveryPrefix'),
    ('NativeInputInterruptionMatrixTests', 'testRestartRecoveryReleasesDurableOwnedPrefixWithoutReplayingAnyGesture'),
    ('NativeHeldInputSafetyTests', 'testUnconfirmedReleaseCannotClearOwnership'),
    ('NativeHeldInputSafetyTests', 'testBrokenReleasePersistenceStillAttemptsEveryKnownOwnedUp'),
    ('NativeHeldInputTests', 'testForeignOrUnknownPhysicalInputNeverAcquiresOwnership'),
    ('NativeDragBoundaryTests', 'testTargetLossAfterDownDoesNotAuthorizeAnotherUnit'),
    ('NativeInputInterruptionMatrixTests', 'testEveryModifierDoubleClickAndDragPrefixStopsForCancelDeadlineGuardAndControlLoss'),
    ('NativeInputDispatcherTests', 'testTargetLossAfterDragDownPreservesUnknownAndCleanup'),
    ('NativeDispatchTests', 'testUncertainEmissionOrShutdownRetainsFenceAndKnownFactsAcrossJournalRestart'),
    ('NativeReconciliationSafetyTests', 'testWrongProcessAndCallerInventedEvidenceCannotResolveFence'),
    ('NativeSchedulerTests', 'testCrossJournalUnknownRecoverySurvivesOwnerRelease'),
)


def safety_test_errors(stdout):
    errors = []
    for suite, method in REQUIRED_TESTS:
        # XCTest's actual passed record, never a source mention or a started line.
        pattern = rf"^Test Case '-\[MacOSDriverTests\.{re.escape(suite)} {re.escape(method)}\]' passed \("
        if len(re.findall(pattern, stdout, re.MULTILINE)) != 1:
            errors.append(suite + '/' + method)
    return errors


def target_exit_errors(case, report_path):
    if case.get('case_id') in PAIRED_CASES - {'A01-OP-standard_drag'}:
        return recovery_trace_errors(case, report_path)
    if case.get('case_id') != 'A01-OP-standard_drag':
        return []
    artifacts = case.get('artifacts', [])
    records = [a for a in artifacts if isinstance(a, dict) and Path(a.get('path', '')).name == 'drag-trace.json']
    if len(records) != 1:
        return ['drag target-exit contract requires one integrity-bound trace']
    path = (report_path.parent / records[0]['path']).resolve()
    if not path.is_relative_to(report_path.parent.resolve()):
        return ['drag target-exit trace escapes report directory']
    try:
        trace = json.loads(path.read_text())
        targets = [r for r in trace if isinstance(r, dict) and r.get('variant') == 'target_exit'] if isinstance(trace,list) else []
        if len(targets) != 1:
            raise ValueError('missing or duplicate target-exit record')
        target = targets[0]; receipt = target.get('receipt', {})
        if target.get('qualification_contract') != CONTRACT_ID or target.get('post_dispatch_coverage') != 'required_offline' \
                or target.get('cut') != 'after_preparation_before_first_unit' or target.get('retried') is not False \
                or type(target.get('target_returncode')) is not int:
            raise ValueError('target-exit plane/contract is missing or malformed')
        if receipt.get('dispatch') != 'not_dispatched' or receipt.get('outcome') != 'refused' \
                or type(receipt.get('emitted_units')) is not int or receipt['emitted_units'] != 0 \
                or receipt.get('cleanup') != 'complete' or receipt.get('verification') not in ('unverified','unknown'):
            raise ValueError('live target-exit requires authoritative clean zero dispatch')
    except (OSError, ValueError, TypeError, AttributeError) as error:
        return ['drag target-exit contract: ' + str(error)]
    return []


def recovery_trace_errors(case, report_path):
    from macos_phase4_recovery import check_crash_record, check_held_record, held_plans, expected_events
    from macos_phase4_variants import REQUIRED_VARIANTS
    crash = case['case_id'] == 'A01-NEG-crash_after_possible_dispatch'
    filename = 'recovery-trace.json' if crash else 'held-trace.json'
    artifacts = [a for a in case.get('artifacts', []) if isinstance(a, dict) and Path(a.get('path','')).name == filename]
    if len(artifacts) != 1: return ['recovery contract requires one integrity-bound '+filename]
    path = (report_path.parent/artifacts[0]['path']).resolve()
    if not path.is_relative_to(report_path.parent.resolve()): return ['recovery trace escapes report directory']
    try:
        trace = json.loads(path.read_text())
        names = [r['variant'] for r in trace]
        if len(names) != len(set(names)) or set(names) != REQUIRED_VARIANTS[case['case_id']]:
            raise ValueError('missing/duplicate recovery variants')
        plans = {name: units for name, _, units in held_plans()}
        for record in trace:
            if record.get('qualification_contract') != CONTRACT_ID: raise ValueError('wrong contract')
            if crash:
                if record.get('permanent_uncertainty') != 'required_offline': raise ValueError('missing offline plane')
                check_crash_record(record)
            else:
                if record.get('control_watchdog_loss') != 'required_offline': raise ValueError('missing loss plane')
                total = len(plans[record['variant']]); prefixes = record['prefixes']
                if [r['prefix'] for r in prefixes] != list(range(total+1)):
                    raise ValueError('missing/duplicate held-input prefixes')
                for entry in prefixes:
                    if entry['total'] != total: raise ValueError('wrong plan size')
                    _,owned=expected_events(plans[record['variant']],entry['prefix'])
                    if entry.get('owned_at_cut') != owned: raise ValueError('held ownership does not match prefix')
                    check_held_record(entry)
    except (OSError, ValueError, TypeError, KeyError, AssertionError, AttributeError) as error:
        return ['recovery contract: '+str(error)]
    return []
