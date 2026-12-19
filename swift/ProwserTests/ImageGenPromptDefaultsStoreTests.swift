import XCTest
@testable import Prowser

final class ImageGenPromptDefaultsStoreTests: XCTestCase {
    @MainActor
    func testCreateImagePromptFactoryFromProfile() {
        XCTAssertTrue(
            ImageGenPromptDefaultsStore.factoryDefault(function: .create, kind: .imagePrompt)
                .contains("poodle")
        )
    }

    @MainActor
    func testCreateSystemPromptUsesDescriptiveProse() {
        let text = ImageGenPromptDefaultsStore.factoryDefault(function: .create, kind: .systemPrompt)
        XCTAssertTrue(text.contains("descriptive prose"))
        XCTAssertFalse(text.contains("documentary prose"))
    }

    @MainActor
    func testEditSystemPromptFactoryUsesDocumentaryProse() {
        let text = ImageGenPromptDefaultsStore.factoryDefault(function: .edit, kind: .systemPrompt)
        XCTAssertTrue(text.contains("documentary prose"))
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
    func testCaptionSystemFactoryUsesProfilePlaceholder() {
        XCTAssertTrue(
            ImageGenPromptDefaultsStore.factoryCaptionSystemPromptDefault()
                .contains("{caption_word_count}")
        )
    }

    @MainActor
    func testCaptionSystemResetReadsTemplateKey() {
        let config = ProwserTestSupport.ephemeralAppConfig()
        config.setValue("caption template", forKey: ImageGenPromptDefaultsStore.captionSystemPromptTemplateKey)
        XCTAssertEqual(ImageGenPromptDefaultsStore.captionSystemReset(config: config), "caption template")
    }
}