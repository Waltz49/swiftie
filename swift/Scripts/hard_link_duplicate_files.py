#!/usr/bin/env python3
"""Hard-link byte-identical regular files under a staging tree (DMG / .app resources)."""

from __future__ import annotations

import argparse
import hashlib
import os
import sys
from pathlib import Path


def _rank_resources_only(path: Path) -> tuple:
    s = path.as_posix()
    in_embedded = 1 if "/Prowser_Prowser.bundle/" in s else 0
    return (in_embedded, len(s), s)


def _rank_dmg_staging(path: Path, staging: Path) -> tuple:
    try:
        rel = path.relative_to(staging).as_posix()
    except ValueError:
        rel = path.as_posix()
    # Prefer signed/runtime .app resource paths, then embedded bundle, then source, then volume extras.
    if ".app/Contents/Resources/" in rel and "/Prowser_Prowser.bundle/" not in rel:
        tier = 0
    elif ".app/Contents/Resources/" in rel:
        tier = 1
    elif ".app/" in rel:
        tier = 2
    elif rel.startswith("source/"):
        tier = 3
    else:
        tier = 4
    return (tier, len(rel), rel)


def _collect_files(roots: list[Path]) -> list[Path]:
    files: list[Path] = []
    for root in roots:
        if not root.exists():
            continue
        if root.is_file() and not root.is_symlink():
            files.append(root)
            continue
        if not root.is_dir():
            continue
        for path in root.rglob("*"):
            if path.is_file() and not path.is_symlink():
                files.append(path)
    return files


def hard_link_duplicates(
    roots: list[Path],
    *,
    staging: Path | None = None,
    resources_only: bool = False,
) -> tuple[int, int]:
    files = _collect_files(roots)
    by_hash: dict[str, list[Path]] = {}
    for path in files:
        try:
            digest = hashlib.sha256(path.read_bytes()).hexdigest()
        except OSError as exc:
            print(f"warning: skip unreadable {path}: {exc}", file=sys.stderr)
            continue
        by_hash.setdefault(digest, []).append(path)

    linked = 0
    saved = 0
    for paths in by_hash.values():
        if len(paths) < 2:
            continue
        if resources_only:
            paths.sort(key=_rank_resources_only)
        else:
            base = staging or roots[0]
            paths.sort(key=lambda p: _rank_dmg_staging(p, base))
        canon = paths[0]
        try:
            canon_inode = canon.stat().st_ino
        except OSError:
            continue
        for dup in paths[1:]:
            try:
                st = dup.stat()
            except OSError:
                continue
            if st.st_ino == canon_inode:
                continue
            size = st.st_size
            dup.unlink()
            os.link(canon, dup)
            linked += 1
            saved += size
    return linked, saved


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Replace duplicate files with hard links to one canonical copy."
    )
    parser.add_argument(
        "--app-resources-only",
        action="store_true",
        help="Scan only APP/Contents/Resources (APP path is the sole ROOT argument).",
    )
    parser.add_argument(
        "roots",
        nargs="+",
        type=Path,
        help="Staging directory (DMG workdir) or .app bundle with --app-resources-only.",
    )
    args = parser.parse_args()
    roots = [p.resolve() for p in args.roots]

    if args.app_resources_only:
        if len(roots) != 1:
            print("error: --app-resources-only requires exactly one .app path", file=sys.stderr)
            return 2
        app = roots[0]
        scan = app / "Contents" / "Resources"
        if not scan.is_dir():
            return 0
        linked, saved = hard_link_duplicates([scan], resources_only=True)
    else:
        staging = roots[0]
        linked, saved = hard_link_duplicates(roots, staging=staging)

    if linked:
        print(f"Hard-linked {linked} duplicate file(s) (~{saved} bytes saved on disk)")
    else:
        print("No duplicate files to hard-link")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())