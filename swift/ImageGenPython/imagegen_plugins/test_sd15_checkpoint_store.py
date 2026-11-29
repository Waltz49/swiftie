#!/usr/bin/env python3
"""Unit tests for SD 1.5 Civitai checkpoint install into HF hub cache."""

from __future__ import annotations

import os
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from imagegen_plugins.hf_model_ids import REALISTIC_VISION_V6_NOVAE
from imagegen_plugins.sd15_checkpoint_store import (
    ensure_sd15_checkpoint_installed,
    sd15_stored_checkpoint_path,
)


class SD15CheckpointStoreTests(unittest.TestCase):
    def test_moves_downloads_file_into_hub_cache(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            hub = Path(tmp) / "hub"
            downloads = Path(tmp) / "Downloads"
            downloads.mkdir()
            src = downloads / "Realistic_Vision_V6.0_NV_B1.safetensors"
            payload = b"x" * 4096
            src.write_bytes(payload)

            with mock.patch(
                "imagegen_plugins.sd15_checkpoint_store.Path.home",
                return_value=Path(tmp),
            ):
                with mock.patch(
                    "imagegen_plugins.sd15_checkpoint_store._hf_hub_cache_root",
                    return_value=hub,
                ):
                    dest = sd15_stored_checkpoint_path(REALISTIC_VISION_V6_NOVAE)
                    installed = ensure_sd15_checkpoint_installed(
                        REALISTIC_VISION_V6_NOVAE,
                        import_candidates=[str(src)],
                    )
            self.assertIsNotNone(installed)
            self.assertEqual(installed, dest)
            self.assertTrue(dest.is_file())
            self.assertFalse(src.exists())
            self.assertEqual(dest.read_bytes(), payload)


if __name__ == "__main__":
    unittest.main()