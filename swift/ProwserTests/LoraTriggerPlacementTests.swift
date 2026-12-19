import XCTest
@testable import Prowser

final class LoraTriggerPlacementTests: XCTestCase {
    private var config: AppConfig?

    override func tearDown() {
        MainActor.assumeIsolated {
            config = nil
            LoraTriggerPlacement.bind(config: nil)
        }
        super.tearDown()
    }

    @MainActor
    func testDefaultPlacesMissingTriggersBeforeUserPrompt() {
        bind(position: .before)
        let formatted = format(prompt: "a portrait", triggers: ["ohwx"])
        XCTAssertEqual(formatted, "ohwx\na portrait")
    }

    @MainActor
    func testAfterPlacesMissingTriggersBelowUserPrompt() {
        bind(position: .after)
        let formatted = format(prompt: "a portrait", triggers: ["ohwx"])
        XCTAssertEqual(formatted, "a portrait\nohwx")
    }

    @MainActor
    func testLegacyBoolAfterMigratesFromConfig() {
        let config = ProwserTestSupport.ephemeralAppConfig()
        config.setValue(false, forKey: "imagegen_lora_trigger_before_user_prompt")
        config.setValue(true, forKey: "imagegen_lora_trigger_after_user_prompt")
        self.config = config
        LoraTriggerPlacement.bind(config: config)
        XCTAssertEqual(LoraTriggerPlacement.from(config: config).position, .after)
    }

    @MainActor
    func testApplyForRunUsesPlacementWhenSendingPrompt() {
        bind(position: .after)
        var values = jobValues(prompt: "a portrait", triggers: ["ohwx"])
        ImageGenLoraTriggerPromptGuard.applyForRun(&values)
        XCTAssertEqual(values["prompt"] as? String, "a portrait\nohwx")
    }

    @MainActor
    func testJobCardPromptShowsTriggerAfterUserPrompt() {
        bind(position: .after)
        let result = QueueJobStatusBuilder.build(
            pluginID: "flux_sldr_nsfw_v2_lora",
            function: "create",
            values: jobValues(prompt: "a portrait", triggers: ["ohwx"]),
            copiesTotal: 1
        )
        let prompt = promptValue(result.statusView)
        XCTAssertTrue(prompt?.hasPrefix("a portrait") == true, prompt ?? "")
        XCTAssertTrue(prompt?.contains("ohwx") == true, prompt ?? "")
    }

    @MainActor
    func testJobCardPromptShowsTriggerBeforeUserPrompt() {
        bind(position: .before)
        let result = QueueJobStatusBuilder.build(
            pluginID: "flux_sldr_nsfw_v2_lora",
            function: "create",
            values: jobValues(prompt: "a portrait", triggers: ["ohwx"]),
            copiesTotal: 1
        )
        let prompt = promptValue(result.statusView)
        XCTAssertTrue(prompt?.hasPrefix("ohwx") == true, prompt ?? "")
    }

    @MainActor
    private func bind(position: LoraTriggerPlacement.Position) {
        let config = ProwserTestSupport.ephemeralAppConfig()
        let value = position == .after ? LoraTriggerPlacement.afterValue : LoraTriggerPlacement.beforeValue
        config.setValue(value, forKey: LoraTriggerPlacement.settingsKey)
        self.config = config
        LoraTriggerPlacement.bind(config: config)
    }

    @MainActor
    private func format(prompt: String, triggers: [String]) -> String {
        ImageGenLoraTriggerPromptGuard.augmentPromptWithMissingLoraTriggers(
            prompt: prompt,
            values: jobValues(prompt: prompt, triggers: triggers)
        )
    }

    @MainActor
    private func jobValues(prompt: String, triggers: [String]) -> [String: Any] {
        [
            "prompt": prompt,
            ImageGenJobValuesSnapshot.snapshottedKey: true,
            LoRAJobSnapshot.loraTriggerWordsKey: triggers,
        ]
    }

    @MainActor
    private func promptValue(_ view: QueueJobStatusView) -> String? {
        for row in view.rows {
            if case .prompt(_, let value) = row { return value }
        }
        return nil
    }
}