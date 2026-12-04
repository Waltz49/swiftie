#!/usr/bin/env python3
"""Verify swift/ImageGenPython imports for Swift worker entry points."""

from __future__ import annotations

import importlib
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1] / "ImageGenPython"
sys.path.insert(0, str(ROOT))

CHECKS = [
    "workers.imagegen_generate_worker",
    "imagegen_plugins.lora_ops_worker",
    "imagegen_plugins.swift_apply_lora_worker_payload_cli",
    "imagegen_plugins.swift_job_values_snapshot_cli",
    "imagegen_plugins",
]


def main() -> int:
    failures: list[str] = []
    for name in CHECKS:
        try:
            importlib.import_module(name)
        except Exception as exc:
            failures.append(f"{name}: {exc}")
    from imagegen_plugins import discover_plugins, plugin_by_id
    from imagegen_plugins.image_gen_dim_limits import effective_max_for_plugin
    from imagegen_plugins.image_gen_pipeline_modes import build_worker_payload
    from imagegen_plugins.job_values_snapshot import enrich_values_with_worker_lora_fields

    plugins = discover_plugins()
    if not plugins:
        failures.append("discover_plugins: empty")
    p = plugin_by_id("flux_schnell_mflux")
    if p is None:
        failures.append("plugin_by_id flux_schnell_mflux missing")
    else:
        v = {"prompt": "test", "mflux_lora_stack": [], "width": 1024, "height": 1024}
        try:
            enrich_values_with_worker_lora_fields(
                p, v, output_path="/tmp/.prowser_verify.png", apply_image_exit=False
            )
        except Exception as exc:
            failures.append(f"enrich_values_with_worker_lora_fields: {exc}")
        try:
            build_worker_payload(
                p.pipeline_id,
                dict(v),
                "/tmp/.prowser_verify.png",
                p.hf_model_id,
                effective_max_side=effective_max_for_plugin(p),
                apply_image_exit=True,
            )
        except Exception as exc:
            failures.append(f"build_worker_payload apply_image_exit=True: {exc}")
    if failures:
        for line in failures:
            print(line, file=sys.stderr)
        return 1
    print(f"OK ({len(plugins)} plugins)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())