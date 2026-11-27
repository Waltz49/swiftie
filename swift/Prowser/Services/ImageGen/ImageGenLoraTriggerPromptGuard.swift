import Foundation

/// Where auto-added LoRA trigger words sit relative to the user prompt.
/// Settings → Image Generation → Prompt Modification.
struct LoraTriggerPlacement: Equatable, Sendable {
    enum Position: String, Sendable {
        case before
        case after
    }

    var position: Position

    static let settingsKey = "imagegen_lora_trigger_placement"
    static let beforeValue = Position.before.rawValue
    static let afterValue = Position.after.rawValue

    /// Historical behavior: triggers above the user prompt.
    static let `default` = LoraTriggerPlacement(position: .before)

    var beforeUserPrompt: Bool { position == .before }
    var afterUserPrompt: Bool { position == .after }
    var insertsTriggers: Bool { true }

    var fingerprintToken: String { position.rawValue }

    @MainActor
    static func from(config: AppConfig) -> LoraTriggerPlacement {
        let stored = config.string(forKey: settingsKey, default: beforeValue)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if stored == afterValue {
            return LoraTriggerPlacement(position: .after)
        }
        return .default
    }

    @MainActor private static weak var boundConfig: AppConfig?

    /// Same ``AppConfig`` instance the settings window writes. Read at format time.
    @MainActor
    static func bind(config: AppConfig?) {
        boundConfig = config
    }

    static func current() -> LoraTriggerPlacement {
        guard Thread.isMainThread else { return .default }
        return MainActor.assumeIsolated {
            guard let config = boundConfig else { return .default }
            return from(config: config)
        }
    }
}

/// Port of ``lora_trigger_prompt_guard`` for snapshotted Swift worker payloads.
enum ImageGenLoraTriggerPromptGuard {
    static func applyForRun(_ values: inout [String: Any]) {
        let prompt = (values["prompt"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        values["prompt"] = augmentPromptWithMissingLoraTriggers(prompt: prompt, values: values)
    }

    static func augmentPromptWithMissingLoraTriggers(
        prompt: String,
        values: [String: Any]
    ) -> String {
        let promptS = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let missing = missingLoraTriggerWords(prompt: promptS, values: values)
        if missing.isEmpty {
            return promptS
        }
        return formatPromptWithTriggers(
            promptS,
            triggerBlock: missing.joined(separator: "\n"),
            placement: LoraTriggerPlacement.current()
        )
    }

    private static func missingLoraTriggerWords(prompt: String, values: [String: Any]) -> [String] {
        let triggers = knownTriggerWords(values: values)
        var missing: [String] = []
        var seen = Set<String>()
        for trigger in triggers {
            let key = trigger.lowercased()
            if seen.contains(key) { continue }
            seen.insert(key)
            if !promptContainsLoraTrigger(prompt: prompt, trigger: trigger) {
                missing.append(trigger)
            }
        }
        return missing
    }

    private static func knownTriggerWords(values: [String: Any]) -> [String] {
        if values["_job_values_snapshotted"] as? Bool == true,
           let snap = values["mflux_lora_trigger_words"] as? [Any] {
            return snap.compactMap { item in
                let text = String(describing: item).trimmingCharacters(in: .whitespacesAndNewlines)
                return text.isEmpty ? nil : text
            }
        }
        return []
    }

    private static func promptContainsLoraTrigger(prompt: String, trigger: String) -> Bool {
        let promptS = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let triggerS = trigger.trimmingCharacters(in: .whitespacesAndNewlines)
        if triggerS.isEmpty { return true }
        if promptS.isEmpty { return false }
        if triggerS.contains(" ") {
            return promptS.range(of: triggerS, options: .caseInsensitive) != nil
        }
        let pattern = "(?<!\\w)" + NSRegularExpression.escapedPattern(for: triggerS) + "(?!\\w)"
        return promptS.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func formatPromptWithTriggers(
        _ promptS: String,
        triggerBlock: String,
        placement: LoraTriggerPlacement
    ) -> String {
        let block = triggerBlock.trimmingCharacters(in: .whitespacesAndNewlines)
        if block.isEmpty { return promptS }
        if promptS.isEmpty { return block }
        switch placement.position {
        case .before:
            return "\(block)\n\(promptS)"
        case .after:
            return "\(promptS)\n\(block)"
        }
    }
}
