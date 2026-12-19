#!/usr/bin/env python3
"""Headless subset of monorepo ``utils.py`` for the Swift ImageGenPython bundle."""

from __future__ import annotations

import os
from typing import Any


def display_to_path(display_path: str) -> str:
    """Expand ``~`` and normalize a path entered in the UI."""
    if not display_path:
        return display_path
    display_path = display_path.strip()
    if not display_path:
        return display_path
    return os.path.expanduser(display_path)


def normalize_path_for_display(path: str) -> str:
    """Show ``~/…`` instead of the full home path when applicable."""
    if not path:
        return path
    text = str(path).strip()
    if not text:
        return text
    home = os.path.expanduser("~")
    if text.startswith(home + os.sep):
        return "~" + text[len(home) :]
    if text == home:
        return "~"
    return text


def styled_message_box(*args: Any, **kwargs: Any):
    from headless_qt_shim import styled_message_box as _styled_message_box

    return _styled_message_box(*args, **kwargs)


def show_styled_ok_cancel(parent: Any, title: str, text: str, default_cancel: bool = True):
    from headless_qt_shim import QMessageBox, styled_message_box as _styled_message_box

    default_button = (
        QMessageBox.StandardButton.Cancel
        if default_cancel
        else QMessageBox.StandardButton.Ok
    )
    msg_box = _styled_message_box(
        parent,
        QMessageBox.Question,
        title,
        text,
        buttons=QMessageBox.StandardButton.Ok | QMessageBox.StandardButton.Cancel,
        default_button=default_button,
    )
    msg_box.exec()
    return msg_box.result_data["button"]


def show_styled_critical(parent: Any, title: str, text: str) -> None:
    from headless_qt_shim import QMessageBox, styled_message_box as _styled_message_box

    msg_box = _styled_message_box(
        parent,
        QMessageBox.Critical,
        title,
        text,
        buttons=QMessageBox.StandardButton.Ok,
        default_button=QMessageBox.StandardButton.Ok,
    )
    msg_box.exec()
