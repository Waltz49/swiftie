#!/usr/bin/env python3
"""Remove Qt/chat UI Python from swift/ImageGenPython (headless worker bundle only)."""

from __future__ import annotations

import shutil
import sys
from pathlib import Path

# Qt-only subtrees (never used by Swift subprocess workers).
_REMOVE_DIRS = ("chat_plugins",)

# Under theme/, only theme_defaults.py is needed by config.py (no Qt).
_THEME_KEEP = frozenset({"__init__.py", "theme_defaults.py", "theme_service.py"})

# Qt dialog / panel modules (Swift implements UI). Kept modules may still patch Qt out separately.
_REMOVE_PLUGIN_FILES = (
    "active_job_strip_content.py",
    "active_job_strip_widget.py",
    "debug_download_models_dialog.py",
    "debug_download_script_dialog.py",
    "expand_placement_canvas.py",
    "flux_prompt_system_mount.py",
    "generation_timing_dialog.py",
    "image_gen_controller.py",
    "image_gen_dialog.py",
    "image_gen_edit_custom_size.py",
    "image_gen_edit_dialog.py",
    "image_gen_expand_dialog.py",
    "image_gen_form_layout.py",
    "image_gen_function_switcher.py",
    "image_gen_infill_paint_dialog.py",
    "image_gen_job_queue_dialog.py",
    "image_gen_menu.py",
    "image_gen_model_selector.py",
    "image_gen_panel_dirty.py",
    "image_gen_panel_shell.py",
    "image_gen_parameter_panel.py",
    "image_gen_session_state.py",
    "image_gen_source_nav.py",
    "image_gen_submit_notice.py",
    "image_gen_unified_dialog.py",
    "imagegen_control_tooltips.py",
    "imagegen_flux_prompt_ai.py",
    "imagegen_prompt_grammar.py",
    "infill_paint_canvas.py",
    "job_card_status_widget.py",
    "job_prompt_tooltip.py",
    "job_queue_common.py",
    "job_queue_panel.py",
    "job_queue_skip_cooldown_button.py",
    "job_step_queue.py",
    "jobs_toolbar.py",
    "jobs_tools_menu.py",
    "lmstudio_caption.py",
    "lmstudio_instructions_pane.py",
    "lora_check_dialog.py",
    "lora_import_dialog.py",
    "lora_map_dialog.py",
    "lora_stack_field.py",
    "model_task_queue.py",
    "model_task_status_info.py",
    "prompt_display_layout.py",
    "jobs_display_mode.py",
)

_REMOVE_EXIF_FILES = ("exif_image_loader.py",)


def prune_bundle(root: Path) -> int:
    removed = 0
    for name in _REMOVE_DIRS:
        path = root / name
        if path.is_dir():
            shutil.rmtree(path)
            removed += 1
            print(f"removed dir {path.relative_to(root)}")
    theme = root / "theme"
    if theme.is_dir():
        for child in theme.iterdir():
            if child.name not in _THEME_KEEP:
                if child.is_dir():
                    shutil.rmtree(child)
                else:
                    child.unlink()
                removed += 1
                print(f"removed theme/{child.name}")
    plugins = root / "imagegen_plugins"
    for name in _REMOVE_PLUGIN_FILES:
        path = plugins / name
        if path.is_file():
            path.unlink()
            removed += 1
    exif_dir = root / "exif"
    for name in _REMOVE_EXIF_FILES:
        path = exif_dir / name
        if path.is_file():
            path.unlink()
            removed += 1
    for cache in root.rglob("__pycache__"):
        if cache.is_dir():
            shutil.rmtree(cache)
            removed += 1
    return removed


def main() -> int:
    if len(sys.argv) != 2:
        print(f"usage: {sys.argv[0]} /path/to/ImageGenPython", file=sys.stderr)
        return 2
    root = Path(sys.argv[1]).resolve()
    if not (root / "imagegen_plugins").is_dir():
        print(f"error: not an ImageGenPython tree: {root}", file=sys.stderr)
        return 1
    n = prune_bundle(root)
    print(f"prune_imagegen_qt_bundle: {n} path(s) under {root}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())