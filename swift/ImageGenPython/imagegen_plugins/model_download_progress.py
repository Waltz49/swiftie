#!/usr/bin/env python3
"""Headless Hugging Face model download progress (Swift Prowser bundle; no Qt)."""

from __future__ import annotations

from typing import Any, Callable, TypeVar

_T = TypeVar("_T")


class ModelDownloadCancelled(Exception):
    """Reserved for cancel semantics; headless downloads do not cancel mid-flight."""


def _build_tqdm_class(
    *,
    emit_progress: Callable[[float, float, str], None] | None = None,
) -> type:
    def _notify(bar: Any) -> None:
        if emit_progress is None:
            return
        emit_progress(float(bar._n), float(bar._total), str(bar.desc or ""))

    class _HeadlessSnapshotDownloadProgress:
        """Minimal tqdm stand-in for huggingface_hub.snapshot_download."""

        def __init__(self, *args: Any, **kwargs: Any) -> None:
            self.desc = str(kwargs.pop("desc", "") or "")
            self._n = float(kwargs.pop("initial", 0) or 0)
            self._total = float(kwargs.pop("total", 0) or 0)
            self.format_dict: dict[str, Any] = {"rate": None}
            for key in (
                "disable",
                "name",
                "log_level",
                "unit",
                "unit_scale",
                "unit_divisor",
                "file",
                "mininterval",
                "maxinterval",
                "miniters",
                "ascii",
                "position",
                "leave",
                "dynamic_ncols",
                "smoothing",
                "bar_format",
            ):
                kwargs.pop(key, None)
            _notify(self)

        @property
        def total(self) -> float:
            return self._total

        @total.setter
        def total(self, value: float | int | None) -> None:
            self._total = float(value or 0)
            _notify(self)

        @property
        def n(self) -> float:
            return self._n

        def update(self, n: float | int | None = 1) -> float:
            if n is None:
                return self._n
            self._n += float(n)
            _notify(self)
            return self._n

        def refresh(self) -> None:
            _notify(self)

        def set_description(self, desc: str | None = None, refresh: bool = True) -> None:
            self.desc = str(desc or "")
            if refresh:
                self.refresh()

        def set_description_str(self, desc: str, refresh: bool = True) -> None:
            self.set_description(desc, refresh=refresh)

        def set_postfix_str(self, postfix: str, refresh: bool = False) -> None:
            pass

        def set_transfer_postfix_str(self, postfix: str, refresh: bool = False) -> None:
            pass

        def update_transfer(self, n: int | float | None = 1) -> None:
            pass

        def close(self, *args: Any, **kwargs: Any) -> None:
            pass

        def __enter__(self) -> _HeadlessSnapshotDownloadProgress:
            return self

        def __exit__(self, *args: Any) -> None:
            pass

    return _HeadlessSnapshotDownloadProgress


def run_model_download_with_progress(
    parent: Any,
    *,
    title: str,
    repo_id: str,
    download_fn: Callable[[type], _T],
    emit_progress: Callable[[float, float, str], None] | None = None,
) -> _T:
    del parent, title, repo_id  # Swift UI owns confirmation/progress; kept for call-site parity.
    tqdm_class = _build_tqdm_class(emit_progress=emit_progress)
    return download_fn(tqdm_class)