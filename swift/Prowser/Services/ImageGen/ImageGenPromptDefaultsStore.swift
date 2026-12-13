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

    /// Factory default for flux system-prompt reset (edit / expand / infill when not overridden in settings).
    static let imageGenerationSystemPromptFactoryDefault =
        "* Respond with a 90 word image prompt (a description of a scene).\n\n" +
        "* No commentary, no conversation.\n\n" +
        "* If image provided, base your response on the image.\n\n" +
        "* Retain all details you receive from the user. Answer in documentary prose."

    private static let factoryCreateImagePrompt =
        "A picture of a poodle.\n" +
        "Slurping up a noodle.\n" +
        "Rendered as a doodle.\n" +
        "In a lined spiral notebook."

    private static let factoryCreateNegativePrompt =
        "Blurry, disfigured, bad anatomy, missing fingers."

    private static let factoryCreateSystemPrompt =
        "* Respond with a 90 word image prompt (a description of a scene).\n\n" +
        "* No commentary, no conversation.\n\n" +
        "* If image provided, base your response on the image.\n\n" +
        "* Retain all details you receive from the user. Answer in descriptive prose."

    private static let factoryEditImagePrompt =
        "Add poodles, noodles, doodles and depth."

    private static let factoryExpandImagePrompt =
        "Extend this image by continuing the existing theme and environment."

    private static let factoryInfillImagePrompt =
        "Infill while preserving the unmasked image."

    private static let factoryCaptionSystemPrompt =
        "Analyze the provided image thoroughly and write a highly detailed, visually rich, "
        + "{caption_word_count}-word caption."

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
        switch (function, kind) {
        case (.create, .imagePrompt):
            return factoryCreateImagePrompt
        case (.create, .negativePrompt):
            return factoryCreateNegativePrompt
        case (.create, .systemPrompt):
            return factoryCreateSystemPrompt
        case (.edit, .imagePrompt):
            return factoryEditImagePrompt
        case (.edit, .systemPrompt):
            return imageGenerationSystemPromptFactoryDefault
        case (.expand, .imagePrompt):
            return factoryExpandImagePrompt
        case (.expand, .systemPrompt):
            return imageGenerationSystemPromptFactoryDefault
        case (.infill, .imagePrompt):
            return factoryInfillImagePrompt
        case (.infill, .systemPrompt):
            return imageGenerationSystemPromptFactoryDefault
        case (_, .negativePrompt):
            return ""
        }
    }

    static func factoryCaptionSystemPromptDefault() -> String {
        factoryCaptionSystemPrompt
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