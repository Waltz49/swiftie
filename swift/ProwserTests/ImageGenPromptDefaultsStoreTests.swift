import XCTest
@testable import Prowser

final class ImageGenPromptDefaultsStoreTests: XCTestCase {
    @MainActor
    func testImagePromptFactoryDefaultIsBlank() {
        for function in ImageGenPromptDefaultsStore.WorkflowFunction.allCases {
            XCTAssertEqual(
                ImageGenPromptDefaultsStore.factoryDefault(function: function, kind: .imagePrompt),
                ""
            )
        }
    }

    @MainActor
    func testSystemPromptFactoryMatchesLegacyUnifiedDefault() {
        let expected = ImageGenPromptDefaultsStore.imageGenerationSystemPromptFactoryDefault
        XCTAssertTrue(expected.contains("90 word image prompt"))
        for function in ImageGenPromptDefaultsStore.WorkflowFunction.allCases {
            XCTAssertEqual(
                ImageGenPromptDefaultsStore.factoryDefault(function: function, kind: .systemPrompt),
                expected
            )
        }
    }

    @MainActor
    func testConfigOverrideRoundTrip() {
        let config = ProwserTestSupport.ephemeralAppConfig()
        let imageKey = ImageGenPromptDefaultsStore.configKey(function: .create, kind: .imagePrompt)
        let systemKey = ImageGenPromptDefaultsStore.configKey(function: .edit, kind: .systemPrompt)
        config.setValue("custom image", forKey: imageKey)
        config.setValue("custom system", forKey: systemKey)
        XCTAssertEqual(
            ImageGenPromptDefaultsStore.imagePromptReset(function: "create", config: config),
            "custom image"
        )
        XCTAssertEqual(
            ImageGenPromptDefaultsStore.systemPromptReset(function: "edit", config: config),
            "custom system"
        )
    }

    @MainActor
    func testCaptionSystemFactoryMatchesLmStudioDefaults() {
        XCTAssertEqual(
            ImageGenPromptDefaultsStore.factoryCaptionSystemPromptDefault(),
            LmStudioCaptionService.captionFactoryDefaults().systemPrompt
        )
    }

    @MainActor
    func testCaptionSystemResetReadsTemplateKey() {
        let config = ProwserTestSupport.ephemeralAppConfig()
        config.setValue("caption template", forKey: ImageGenPromptDefaultsStore.captionSystemPromptTemplateKey)
        XCTAssertEqual(ImageGenPromptDefaultsStore.captionSystemReset(config: config), "caption template")
    }
}