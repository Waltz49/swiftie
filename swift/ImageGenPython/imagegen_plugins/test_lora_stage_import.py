#!/usr/bin/env python3
"""Staged LoRA import must not assume compatibility or enable in Create."""

from __future__ import annotations

import unittest
from unittest.mock import patch

from imagegen_plugins.lora_user_entries import FluxLoraEntry


class TestStageUserLoraEntry(unittest.TestCase):
    def test_stage_does_not_enable_or_mark_supported(self) -> None:
        from imagegen_plugins.image_gen_persistence import stage_user_lora_entry

        entry = FluxLoraEntry(
            host_id="flux_dev",
            lora_id="user_testlora",
            display_name="Test",
            repo_id="",
            filename="test.safetensors",
            scale=1.0,
            best_guess=1.0,
            local_path="/tmp/test.safetensors",
            base_hf_model_id="black-forest-labs/FLUX.1-dev",
        )
        captured: dict = {}

        def fake_mutate(mutate_fn):
            imagegen: dict = {"lora_catalog": {}}
            mutate_fn(imagegen)
            captured["imagegen"] = imagegen

        with patch(
            "imagegen_plugins.image_gen_persistence._mutate_imagegen_settings",
            side_effect=fake_mutate,
        ):
            stage_user_lora_entry(entry)

        lc = captured["imagegen"]["lora_catalog"]
        self.assertIn("user_testlora", lc.get("user_entries", {}))
        self.assertNotIn("user_testlora", lc.get("model_support", {}))
        bm = lc.get("by_model", {})
        flux_slice = bm.get("flux1Dev", bm.get("black-forest-labs/FLUX.1-dev", {}))
        enabled = flux_slice.get("enabled_ids", []) if isinstance(flux_slice, dict) else []
        self.assertNotIn("user_testlora", enabled)


class TestBuildUserLoraEntryDeferredCopy(unittest.TestCase):
    def test_deferred_copy_leaves_weights_at_source(self) -> None:
        from pathlib import Path
        from tempfile import TemporaryDirectory
        from unittest.mock import patch

        from imagegen_plugins.hf_model_ids import FLUX1_DEV
        from imagegen_plugins.lora_user_entries import (
            USER_LORA_CACHE_ROOT,
            build_user_lora_entry,
        )

        with TemporaryDirectory() as tmp:
            src = Path(tmp) / "probe_me.safetensors"
            src.write_bytes(b"\x00" * 2048)
            with patch(
                "imagegen_plugins.lora_user_entries.merged_lora_catalog",
                return_value={},
            ):
                entry = build_user_lora_entry(
                    source_path=src,
                    display_name="Probe",
                    model_key=FLUX1_DEV,
                    copy_to_cache=False,
                )
            self.assertEqual(Path(entry.local_path).resolve(), src.resolve())
            cache_dir = USER_LORA_CACHE_ROOT / entry.lora_id
            self.assertFalse(cache_dir.exists())


class TestDedupeDownloadsKeepsStagedSource(unittest.TestCase):
    def test_catalog_entry_pointing_at_download_is_not_deleted(self) -> None:
        from pathlib import Path
        from tempfile import TemporaryDirectory
        from types import SimpleNamespace

        from imagegen_plugins import lora_compatibility_checker as checker

        with TemporaryDirectory() as tmp:
            src = Path(tmp) / "staged.safetensors"
            src.write_bytes(b"\x01" * 4096)
            staged = SimpleNamespace(lora_id="user_staged")
            with patch.object(checker, "_downloads_safetensors_paths", return_value=[src]), \
                 patch.object(checker, "catalog_entries_sorted", return_value=[staged]), \
                 patch.object(checker, "local_lora_weights_path", return_value=src):
                scanned, deleted = checker.dedupe_downloads_loras({})
            self.assertEqual((scanned, deleted), (1, 0))
            self.assertTrue(src.is_file())


class TestEnrichPreservesUserMetadata(unittest.TestCase):
    def test_enrich_does_not_overwrite_user_fields(self) -> None:
        from unittest.mock import MagicMock, patch

        from imagegen_plugins.image_gen_persistence import enrich_lora_origin_metadata
        from imagegen_plugins.lora_origin_lookup import LoraOriginMatch
        from imagegen_plugins.lora_user_entries import FluxLoraEntry

        entry = FluxLoraEntry(
            host_id="flux_dev",
            lora_id="user_test_preserve",
            display_name="My LoRA",
            repo_id="",
            filename="",
            scale=1.0,
            best_guess=0.8,
            local_path="/tmp/x.safetensors",
            base_hf_model_id="black-forest-labs/FLUX.1-dev",
            trigger_word="user trigger",
            comment="user note",
            reference_prompt="user ref",
            source_path="/Users/me/Downloads/x.safetensors",
            safetensors_origin="https://example.com/file",
            web_page_url="https://example.com/page",
        )
        match = LoraOriginMatch(
            source_kind="civitai",
            confidence="high",
            trigger_word="online trigger",
            page_url="https://civitai.com/models/1",
            download_url="https://civitai.com/api/download/models/2",
            repo_id="org/model",
            filename="weights.safetensors",
        )
        captured: dict = {}

        def fake_update(lora_id: str, **kwargs):
            captured["lora_id"] = lora_id
            captured.update(kwargs)

        from imagegen_plugins.image_gen_persistence import _UNSET

        with patch("imagegen_plugins.lora_catalog.get_lora_entry", return_value=entry), patch(
            "imagegen_plugins.lora_origin_lookup.entry_needs_origin_lookup",
            return_value=True,
        ), patch(
            "imagegen_plugins.lora_origin_lookup.lookup_lora_origin",
            return_value=match,
        ), patch(
            "imagegen_plugins.image_gen_persistence.update_lora_entry_metadata",
            side_effect=fake_update,
        ):
            enrich_lora_origin_metadata("user_test_preserve")

        self.assertEqual(captured.get("trigger_word"), "user trigger")
        self.assertEqual(captured.get("comment"), "user note")
        self.assertEqual(captured.get("source_path"), "/Users/me/Downloads/x.safetensors")
        self.assertEqual(captured.get("safetensors_origin"), "https://example.com/file")
        self.assertEqual(captured.get("web_page_url"), "https://example.com/page")
        self.assertIs(captured.get("reference_prompt"), _UNSET)


if __name__ == "__main__":
    unittest.main()