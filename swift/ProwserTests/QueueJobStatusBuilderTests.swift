import XCTest
import AppKit
@testable import Prowser

final class QueueJobStatusBuilderTests: XCTestCase {
    @MainActor
    func testFluxDevPluginJobCardShowsDevModel() {
        let result = QueueJobStatusBuilder.build(
            pluginID: "flux_sldr_nsfw_v2_lora",
            function: "create",
            values: [
                "prompt": "test",
                "width": 1024,
                "height": 1024,
                "steps": 20,
                "hf_model_id": LoRAHFModelIDs.flux1Dev,
            ],
            copiesTotal: 1
        )
        let fp = result.statusView.fingerprint()
        XCTAssertTrue(fp.contains("lv:Model:"))
        XCTAssertTrue(fp.contains("FLUX.1 dev") || fp.contains("FLUX.1 Dev"), fp)
        XCTAssertFalse(fp.contains("Schnell"), fp)
    }

    @MainActor
    func testStaleHFModelIDInValuesShowsPluginModelOnJobCard() {
        let result = QueueJobStatusBuilder.build(
            pluginID: "flux_sldr_nsfw_v2_lora",
            function: "create",
            values: [
                "prompt": "test",
                "width": 1024,
                "height": 1024,
                "steps": 20,
                "hf_model_id": "black-forest-labs/FLUX.1-schnell",
            ],
            copiesTotal: 1
        )
        let fp = result.statusView.fingerprint()
        XCTAssertTrue(fp.contains("FLUX.1 dev") || fp.contains("FLUX.1 Dev"), fp)
        XCTAssertFalse(fp.contains("Schnell"), fp)
    }

    @MainActor
    func testContinuousSeriesCopiesLineShowsContinuous() {
        let result = QueueJobStatusBuilder.build(
            pluginID: "realistic_vision_v4_sd15",
            function: "create",
            values: ["prompt": "test", "width": 512, "height": 512, "steps": 20],
            copiesTotal: JobStepQueue.seriesContinuousCopies
        )
        let fp = result.statusView.fingerprint()
        XCTAssertTrue(fp.contains("lv:Copies:"))
        XCTAssertTrue(fp.contains("Continuous"))
        XCTAssertFalse(fp.contains("51 images"))
    }

    @MainActor
    func testRealisticVisionShowsModelSizeSteps() {
        let result = QueueJobStatusBuilder.build(
            pluginID: "realistic_vision_v4_sd15",
            function: "create",
            values: [
                "prompt": "test",
                "width": 512,
                "height": 512,
                "steps": 20,
            ],
            copiesTotal: 1
        )
        let fp = result.statusView.fingerprint()
        XCTAssertTrue(fp.contains("lv:Model:"))
        XCTAssertTrue(fp.contains("Realistic"))
        XCTAssertTrue(fp.contains("512 x 512"))
        XCTAssertTrue(fp.contains("20"))
        XCTAssertTrue(fp.contains("prompt:Prompt:"))
        XCTAssertTrue(fp.contains(":test"))
    }

    @MainActor
    func testQueuedFluxAIJobShowsGenerationParamsNotStageRow() {
        let result = QueueJobStatusBuilder.build(
            pluginID: "flux_schnell_mflux",
            function: "create",
            values: [
                "prompt": "bicycle ride",
                "width": 512,
                "height": 512,
                "steps": 8,
                JobStepQueue.fluxPromptAIJobKey: ["user_prompt": "refine me"],
            ],
            copiesTotal: 1,
            withAI: true
        )
        let fp = result.statusView.fingerprint()
        XCTAssertTrue(fp.contains("+AI"))
        XCTAssertTrue(fp.contains("lv:Model:"))
        XCTAssertFalse(fp.contains("lv:Stage:"))
    }

    @MainActor
    func testTextRefinementSuffixAndAITitleOnCopiesLine() {
        let result = QueueJobStatusBuilder.build(
            pluginID: "flux_schnell_mflux",
            function: "create",
            values: [
                "prompt": "series prompt",
                "width": 512,
                "height": 512,
                "steps": 8,
                "series_prompt_refinement": true,
            ],
            copiesTotal: 3,
            withAI: true
        )
        let fp = result.statusView.fingerprint()
        XCTAssertTrue(fp.contains("+AI"), fp)
        XCTAssertTrue(fp.contains("Text Refinement"), fp)
        XCTAssertTrue(fp.contains("3 images"), fp)
    }

    @MainActor
    func testActiveAIStageShowsStageRow() {
        let result = QueueJobStatusBuilder.build(
            pluginID: "flux_schnell_mflux",
            function: "create",
            values: [
                "prompt": "bicycle ride",
                JobStepQueue.fluxPromptAIJobKey: ["user_prompt": "refine me"],
            ],
            copiesTotal: 1,
            running: true,
            aiStageActive: true,
            step: 1,
            stepTotal: 8
        )
        let fp = result.statusView.fingerprint()
        XCTAssertTrue(fp.contains("lv:Stage:"))
        XCTAssertTrue(fp.contains("AI prompt refinement"))
    }

    @MainActor
    func testUnavailablePlugin() {
        let result = QueueJobStatusBuilder.build(
            pluginID: "unknown_plugin",
            function: "create",
            values: ["prompt": "x"],
            copiesTotal: 2,
            pluginUnavailable: true
        )
        XCTAssertTrue(result.statusView.rows.contains(where: {
            if case .unavailable(let heading, _, _) = $0 {
                return heading.contains("unknown_plugin")
            }
            return false
        }))
    }

    @MainActor
    func testMultiLoraJobCardUsesSeparateRowsNotPlusJoin() {
        let result = QueueJobStatusBuilder.build(
            pluginID: "realistic_vision_v4_sd15",
            function: "create",
            values: [
                "prompt": "test",
                "width": 512,
                "height": 512,
                "steps": 20,
            ],
            copiesTotal: 1,
            loraLabel: "First [1] + Second [0.5]"
        )
        let fp = result.statusView.fingerprint()
        XCTAssertTrue(fp.contains("lv:LoRA::First [1]"), fp)
        XCTAssertTrue(fp.contains("lv::Second [0.5]"), fp)
        XCTAssertFalse(fp.contains(" + "), fp)
    }

    @MainActor
    func testKleinEditJobCardSizeMatchesSourceNotSliderDefaults() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("queue-status-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let imagePath = tempDir.appendingPathComponent("source.png").path
        let image = NSImage(size: NSSize(width: 1024, height: 768))
        image.lockFocus()
        NSColor.red.setFill()
        NSRect(x: 0, y: 0, width: 1024, height: 768).fill()
        image.unlockFocus()
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else {
            XCTFail("Could not encode test PNG")
            return
        }
        try png.write(to: URL(fileURLWithPath: imagePath))

        let result = QueueJobStatusBuilder.build(
            pluginID: "flux_klein_4b_edit",
            function: "edit",
            values: [
                "prompt": "edit test",
                "width": 512,
                "height": 512,
                "use_custom_size": false,
                "source_image_paths": [imagePath],
            ],
            copiesTotal: 1
        )
        let fp = result.statusView.fingerprint()
        XCTAssertTrue(fp.contains("1024 x 768"), "Expected fitted source size, got: \(fp)")
        XCTAssertFalse(fp.contains("512 x 512"))
    }
}
