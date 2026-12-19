#!/usr/bin/env python3
"""EXIF user-comment → prompt text (port of image_gen_menu.initial_prompt_from_usercomment)."""

from __future__ import annotations

from typing import Optional


def initial_prompt_from_usercomment(raw: Optional[str]) -> Optional[str]:
    """Prompt text from EXIF user comment (same rules as image-gen Import)."""
    if raw is not None and not str(raw).strip():
        return ""
    if not raw:
        return None
    from exif.exif_utils import truncate_usercomment_before_prompt

    text = truncate_usercomment_before_prompt(raw).strip()
    return text or None