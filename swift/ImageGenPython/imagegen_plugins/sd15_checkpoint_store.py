#!/usr/bin/env python3
"""Install SD 1.5 Civitai single-file checkpoints into the HF hub cache."""

from __future__ import annotations

import os
import shutil
from pathlib import Path
from typing import Iterable

SD15_HUB_CHECKPOINT_SNAPSHOT = "local-civitai"
SD15_HUB_CHECKPOINT_FILENAME = "checkpoint.safetensors"


def _hf_hub_cache_root() -> Path:
    try:
        from huggingface_hub.constants import HF_HUB_CACHE
    except ImportError:
        hf_home = (os.environ.get("HF_HOME") or "").strip()
        if hf_home:
            return Path(hf_home).expanduser() / "hub"
        return Path.home() / ".cache" / "huggingface" / "hub"
    return Path(HF_HUB_CACHE)


def sd15_stored_checkpoint_path(hf_model_id: str) -> Path:
    rid = (hf_model_id or "").strip()
    repo_dir = _hf_hub_cache_root() / f"models--{rid.replace('/', '--')}" / "snapshots"
    return repo_dir / SD15_HUB_CHECKPOINT_SNAPSHOT / SD15_HUB_CHECKPOINT_FILENAME


def _readable_safetensors(path: Path) -> bool:
    try:
        resolved = path.expanduser()
    except OSError:
        return False
    if not resolved.is_file() or resolved.suffix.lower() != ".safetensors":
        return False
    try:
        return resolved.stat().st_size > 0
    except OSError:
        return False


def _same_file(lhs: Path, rhs: Path) -> bool:
    try:
        return lhs.expanduser().resolve() == rhs.expanduser().resolve()
    except OSError:
        return False


def _is_under_downloads(path: Path) -> bool:
    try:
        src = path.expanduser().resolve()
        downloads = (Path.home() / "Downloads").resolve()
    except OSError:
        return False
    if not src.is_file():
        return False
    return src.parent == downloads


def _promote_into_store(hf_model_id: str, source: Path, *, dest: Path) -> Path | None:
    dest.parent.mkdir(parents=True, exist_ok=True)
    src = source.expanduser()
    if _same_file(src, dest):
        return dest if _readable_safetensors(dest) else None
    if not _readable_safetensors(src):
        return None
    try:
        if dest.is_file():
            if _same_file(src, dest):
                return dest
            if src.stat().st_size == dest.stat().st_size:
                if _is_under_downloads(src):
                    src.unlink()
                return dest if _readable_safetensors(dest) else None
    except OSError:
        pass
    try:
        if _is_under_downloads(src):
            shutil.move(str(src), str(dest))
        else:
            shutil.copy2(str(src), str(dest))
    except OSError as exc:
        print(f"[sd15] Could not install checkpoint for {hf_model_id!r}: {exc}")
        return None
    return dest if _readable_safetensors(dest) else None


def ensure_sd15_checkpoint_installed(
    hf_model_id: str,
    *,
    import_candidates: Iterable[str] = (),
) -> Path | None:
    """Return hub-cache checkpoint path, importing from Downloads candidates when needed."""
    rid = (hf_model_id or "").strip()
    if not rid:
        return None
    stored = sd15_stored_checkpoint_path(rid)
    if _readable_safetensors(stored):
        return stored
    for raw in import_candidates:
        path = Path(str(raw)).expanduser()
        if not _readable_safetensors(path):
            continue
        if promoted := _promote_into_store(rid, path, dest=stored):
            print(f"[sd15] Installed checkpoint for {rid} at {promoted}")
            try:
                from imagegen_plugins.image_gen_model_availability import (
                    invalidate_model_local_cache,
                )

                invalidate_model_local_cache("sd15_diffusers", rid)
            except Exception:
                pass
            return promoted
    return None


def resolve_checkpoint_into_store(
    hf_model_id: str,
    source: Path,
    *,
    import_candidates: Iterable[str] = (),
) -> Path | None:
    rid = (hf_model_id or "").strip()
    if not rid:
        return None
    stored = sd15_stored_checkpoint_path(rid)
    if _readable_safetensors(stored):
        if _same_file(source, stored):
            return stored
    if not _readable_safetensors(source):
        return None
    if _same_file(source, stored):
        return stored
    if promoted := _promote_into_store(rid, source, dest=stored):
        try:
            from imagegen_plugins.image_gen_model_availability import (
                invalidate_model_local_cache,
            )

            invalidate_model_local_cache("sd15_diffusers", rid)
        except Exception:
            pass
        return promoted
    return ensure_sd15_checkpoint_installed(rid, import_candidates=import_candidates)