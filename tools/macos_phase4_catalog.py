"""Frozen Phase 4 case-to-suite routing shared by runner and gate."""
from typing import Any


def case_suite(row: dict[str, Any]) -> str:
    case_id = row["case_id"]
    if case_id.startswith("A01-NEG-") or row["operation"] in {"cancel", "reconcile"}:
        return "faults"
    if case_id in {"A01-REAL-textedit_create_save", "A01-REAL-finder_create_rename_open", "A01-REAL-calculator_expression"}:
        return "apps"
    if case_id.startswith(("A01-REAL-", "A01-DEFER-")):
        return "environment"
    operation = row["operation"]
    if operation in {"insert", "append", "clipboard_paste"}:
        return "text"
    if operation in {"key_hotkey", "foreground_move_click"}:
        return "input"
    if operation in {"scroll_reveal", "menu_modal", "standard_drag"}:
        return "composite"
    return "semantic"

