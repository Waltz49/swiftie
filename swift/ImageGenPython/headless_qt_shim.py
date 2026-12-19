#!/usr/bin/env python3
"""Small QColor/QImage/message-box shims for the Swift ImageGenPython bundle."""

from __future__ import annotations

from dataclasses import dataclass
from typing import Any, Dict, Optional

from PIL import Image


class QColor:
    """Subset of ``QColor`` for browse/job-queue hex helpers in ``config.py``."""

    def __init__(self, r: int, g: int, b: int, a: int = 255) -> None:
        self._r = max(0, min(255, int(r)))
        self._g = max(0, min(255, int(g)))
        self._b = max(0, min(255, int(b)))
        self._a = max(0, min(255, int(a)))

    def red(self) -> int:
        return self._r

    def green(self) -> int:
        return self._g

    def blue(self) -> int:
        return self._b

    def rgb(self) -> int:
        return (self._r << 16) | (self._g << 8) | self._b

    def name(self) -> str:
        return f"#{self._r:02x}{self._g:02x}{self._b:02x}"

    def darker(self, factor: int = 200) -> QColor:
        if factor <= 0:
            factor = 100
        return QColor(
            self._r * 100 // factor,
            self._g * 100 // factor,
            self._b * 100 // factor,
            self._a,
        )

    def lighter(self, factor: int = 150) -> QColor:
        if factor <= 100:
            return QColor(self._r, self._g, self._b, self._a)
        weight = factor - 100
        return QColor(
            self._r + (255 - self._r) * weight // 100,
            self._g + (255 - self._g) * weight // 100,
            self._b + (255 - self._b) * weight // 100,
            self._a,
        )

    def alpha(self) -> int:
        return self._a


class QImage:
    """PIL-backed stand-in for infill paint mask pixels."""

    class Format:
        Format_ARGB32 = 0

    def __init__(self, pil: Image.Image) -> None:
        self._pil = pil.convert("RGBA")

    def isNull(self) -> bool:
        return self._pil is None

    def convertToFormat(self, _fmt: int) -> QImage:
        return self

    def width(self) -> int:
        return int(self._pil.width)

    def height(self) -> int:
        return int(self._pil.height)

    def pixelColor(self, x: int, y: int) -> QColor:
        r, g, b, a = self._pil.getpixel((x, y))
        return QColor(r, g, b, a)


class QMessageBox:
    class Icon:
        Information = 1
        Warning = 2
        Critical = 3
        Question = 4

    class StandardButton:
        Ok = 0x00000400
        Cancel = 0x00400000

    Warning = Icon.Warning
    Critical = Icon.Critical
    Question = Icon.Question


@dataclass
class _HeadlessMessageDialog:
    result_data: Dict[str, Any]

    def exec(self) -> int:
        return 0


def styled_message_box(
    parent: Any,
    icon: Any,
    title: str,
    text: str,
    *,
    buttons: int = QMessageBox.StandardButton.Ok,
    default_button: int = QMessageBox.StandardButton.Ok,
    **_: Any,
) -> _HeadlessMessageDialog:
    del parent, icon, title, text, buttons, default_button
    return _HeadlessMessageDialog(
        result_data={"button": QMessageBox.StandardButton.Cancel}
    )