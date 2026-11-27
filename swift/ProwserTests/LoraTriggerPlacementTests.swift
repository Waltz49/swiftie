import XCTest
@testable import Prowser

@MainActor
final class LoraTriggerPlacementTests: XCTestCase {
    private var config: AppConfig?

    override func tearDown() {
        config = nil
        LoraTriggerPlacement.bind(config: nil)
        super.tearDown()
    }

    func testDefaultPlacesMissingTriggersBeforeUserPrompt() {
        bind(position: .before)
        let formatted = format(prompt: "a portrait", triggers: ["ohwx"])
        XCTAssertEqual(formatted, "ohwx\na portrait")
    }

    func testAfterPlacesMissingTriggersBelowUserPrompt() {
        bind(position: .after)
        let formatted = format(prompt: "a portrait", triggers: ["ohwx"])
        XCTAssertEqual(formatted, "a portrait\nohwx")
    }

    func testLegacyBoolAfterMigratesFromConfig() {
        let config = ProwserTestSupport.ephemeralAppConfig()
        config.setValue(false, forKey: "imagegen_lora_trigger_before_user_prompt")
        config.setValue(true, forKey: "imagegen_lora_trigger_after_user_prompt")
        self.config = config
        LoraTriggerPlacement.bind(config: config)
        XCTAssertEqual(LoraTriggerPlacement.from(config: config).position, .after)
    }

    func testApplyForRunUsesPlacementWhenSendingPrompt() {
        bind(position: .after)
        var values = jobValues(prompt: "a portrait", triggers: ["ohwx"])
        ImageGenLoraTriggerPromptGuard.applyForRun(&values)
        XCTAssertEqual(values["prompt"] as? String, "a portrait\nohwx")
    }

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

    private func bind(position: LoraTriggerPlacement.Position) {
        let config = ProwserTestSupport.ephemeralAppConfig()
        let value = position == .after ? LoraTriggerPlacement.afterValue : LoraTriggerPlacement.beforeValue
        config.setValue(value, forKey: LoraTriggerPlacement.settingsKey)
        self.config = config
        LoraTriggerPlacement.bind(config: config)
    }

    private func format(prompt: String, triggers: [String]) -> String {
        ImageGenLoraTriggerPromptGuard.augmentPromptWithMissingLoraTriggers(
            prompt: prompt,
            values: jobValues(prompt: prompt, triggers: triggers)
        )
    }

    private func jobValues(prompt: String, triggers: [String]) -> [String: Any] {
        [
            "prompt": prompt,
            ImageGenJobValuesSnapshot.snapshottedKey: true,
            LoRAJobSnapshot.loraTriggerWordsKey: triggers,
        ]
    }

    private func promptValue(_ view: QueueJobStatusView) -> String? {
        for row in view.rows {
            if case .prompt(_, let value) = row { return value }
        }
        return nil
    }
}