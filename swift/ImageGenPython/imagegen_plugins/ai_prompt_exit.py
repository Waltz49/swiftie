#!/usr/bin/env python3
"""Settings-backed hooks to transform prompts before AI model calls."""

from __future__ import annotations

import logging
import re
import subprocess

from config import get_config
from exit_scripts import (
    SETTING_IMAGE_AI_EXIT,
    SETTING_TEXT_AI_EXIT,
    build_exit_script_argv,
    exit_script_process_environment,
    get_exit_script_setting,
    make_exit_invocation_scratch_directory,
    remove_exit_invocation_scratch_directory,
)

_EXIT_TIMEOUT_SEC = 30
_LOREM_PLACEHOLDER_RE = re.compile(r"\{\{.*?\}\}", flags=re.DOTALL)


def restore_lorem_placeholders_for_dialog(text: str) -> str:
    """Collapse {{...}} lorem blocks to [L] when priming dialog prompt fields.

    Inverse of prowser_text_ai_exit.py expand_lorem_placeholder (run on generate).
    """
    if not text or "{{" not in text:
        return text
    return _LOREM_PLACEHOLDER_RE.sub("[L]", text)


def apply_text_ai_exit(text: str) -> str:
    """Run the configured text AI exit script before LMStudio calls."""
    return _invoke_exit_for_setting(text, SETTING_TEXT_AI_EXIT)


def apply_image_ai_exit(text: str) -> str:
    """Run the configured image AI exit script before image model calls."""
    from imagegen_plugins.prefix_postfix_rules import apply_prefix_postfix_rules

    with_rules = apply_prefix_postfix_rules(text, for_images=True)
    return _invoke_exit_for_setting(with_rules, SETTING_IMAGE_AI_EXIT)


def apply_image_ai_exit_to_payload(payload: dict) -> None:
    """Apply image exit to the final worker generate prompt in place."""
    raw = str(payload.get("prompt") or "")
    if raw:
        payload["prompt"] = apply_image_ai_exit(raw)


def apply_image_ai_exit_to_prompt_values(values: dict) -> bool:
    """Apply image prompt exit to submit/job values; return True if prompt changed."""
    from imagegen_plugins.flux_prompt_job import has_flux_prompt_ai_job

    if has_flux_prompt_ai_job(values):
        return False
    raw = str(values.get("prompt") or "")
    if not raw:
        return False
    filtered = apply_image_ai_exit(raw)
    if filtered == raw:
        return False
    values["prompt"] = filtered
    return True


def imagegen_values_for_dialog_save(values: dict, panel) -> dict:
    """Persist dialog settings using the user's raw prompt text."""
    from imagegen_plugins.job_values_snapshot import strip_dialog_leaked_job_queue_flags

    out = dict(values)
    strip_dialog_leaked_job_queue_flags(out)
    getter = getattr(panel, "get_prompt_text", None)
    if getter is not None:
        out["prompt"] = getter()
    return out


def _prompt_filter_exits_enabled() -> bool:
    settings = get_config().load_settings()
    return bool(settings.get("use_prompt_filter_exits"))


def apply_prompt_exits_after_flux_job_resolution(values: dict) -> bool:
    """Apply image prompt exit once flux AI job metadata is final for this submit."""
    from imagegen_plugins.flux_prompt_job import has_flux_prompt_ai_job

    if has_flux_prompt_ai_job(values):
        return False
    changed = apply_image_ai_exit_to_prompt_values(values)
    if changed:
        try:
            from imagegen_plugins.image_gen_form_layout import (
                apply_sentence_case_after_prompt_exit,
            )
        except ImportError:
            apply_sentence_case_after_prompt_exit = lambda _values: False  # Swift bundle
        if apply_sentence_case_after_prompt_exit(values):
            changed = True
    return changed


def _invoke_exit_for_setting(text: str, setting_key: str) -> str:
    if not _prompt_filter_exits_enabled():
        logging.debug(
            "prompt filter exit skipped (%s): use_prompt_filter_exits disabled",
            setting_key,
        )
        return text
    raw = get_exit_script_setting(setting_key)
    if not raw and setting_key == SETTING_IMAGE_AI_EXIT:
        raw = get_exit_script_setting(SETTING_TEXT_AI_EXIT)
    if not raw:
        logging.debug("prompt filter exit skipped (%s): no script configured", setting_key)
        return text
    return _invoke_exit_script(raw, text, setting_key=setting_key)


def _invoke_exit_script(raw: str, text: str, *, setting_key: str = "") -> str:
    argv = build_exit_script_argv(raw, text)
    if not argv:
        logging.debug(
            "prompt filter exit skipped (%s): could not resolve command %r",
            setting_key or "exit",
            raw,
        )
        return text

    script_path = argv[1] if len(argv) > 1 else argv[0]
    scratch = make_exit_invocation_scratch_directory()
    env = exit_script_process_environment(script_path, tmp_dir=scratch)
    try:
        try:
            result = subprocess.run(
                argv,
                capture_output=True,
                text=True,
                timeout=_EXIT_TIMEOUT_SEC,
                env=env,
            )
        except (OSError, subprocess.TimeoutExpired) as e:
            logging.debug(
                "prompt filter exit failed (%s): %s argv=%r",
                setting_key or "exit",
                e,
                argv,
            )
            return text

        if result.returncode != 0:
            logging.debug(
                "prompt filter exit nonzero (%s): code=%s stderr=%r argv=%r",
                setting_key or "exit",
                result.returncode,
                (result.stderr or "").strip(),
                argv,
            )
            return text

        return result.stdout.rstrip("\n")
    finally:
        remove_exit_invocation_scratch_directory(scratch)
