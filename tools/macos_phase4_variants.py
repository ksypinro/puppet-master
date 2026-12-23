"""Mandatory subcases already required by A01's first tier and I's acceptance cards.

A broad case-level pass cannot substitute for per-variant oracle evidence. These
names refine the frozen cases; they do not add optional support to the matrix.
"""
from itertools import combinations
_MODIFIERS = ('command', 'shift', 'option', 'control')
REQUIRED_VARIANTS = {
    'A01-DEFER-os_device_matrix': {'declared_configurations','per_configuration_operations','environment_stability','portable_evidence'},
    'A01-DEFER-observer_overhead_latency': {'matched_idle','matched_active','role_costs','latency_distributions','noise_and_identity','capture_finalization'},
    'A01-DEFER-activity_monitor_comparison': {'idle','cpu_one','cpu_two','memory','identity_refusal','unavailable_semantics'},
    'A01-DEFER-ime_layout_composition': {'ime_commit','ime_cancel','candidate_commit','dead_key_commit','unicode_selection','input_source_changed'},
    'A01-REAL-real_session_permissions_transitions': {'missing_accessibility','revoked_accessibility','lock_unlock','sleep_wake','logout_login'},
    'A01-REAL-replacement_races_real_apps': {'same_label_window_replaced','same_document_identifier_reused','stale_after_refresh','fresh_reference_press'},
    'A01-REAL-display_input_geometry_hardware': {'available_display_grid','clipped_point_refused','stale_geometry_refused','outside_displays_refused','unproven_spaces_refused','display_gap_policy'},
    'A01-REAL-finder_create_rename_open': {'create_rename_open','duplicate_names_scoped','rename_conflict_cancelled'},
    'A01-REAL-textedit_create_save': {'create_plain_save_reopen','changed_draft_refused','duplicate_title_refused'},
    'A01-NEG-crash_after_possible_dispatch': {'client_after_call', 'worker_after_call', 'supervisor_before_receipt', 'supervisor_after_receipt'},
    'A01-NEG-cleanup_after_cancel': {'keys-' + ('-'.join(c) or 'plain') for n in range(5) for c in combinations(_MODIFIERS,n)} | {'double_click','drag'},
    'A01-NEG-policy_denial': {'semantic_ax_denied', 'foreground_input_denied', 'clipboard_denied', 'observation_and_profile_denied'},
    'A01-OP-cancel': {'before_permit', 'after_key_down', 'after_mouse_down'},
    'A01-NEG-focus_geometry_interference': {'changed_text_receiver', 'changed_key_receiver_after_prepare', 'changed_geometry_after_prepare'},
    'A01-OP-foreground_move_click': {'move', 'left_single', 'left_double', 'right_single'},
    'A01-OP-key_hotkey': {'named_key', 'physical_key', 'modifier_hotkey', 'unknown_key_refusal', 'receiver_changed_refusal'},
    'A01-OP-scroll_reveal': {'inner_vertical', 'outer_horizontal', 'row173', 'no_progress', 'edge', 'reused_row', 'ambiguous_target', 'partial_wheel', 'changed_container'},
    'A01-OP-menu_modal': {'nested_menu', 'scoped_duplicate_label', 'disabled_item', 'owned_dismiss', 'delayed_callback', 'cancel', 'stale_window', 'unknown_callback'},
    'A01-OP-standard_drag': {'accepted_drop', 'rejected_destination', 'occluded_source', 'moved_source', 'target_exit', 'geometry_change', 'cancel_each_prefix'},
}


def variant_errors(case):
    required = REQUIRED_VARIANTS.get(case.get('case_id'), set())
    if not required:
        return []
    records = case.get('variants')
    if not isinstance(records, list):
        return ['required per-variant independent oracle evidence is missing']
    seen = set()
    errors = []
    for record in records:
        if not isinstance(record, dict) or not isinstance(record.get('variant'), str):
            errors.append('malformed variant evidence')
            continue
        name = record['variant']
        if name in seen:
            errors.append('duplicate variant evidence: ' + name)
        seen.add(name)
        if record.get('status') != 'pass' or record.get('oracle_independent') is not True or not record.get('artifact_paths'):
            errors.append('variant lacks a passing independent oracle: ' + name)
        elif not isinstance(record['artifact_paths'], list) or any(not isinstance(path, str) or path not in {
                artifact.get('path') for artifact in case.get('artifacts', []) if isinstance(artifact, dict)} for path in record['artifact_paths']):
            errors.append('variant oracle artifact is not integrity-bound: ' + name)
    missing = required - seen
    if missing:
        errors.append('required variants not executed: ' + ', '.join(sorted(missing)))
    return errors
