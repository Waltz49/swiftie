#!/usr/bin/env python3
"""Asset filenames required by the Swift Prowser app (for sync + bundle verify).

Scans swift/Prowser for ``AppAssets`` / toolbar icon names, plus fixed bundle files.
"""

from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent
SWIFT_ROOT = SCRIPT_DIR.parent
PROW_SER = SWIFT_ROOT / "Prowser"
ASSETS_DIR = PROW_SER / "Resources" / "Assets"

# Logical basenames always shipped (may be Swift-only under Resources/Assets).
_STATIC_BASENAMES = frozenset(
    {
        "Prowser",
        "run_from_source_icon",  # Swift Dock icon for `swift run`; not synced from repo assets/
        "padlock_bright",
        "noimage",
        "lorablob",
        "job_invalid_ref_preview",
    }
)

# Theme / dialog names not always matched by generic regexes.
_EXTRA_BASENAMES = frozenset(
    {
        "ai_icon_info_dark",
        "ai_icon_info_light",
        "reset_icon",
        "reset_icon_hover",
        "red_trash_icon",
        "series_image_refinement_icon",
        "series_text_refinement_icon",
        # ImageGenFunctionSwitcher.swift
        "editAI",
        "editAI_hover",
        "fromText",
        "fromText_hover",
        "expand_icon",
        "expand_icon_hover",
        "infill",
        "infill_hover",
    }
)

_VALID_BASENAME = re.compile(r"^[a-zA-Z][a-zA-Z0-9_]*$")

_NAME_RE = re.compile(
    r"""
    normalName:\s*"([^"]+)" |
    hoverName:\s*"([^"]+)" |
    normal:\s*"([^"]+)" |
    hover:\s*"([^"]+)" |
    baseName:\s*"([^"]+)" |
    nsImage\(name:\s*"([^"]+)" |
    image\(name:\s*"([^"]+)" |
    url\(name:\s*"([^"]+)" |
    static\s+let\s+fieldResetNormalName\s*=\s*"([^"]+)" |
    static\s+let\s+fieldResetHoverName\s*=\s*"([^"]+)"
    """,
    re.VERBOSE,
)


def _swift_sources() -> list[Path]:
    return sorted(PROW_SER.rglob("*.swift"))


def collect_basenames() -> set[str]:
    names: set[str] = set(_STATIC_BASENAMES) | set(_EXTRA_BASENAMES)
    for path in _swift_sources():
        text = path.read_text(encoding="utf-8", errors="ignore")
        for m in _NAME_RE.finditer(text):
            for g in m.groups():
                if g and _VALID_BASENAME.match(g):
                    names.add(g)
        if 'ai_icon_info_light' in text or 'ai_icon_info_dark' in text:
            names.add("ai_icon_info_light")
            names.add("ai_icon_info_dark")
    # Job-queue refinement / series toggles ship hover + active variants when present.
    for base in list(names):
        if not base.endswith("_icon"):
            continue
        if base.startswith("series_image_") or base.startswith("series_text_"):
            for suffix in ("_hover", "_active", "_active_hover"):
                names.add(base + suffix)
    return names


def resolve_asset_files(basenames: set[str]) -> tuple[set[str], list[str]]:
    """Return (concrete filenames under Assets, missing logical basenames)."""
    if not ASSETS_DIR.is_dir():
        return set(), sorted(basenames)

    by_stem: dict[str, list[str]] = {}
    for p in ASSETS_DIR.iterdir():
        if p.name.startswith("."):
            continue
        if p.is_dir():
            by_stem.setdefault(p.name, [])
            continue
        by_stem.setdefault(p.stem, []).append(p.name)

    required: set[str] = set()
    missing: list[str] = []

    for name in sorted(basenames):
        if name == "lorablob":
            if (ASSETS_DIR / "lorablob").exists():
                required.add("lorablob")
            else:
                missing.append(name)
            continue
        if name == "Prowser":
            for fn in ("Prowser.icns", "Prowser.png"):
                if (ASSETS_DIR / fn).is_file():
                    required.add(fn)
            if not any((ASSETS_DIR / fn).is_file() for fn in ("Prowser.icns", "Prowser.png")):
                missing.append("Prowser.icns")
            continue
        matches = by_stem.get(name)
        if not matches:
            missing.append(name)
            continue
        required.update(matches)

    return required, missing


def extras_on_disk(required_files: set[str]) -> list[str]:
    out: list[str] = []
    for p in sorted(ASSETS_DIR.iterdir(), key=lambda x: x.name):
        if p.name.startswith("."):
            continue
        rel = p.name
        if p.is_dir():
            if rel not in required_files:
                out.append(rel + "/")
        elif rel not in required_files:
            out.append(rel)
    return out


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--check",
        action="store_true",
        help="Exit 1 if required Assets are missing or extras are present",
    )
    parser.add_argument(
        "--list",
        action="store_true",
        help="Print required filenames (one per line)",
    )
    parser.add_argument(
        "--prune",
        action="store_true",
        help="Remove files under Resources/Assets that Swift does not use",
    )
    args = parser.parse_args()

    basenames = collect_basenames()
    required, missing = resolve_asset_files(basenames)

    if args.list:
        for fn in sorted(required):
            print(fn)
        return 0

    if args.check:
        failed = 0
        if missing:
            print("error: Swift Resources/Assets missing required basename(s):", file=sys.stderr)
            for name in missing:
                print(f"  {name}", file=sys.stderr)
            failed = 1
        extra = extras_on_disk(required)
        if extra:
            print("error: Swift Resources/Assets contains files not used by the app:", file=sys.stderr)
            for fn in extra:
                print(f"  {fn}", file=sys.stderr)
            failed = 1
        return failed

    if args.prune:
        import shutil

        pruned = 0
        for fn in extras_on_disk(required):
            path = ASSETS_DIR / fn.rstrip("/")
            if path.is_dir():
                shutil.rmtree(path)
            elif path.is_file():
                path.unlink()
            else:
                continue
            print(f"pruned: {fn}")
            pruned += 1
        print(f"pruned {pruned} file(s) from {ASSETS_DIR}")
        return 0

    print(f"basenames: {len(basenames)}")
    print(f"required files: {len(required)}")
    if missing:
        print(f"missing ({len(missing)}):")
        for name in missing:
            print(f"  {name}")
    extra = extras_on_disk(required)
    if extra:
        print(f"extras ({len(extra)}):")
        for fn in extra:
            print(f"  {fn}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())