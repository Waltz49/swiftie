import XCTest
@testable import Prowser

final class ImageGenPromptTextEncodingTests: XCTestCase {
    func testUTF8RoundTripPreservesEmojiAndCJK() {
        let samples = [
            "Hello 🌍",
            "日本語プロンプト",
            "café — naïve",
            "👨‍👩‍👧‍👦 family",
        ]
        for sample in samples {
            XCTAssertTrue(ImageGenPromptTextEncoding.preservesUTF8RoundTrip(sample))
            guard let data = ImageGenPromptTextEncoding.utf8Data(from: sample) else {
                XCTFail("utf8 encode failed: \(sample)")
                continue
            }
            XCTAssertEqual(ImageGenPromptTextEncoding.stringFromUTF8(data), sample)
        }
    }

    func testSuffixAfterPrefixUsesUnicodeScalarsNotBytes() {
        let prefix = "Hi 🌍"
        let full = "Hi 🌍 — more"
        XCTAssertEqual(ImageGenPromptTextEncoding.suffix(afterPrefix: prefix, in: full), " — more")
    }

    func testUTF16LengthMatchesNSStringForEmoji() {
        let text = "a🌍b"
        XCTAssertEqual(ImageGenPromptTextEncoding.utf16Length(of: text), (text as NSString).length)
        XCTAssertEqual(ImageGenPromptTextEncoding.utf16Length(of: text), 4)
    }

    func testJobQueueJSONRoundTripPreservesQuotesInPrompt() throws {
        let prompt = #"She said "hello" and 'bye'"#
        let values: [String: Any] = ["prompt": prompt, "seed": 42]
        let job = ImageGenQueuedJob(
            pluginID: "flux_schnell_play",
            function: "create",
            values: values,
            fullPrompt: prompt
        )
        let doc = job.document
        let data = try JSONSerialization.data(withJSONObject: doc, options: [])
        let loaded = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let restored = ImageGenQueuedJob(document: loaded ?? [:])
        XCTAssertEqual(restored.values["prompt"] as? String, prompt)
        XCTAssertEqual(
            ImageGenDialogPromptPersistence.primeEditorPrompt(
                jobValues: restored.values,
                fullPrompt: restored.fullPrompt
            ),
            prompt
        )
    }

    func testRestoreLoremPlaceholdersForDialog() {
        let input = "Start {{lorem ipsum \"quote\"}} end"
        let out = AIPromptExitService.restoreLoremPlaceholdersForDialog(input)
        XCTAssertEqual(out, "Start [L] end")
        XCTAssertEqual(AIPromptExitService.restoreLoremPlaceholdersForDialog(#"say "hi""#), #"say "hi""#)
    }

    func testJobCardHoverOriginalPrefersRowFullPrompt() {
        let values: [String: Any] = ["prompt": "from values"]
        XCTAssertEqual(
            JobCardHoverFullPrompt.original(rowFullPrompt: "from row", jobValues: values),
            "from row"
        )
    }

    func testJobCardHoverOriginalFallsBackToEffectiveTooltip() {
        let values: [String: Any] = ["prompt": "queued user text"]
        XCTAssertEqual(JobCardHoverFullPrompt.original(rowFullPrompt: "", jobValues: values), "queued user text")
    }

    func testJobCardHoverActiveWorkerPromptMatchesProgressStripOrder() {
        XCTAssertEqual(
            JobCardHoverFullPrompt.activeWorkerPrompt(
                workerPrompt: "worker",
                refinedPrompt: "refined",
                valuesPrompt: "values",
                displayFullPrompt: "display"
            ),
            "worker"
        )
        XCTAssertEqual(
            JobCardHoverFullPrompt.activeWorkerPrompt(
                workerPrompt: "",
                refinedPrompt: "refined",
                valuesPrompt: "values",
                displayFullPrompt: "display"
            ),
            "refined"
        )
        XCTAssertEqual(
            JobCardHoverFullPrompt.activeWorkerPrompt(
                workerPrompt: "",
                refinedPrompt: "",
                valuesPrompt: "values",
                displayFullPrompt: "display"
            ),
            "values"
        )
    }

    @MainActor
    func testJobCardHoverPromptModeParsing() {
        let config = ProwserTestSupport.ephemeralAppConfig()
        XCTAssertEqual(JobCardHoverPromptMode.from(config: config), .original)
        config.setValue(JobCardHoverPromptMode.modifiedValue, forKey: JobCardHoverPromptMode.settingsKey)
        XCTAssertEqual(JobCardHoverPromptMode.from(config: config), .modified)
    }

    func testEffectiveJobTooltipShowsLoremPlaceholderNotExpandedBlocks() {
        let values: [String: Any] = [
            "prompt": "prefix {{old lorem block}} suffix",
        ]
        let tooltip = FluxPromptJobValues.effectiveJobPromptForTooltip(values)
        XCTAssertTrue(tooltip.contains("[L]"))
        XCTAssertFalse(tooltip.contains("{{old lorem"))
    }

    func testValuesForDialogSaveKeepsRawPromptNotExited() {
        let submit: [String: Any] = [
            "prompt": "arm binder {{lorem ipsum}}",
            "negative_prompt": "blur",
            "seed": 7,
        ]
        let saved = ImageGenDialogPromptPersistence.valuesForDialogSave(
            submitValues: submit,
            dialogPrompt: "arm binder [L]",
            negativePrompt: "blur"
        )
        XCTAssertEqual(saved["prompt"] as? String, "arm binder [L]")
        XCTAssertEqual(saved["negative_prompt"] as? String, "blur")
        XCTAssertEqual(saved["seed"] as? Int, 7)
    }

    func testFormattedExifPromptWithDoubleBracesIsNotMfluxJSON() {
        let body = "arm binder {{lorem ipsum}}"
        let comment = ImageGenExifCommentFormatting.formatImageExifPrompt(
            modelName: "Test Model",
            promptText: body,
            seed: 1
        )
        XCTAssertNil(ImageGenExifCommentFormatting.parseMfluxMetadataJSON(comment))
        let data = ExifCommentData(text: comment)
        XCTAssertEqual(data.prompt, body)
        XCTAssertEqual(ImageGenExifCommentFormatting.extractedPromptText(from: comment), body)
        XCTAssertTrue(ExifCommentData.hasImageModelSection(comment))
    }

    func testBrowseOverlayGenerationLinesUseProwserCommentValues() {
        let comment = ImageGenExifCommentFormatting.formatImageExifPrompt(
            modelName: "FLUX.1 Schnell",
            promptText: "cat",
            elapsedSeconds: 65,
            seed: 42,
            steps: 9,
            quantization: 4
        )
        XCTAssertEqual(
            ExifCommentData(text: comment).browseOverlayGenerationLines,
            ["", "FLUX.1 Schnell", "S: 9 Q: 4", "", "Seed: 42", "1:05"]
        )
    }

    func testBrowseOverlayGenerationLinesOmitMissingValuesAndPlainComments() {
        let comment = ImageGenExifCommentFormatting.formatImageExifPrompt(
            modelName: "Test Model",
            promptText: "cat",
            steps: 7
        )
        XCTAssertEqual(
            ExifCommentData(text: comment).browseOverlayGenerationLines,
            ["", "Test Model", "S: 7"]
        )
        XCTAssertTrue(ExifCommentData(text: "ordinary user comment").browseOverlayGenerationLines.isEmpty)
    }

    func testBrowseOverlayGenerationLinesParseMfluxJSON() {
        let comment = """
        {"prompt":"cat","model":"black-forest-labs/FLUX.1-schnell","seed":12,"steps":4,"quantize":8,"generation_time_seconds":5.2}
        """
        XCTAssertEqual(
            ExifCommentData(text: comment).browseOverlayGenerationLines,
            ["", "FLUX.1 Schnell", "S: 4 Q: 8", "", "Seed: 12", "5"]
        )
    }

    func testRepairUTF8BytesMisinterpretedAsLatin1() {
        let once = String(data: Data([0x50, 0x61, 0x6e, 0x65, 0x6c, 0xc3, 0xb0, 0xc2, 0x9f, 0xc2, 0x9a, 0xc2, 0xab]), encoding: .utf8)!
        XCTAssertEqual(ImageGenPromptTextEncoding.repairUTF8BytesMisinterpretedAsLatin1(once), "Panel🚫")
        XCTAssertEqual(ImageGenPromptTextEncoding.repairUTF8BytesMisinterpretedAsLatin1("Panel🚫"), "Panel🚫")
    }

    func testPrimeEditorPromptRepairsStoredMojibake() {
        let once = String(data: Data([0x50, 0x61, 0x6e, 0x65, 0x6c, 0xc3, 0xb0, 0xc2, 0x9f, 0xc2, 0x9a, 0xc2, 0xab]), encoding: .utf8)!
        let primed = ImageGenDialogPromptPersistence.primeEditorPrompt(
            jobValues: ["prompt": once],
            fullPrompt: ""
        )
        XCTAssertEqual(primed, "Panel🚫")
    }

    func testSentenceCasePreservesCJKContent() {
        let input = "  日本語の説明  "
        let out = ImageGenPromptSentenceCase.normalized(input)
        XCTAssertTrue(out.contains("日本語"))
        XCTAssertTrue(ImageGenPromptTextEncoding.preservesUTF8RoundTrip(out))
    }

    func testJobGenerationTooltipIncludesQuantAfterSize() {
        guard let plugin = ImageGenPluginCatalog.plugin(pluginID: "flux_schnell_mflux") else {
            XCTFail("missing flux_schnell_mflux plugin")
            return
        }
        let values: [String: Any] = [
            "width": 512,
            "height": 768,
            "steps": 20,
            "mflux_quantize": 4,
            "prompt": "a cat",
        ]
        let tip = JobGenerationTooltipText.make(
            plugin: plugin,
            values: values,
            fullPrompt: "a cat",
            displayedPrompt: "a cat"
        )
        XCTAssertTrue(tip.contains("512x768"))
        XCTAssertTrue(tip.contains("Steps:20"), "steps before quant in header: \(tip)")
        XCTAssertTrue(tip.contains("Q:4"), "quant should follow steps in header: \(tip)")
        XCTAssertFalse(tip.contains("a cat"), "prompt hidden when it matches card display")
    }

    func testJobGenerationTooltipResolvesUserLoraDisplayNameFromCatalog() {
        guard let plugin = ImageGenPluginCatalog.plugin(pluginID: "flux_klein_9b_kv_create") else {
            XCTFail("missing flux_klein_9b_kv_create plugin")
            return
        }
        let loraID = "user_tooltip_lora_test"
        let lc: [String: Any] = [
            LoRACatalogSettings.userEntriesKey: [
                loraID: [
                    "host_id": LoRAHostRegistry.flux2Klein,
                    "lora_id": loraID,
                    "display_name": "Friendly LoRA Name",
                    "repo_id": "",
                    "filename": "",
                    "scale": 1,
                    "best_guess": 1,
                    "local_path": "/tmp/\(loraID).safetensors",
                    "base_hf_model_id": LoRAHFModelIDs.flux2Klein9BKV,
                    "min_steps": 2,
                ],
            ],
        ]
        let values: [String: Any] = [
            "mflux_lora_stack": [loraID],
            "mflux_lora_scales": [0.8],
            "width": 512,
            "height": 512,
            "steps": 4,
            "prompt": "test",
        ]
        let tip = JobGenerationTooltipText.make(
            plugin: plugin,
            values: values,
            fullPrompt: "test",
            displayedPrompt: "test",
            loraCatalogLC: lc
        )
        XCTAssertTrue(tip.contains("Friendly LoRA Name [0.8]"), "tooltip should use catalog display name, got: \(tip)")
        XCTAssertFalse(tip.contains(loraID))
    }

    func testResolvedLoraStatusCombinedFromJobCardRows() {
        let view = QueueJobStatusView(rows: [
            .labelValue(label: "Model:", value: "FLUX"),
            .labelValue(label: "LoRA:", value: "First [1]"),
            .labelValue(label: "", value: "Second [0.5]"),
            .prompt(label: "Prompt:", value: "cat"),
        ])
        XCTAssertEqual(
            JobGenerationTooltipText.resolvedLoraStatusCombined(from: view),
            "First [1] + Second [0.5]"
        )
    }

    func testJobGenerationTooltipShowsTruncatedPromptOnly() {
        guard let plugin = ImageGenPluginCatalog.plugin(pluginID: "flux_schnell_mflux") else {
            XCTFail("missing flux_schnell_mflux plugin")
            return
        }
        let values: [String: Any] = [
            "width": 512,
            "height": 512,
            "steps": 12,
            "mflux_quantize": 8,
        ]
        let full = "long prompt text shown only in tooltip"
        let tip = JobGenerationTooltipText.make(
            plugin: plugin,
            values: values,
            fullPrompt: full,
            displayedPrompt: "long prompt…"
        )
        XCTAssertTrue(tip.contains(full))
        XCTAssertTrue(tip.contains("Steps:12"))
        XCTAssertTrue(tip.contains("Q:8"))
    }
}
