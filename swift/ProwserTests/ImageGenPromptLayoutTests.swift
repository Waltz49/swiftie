import XCTest
@testable import Prowser

final class ImageGenPromptLayoutTests: XCTestCase {
    func testClampedVisibleLinesRespectsMinAndMax() {
        XCTAssertEqual(
            ImageGenPromptLayout.clampedVisibleLines(contentLines: 1, minLines: 4, maxLines: 22),
            4
        )
        XCTAssertEqual(
            ImageGenPromptLayout.clampedVisibleLines(contentLines: 10, minLines: 4, maxLines: 22),
            10
        )
        XCTAssertEqual(
            ImageGenPromptLayout.clampedVisibleLines(contentLines: 30, minLines: 4, maxLines: 22),
            22
        )
    }

    func testHeightForLinesIncreasesWithLineCount() {
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        let h4 = ImageGenPromptLayout.heightForLines(4, font: font)
        let h8 = ImageGenPromptLayout.heightForLines(8, font: font)
        XCTAssertGreaterThan(h8, h4)
    }

    func testNegativePromptHiddenForZImageTurboEvenIfLayoutHadField() {
        let layoutWithNegative: [[String: Any]] = [
            [
                "type": "field",
                "spec": [
                    "key": "negative_prompt",
                    "kind": "text",
                    "label": "Negative prompt",
                ] as [String: Any],
            ],
        ]
        XCTAssertFalse(
            ImageGenFieldLayoutFilter.showsNegativePrompt(
                layout: layoutWithNegative,
                pipelineID: "mflux_z_image_turbo"
            )
        )
        XCTAssertTrue(
            ImageGenFieldLayoutFilter.showsNegativePrompt(
                layout: layoutWithNegative,
                pipelineID: "sd15_diffusers"
            )
        )
    }

    @MainActor
    func testZImageTurbo4BitCatalogLayoutOmitsNegativePrompt() {
        let plugin = ImageGenPluginCatalog.plugin(pluginID: "z_image_turbo_mflux_4bit")
        XCTAssertNotNil(plugin)
        let layout = ImageGenCatalogSnapshot.loadPlugins().first {
            ($0["plugin_id"] as? String) == "z_image_turbo_mflux_4bit"
        }?["field_layout"] as? [[String: Any]] ?? []
        XCTAssertFalse(
            ImageGenFieldLayoutFilter.showsNegativePrompt(
                layout: layout,
                pipelineID: plugin?.pipelineID ?? ""
            )
        )
    }
}
