#!/usr/bin/env python3
"""Headless theme helpers for ``config.py`` (Swift ImageGenPython bundle; no Qt)."""

from __future__ import annotations

import subprocess
from dataclasses import dataclass
from typing import Any, Dict, Optional

from theme.theme_defaults import (
    default_dark_theme_colors,
    default_light_theme_colors,
    default_user_theme_colors,
)

BUILTIN_THEME_IDS = frozenset({"dark", "light", "user", "system"})
EDITABLE_BUILTIN_THEME_IDS = frozenset({"dark", "light", "user"})
THEMES = frozenset({"dark", "light"})


@dataclass(frozen=True)
class _ThemeRef:
    theme_id: str


def system_appearance_theme_id() -> str:
    try:
        proc = subprocess.run(
            ["defaults", "read", "-g", "AppleInterfaceStyle"],
            capture_output=True,
            text=True,
            timeout=2,
            check=False,
        )
        if proc.returncode == 0 and proc.stdout.strip().lower() == "dark":
            return "dark"
        if proc.returncode != 0:
            return "light"
    except (OSError, subprocess.SubprocessError):
        pass
    return "dark"


def normalize_theme_id(
    theme_id: str,
    *,
    custom_themes: Optional[dict] = None,
    config: Any = None,
) -> str:
    del config
    tid = (theme_id or "dark").lower()
    if tid in THEMES or tid in ("user", "system"):
        return tid
    if isinstance(custom_themes, dict) and tid in custom_themes:
        return tid
    return "dark"


def merge_custom_theme_browse_transparency(raw: Optional[dict]) -> Dict[str, Any]:
    from config import default_browse_transparency_entry

    out = default_browse_transparency_entry()
    if not isinstance(raw, dict):
        return out
    tc = raw.get("transparency_color")
    if isinstance(tc, (list, tuple)) and len(tc) >= 3:
        try:
            out["transparency_color"] = [int(tc[0]), int(tc[1]), int(tc[2])]
        except (TypeError, ValueError):
            pass
    if "use_diamonds" in raw:
        out["use_diamonds"] = bool(raw["use_diamonds"])
    bbc = raw.get("browse_border_color")
    if isinstance(bbc, (list, tuple)) and len(bbc) >= 3:
        try:
            out["browse_border_color"] = [int(bbc[0]), int(bbc[1]), int(bbc[2])]
        except (TypeError, ValueError):
            pass
    return out


def merge_custom_theme_colors(
    stored: Optional[Dict[str, Any]],
    base: str,
) -> Dict[str, Any]:
    if base == "light":
        out = default_light_theme_colors()
    elif base == "user":
        out = default_user_theme_colors()
    else:
        out = default_dark_theme_colors()
    if isinstance(stored, dict):
        for key, val in stored.items():
            if key in out and isinstance(val, str) and val.strip():
                out[key] = val.strip()
    return out


def merge_custom_themes(raw: Optional[dict]) -> Dict[str, Dict[str, Any]]:
    out: Dict[str, Dict[str, Any]] = {}
    if not isinstance(raw, dict):
        return out
    for slug, ent in raw.items():
        if not isinstance(slug, str) or not slug or slug in BUILTIN_THEME_IDS:
            continue
        if not isinstance(ent, dict):
            continue
        base = str(ent.get("base") or "dark").lower()
        if base not in EDITABLE_BUILTIN_THEME_IDS:
            base = "dark"
        display_name = str(ent.get("display_name") or slug).strip() or slug
        colors = merge_custom_theme_colors(ent.get("colors"), base)
        browse_transparency = merge_custom_theme_browse_transparency(
            ent.get("browse_transparency")
        )
        out[slug] = {
            "display_name": display_name,
            "base": base,
            "colors": colors,
            "browse_transparency": browse_transparency,
        }
    return out


def get_custom_theme_entry(
    custom_themes: Optional[dict],
    theme_id: str,
) -> Optional[Dict[str, Any]]:
    merged = merge_custom_themes(custom_themes)
    return merged.get((theme_id or "").lower())


def is_custom_theme_id(theme_id: Optional[str], custom_themes: Optional[dict]) -> bool:
    tid = (theme_id or "").lower()
    if not tid or tid in BUILTIN_THEME_IDS:
        return False
    return isinstance(custom_themes, dict) and tid in custom_themes


def resolved_ui_theme_from_settings(settings: dict) -> str:
    ui = (settings.get("ui_theme") or "dark").lower()
    custom_themes = merge_custom_themes(settings.get("custom_themes"))
    if ui == "system":
        return system_appearance_theme_id()
    return normalize_theme_id(ui, custom_themes=custom_themes)


def get_active_theme() -> _ThemeRef:
    from config import get_config

    settings = get_config().load_settings()
    return _ThemeRef(theme_id=resolved_ui_theme_from_settings(settings))