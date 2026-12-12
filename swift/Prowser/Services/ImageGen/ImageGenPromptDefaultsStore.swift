import Foundation

/// Persisted reset templates for image-generation and caption prompt fields (Preferences → Prompt Defaults).
@MainActor
enum ImageGenPromptDefaultsStore {
    enum WorkflowFunction: String, CaseIterable {
        case create
        case edit
        case expand
        case infill
    }

    enum FieldKind {
        case imagePrompt
        case negativePrompt
        case systemPrompt
    }

    /// Shared factory default for flux system-prompt reset (all image-gen workflows).
    static let imageGenerationSystemPromptFactoryDefault =
        "* Respond with a 90 word image prompt (a description of a scene).\n\n" +
        "* No commentary, no conversation.\n\n" +
        "* If image provided, base your response on the image.\n\n" +
        "* Retain all details you receive from the user. Answer in documentary prose."

    static func configKey(function: WorkflowFunction, kind: FieldKind) -> String {
        switch kind {
        case .imagePrompt:
            return "prompt_defaults_\(function.rawValue)_image_prompt"
        case .negativePrompt:
            return "prompt_defaults_\(function.rawValue)_negative_prompt"
        case .systemPrompt:
            return "prompt_defaults_\(function.rawValue)_system_prompt"
        }
    }

    static let captionSystemPromptTemplateKey = "prompt_defaults_caption_system_prompt"

    static func factoryDefault(function: WorkflowFunction, kind: FieldKind) -> String {
        switch kind {
        case .imagePrompt, .negativePrompt:
            return ""
        case .systemPrompt:
            return imageGenerationSystemPromptFactoryDefault
        }
    }

    static func factoryCaptionSystemPromptDefault() -> String {
        LmStudioCaptionService.captionFactoryDefaults().systemPrompt
    }

    static func resetText(
        function: WorkflowFunction,
        kind: FieldKind,
        config: AppConfig
    ) -> String {
        let key = configKey(function: function, kind: kind)
        return config.string(forKey: key, default: factoryDefault(function: function, kind: kind))
    }

    static func resetText(function: String, kind: FieldKind, config: AppConfig) -> String {
        let workflow = WorkflowFunction(rawValue: function) ?? .create
        return resetText(function: workflow, kind: kind, config: config)
    }

    static func imagePromptReset(function: String, config: AppConfig) -> String {
        resetText(function: function, kind: .imagePrompt, config: config)
    }

    static func negativePromptReset(config: AppConfig) -> String {
        resetText(function: .create, kind: .negativePrompt, config: config)
    }

    static func systemPromptReset(function: String, config: AppConfig) -> String {
        resetText(function: function, kind: .systemPrompt, config: config)
    }

    static func captionSystemReset(config: AppConfig) -> String {
        config.string(
            forKey: captionSystemPromptTemplateKey,
            default: factoryCaptionSystemPromptDefault()
        )
    }
}