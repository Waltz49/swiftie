#!/usr/bin/env python3
"""Headless prefix/postfix rules (Swift bundle; port of chat_prefix_postfix apply rules)."""

from __future__ import annotations

import json
import re
import threading
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from config import get_config

_LOCK = threading.Lock()


@dataclass
class _Entry:
    id: str
    text: str
    use_with_text: bool
    use_with_images: bool
    is_prefix: bool
    is_postfix: bool
    active: bool


def _prefix_postfix_json_path() -> Path:
    return get_config().data_dir / "chat_prefix_postfix.json"


def _load_entries() -> list[_Entry]:
    path = _prefix_postfix_json_path()
    with _LOCK:
        if not path.is_file():
            return []
        try:
            data = json.loads(path.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError):
            return []
    raw = data.get("entries") if isinstance(data, dict) else None
    if not isinstance(raw, list):
        return []
    out: list[_Entry] = []
    for item in raw:
        if not isinstance(item, dict) or not item.get("id"):
            continue
        out.append(
            _Entry(
                id=str(item["id"]),
                text=str(item.get("text", "")),
                use_with_text=bool(item.get("use_with_text")),
                use_with_images=bool(item.get("use_with_images")),
                is_prefix=bool(item.get("is_prefix")),
                is_postfix=bool(item.get("is_postfix")),
                active=bool(item.get("active", True)),
            )
        )
    return out


def _rules_enabled() -> bool:
    return bool(get_config().load_settings().get("imagegen_add_chat_prefix_postfix", True))


def _norm(text: str) -> str:
    return re.sub(r"\s+", "", (text or "").casefold())


def _count(haystack: str, item: str) -> int:
    norm_item = _norm(item)
    if not norm_item:
        return 0
    return _norm(haystack).count(norm_item)


def _should_add_prefix(text: str, entry: _Entry) -> bool:
    if not entry.is_prefix or not entry.text:
        return False
    return _count(text, entry.text) < 1


def _should_add_postfix(text: str, entry: _Entry) -> bool:
    if not entry.is_postfix or not entry.text:
        return False
    count = _count(text, entry.text)
    if entry.is_prefix:
        return count < 2
    return count < 1


def apply_prefix_postfix_rules(text: str, *, for_images: bool) -> str:
    """Apply enabled prefix/postfix entries in list order."""
    if not _rules_enabled():
        return text
    prefixes: list[str] = []
    postfixes: list[str] = []
    for entry in _load_entries():
        if not entry.active:
            continue
        if for_images:
            if not entry.use_with_images:
                continue
        elif not entry.use_with_text:
            continue
        if _should_add_prefix(text, entry):
            prefixes.append(entry.text)
        if _should_add_postfix(text, entry):
            postfixes.append(entry.text)
    if not prefixes and not postfixes:
        return text
    parts: list[str] = []
    if prefixes:
        parts.append(" ".join(prefixes))
    if text:
        parts.append(text)
    if postfixes:
        parts.append(" ".join(postfixes))
    return " ".join(parts)