import Foundation

/// LM Studio flux-prompt tasks (port of `ModelTasksController.start_flux_prompt_job`).
/// Abstraction for LM Studio flux streams (production service or test doubles).
@MainActor
protocol FluxPromptStreamClient: AnyObject {
    func probe(config: AppConfig) async -> Bool
    func cancel()
    func streamRefinement(
        systemPrompt: String,
        userPrompt: String,
        imagePaths: [String],
        config: AppConfig,
        onChunk: @escaping @MainActor (String) -> Void,
        onFinished: @escaping @MainActor (Result<String, Error>) -> Void
    )
    func streamJobRefinement(
        systemPrompt: String,
        userPrompt: String,
        imagePaths: [String],
        config: AppConfig,
        onRejectionRestarted: @escaping @MainActor () -> Void,
        onChunk: @escaping @MainActor (String) -> Void,
        onFinished: @escaping @MainActor (Result<String, Error>) -> Void
    )
}

extension FluxPromptLMStudioService: FluxPromptStreamClient {}

@MainActor
final class FluxPromptModelTasks {
    private let streaming: FluxPromptStreamClient
    private weak var config: AppConfig?

    init(streaming: FluxPromptStreamClient) {
        self.streaming = streaming
    }

    convenience init() {
        self.init(streaming: FluxPromptLMStudioService())
    }

    private(set) var isReady = false
    private(set) var isBusy = false
    private(set) var activeJobID = ""
    private(set) var activeKind = ""
    private(set) var lastError = ""

    var isAvailable: Bool { isReady }

    var onFluxPromptChunk: ((String) -> Void)?
    var onFluxPromptReady: ((String) -> Void)?
    var onJobFinished: ((String, Bool, String) -> Void)?
    /// Fired when a forbidden LM Studio phrase triggered a job-AI stream restart (reset progress strip).
    var onFluxPromptRejectionRestarted: (() -> Void)?

    func bind(config: AppConfig) {
        self.config = config
    }

    func markAvailable(_ available: Bool) {
        isReady = available
    }

    func probe(config: AppConfig) async {
        bind(config: config)
        isReady = await streaming.probe(config: config)
    }

    func cancel() {
        guard isBusy else { return }
        streaming.cancel()
        let kind = activeKind
        let jobID = activeJobID
        finishJob(kind: kind, jobID: jobID, success: false, error: "Cancelled")
    }

    func shutdown() {
        cancel()
        isReady = false
    }

    @discardableResult
    func startFluxPrompt(
        prompt: String,
        systemPrompt: String? = nil,
        imagePaths: [String] = [],
        taskKind: String = "create"
    ) throws -> String {
        guard let config else { throw BridgeError.pythonUnavailable }
        guard isReady else { throw BridgeError.pythonUnavailable }
        guard !isBusy else { throw BridgeError.busy }

        let paths = FluxPromptJob.normalizedExistingImagePaths(imagePaths)
        let withImage = !paths.isEmpty
        let normalizedPrompt = ImageGenPromptSentenceCase.normalized(prompt)
        let userText = FluxPromptMessages.userMessage(userPrompt: normalizedPrompt, withImage: withImage)
        let system = FluxPromptMessages.resolvedSystemPrompt(
            taskKind: taskKind,
            config: config,
            override: systemPrompt,
            withImage: withImage,
            imageCount: paths.count
        )

        let jobID = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        activeJobID = jobID
        activeKind = "flux_prompt"
        isBusy = true
        lastError = ""

        streaming.streamRefinement(
            systemPrompt: system,
            userPrompt: userText,
            imagePaths: paths,
            config: config,
            onChunk: { [weak self] chunk in
                guard let self, self.activeJobID == jobID else { return }
                self.onFluxPromptChunk?(chunk)
            },
            onFinished: { [weak self] result in
                guard let self else { return }
                switch result {
                case .success(let text):
                    guard self.activeJobID == jobID else { return }
                    self.onFluxPromptReady?(text)
                    self.finishJob(kind: "flux_prompt", jobID: jobID, success: true, error: "")
                case .failure(let error):
                    let message = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
                    if message == "Cancelled" {
                        self.finishJob(kind: "flux_prompt", jobID: jobID, success: false, error: "Cancelled")
                    } else {
                        guard self.activeJobID == jobID else { return }
                        self.lastError = message
                        self.finishJob(kind: "flux_prompt", jobID: jobID, success: false, error: message)
                    }
                }
            }
        )
        return jobID
    }

    /// Job AI stage: explicit system/user from ``flux_prompt_ai_job`` metadata.
    @discardableResult
    func startFluxPromptJob(
        systemPrompt: String,
        userPrompt: String,
        imagePaths: [String]
    ) throws -> String {
        guard let config else { throw BridgeError.pythonUnavailable }
        guard isReady else { throw BridgeError.pythonUnavailable }
        guard !isBusy else { throw BridgeError.busy }

        let paths = FluxPromptJob.normalizedExistingImagePaths(imagePaths)
        let withImage = !paths.isEmpty
        let normalizedUser = ImageGenPromptSentenceCase.normalized(userPrompt)
        let userText = FluxPromptMessages.userMessage(userPrompt: normalizedUser, withImage: withImage)
        var system = systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if system.isEmpty {
            system = FluxPromptMessages.resolvedSystemPrompt(
                taskKind: "create",
                config: config,
                override: nil,
                withImage: withImage,
                imageCount: paths.count
            )
        }

        let jobID = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        activeJobID = jobID
        activeKind = "flux_prompt"
        isBusy = true
        lastError = ""

        streaming.streamJobRefinement(
            systemPrompt: system,
            userPrompt: userText,
            imagePaths: paths,
            config: config,
            onRejectionRestarted: { [weak self] in
                guard let self, self.activeJobID == jobID else { return }
                self.onFluxPromptRejectionRestarted?()
            },
            onChunk: { [weak self] chunk in
                guard let self, self.activeJobID == jobID else { return }
                self.onFluxPromptChunk?(chunk)
            },
            onFinished: { [weak self] result in
                guard let self else { return }
                switch result {
                case .success(let text):
                    guard self.activeJobID == jobID else { return }
                    self.onFluxPromptReady?(text)
                    self.finishJob(kind: "flux_prompt", jobID: jobID, success: true, error: "")
                case .failure(let error):
                    let message = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
                    if message == "Cancelled" {
                        self.finishJob(kind: "flux_prompt", jobID: jobID, success: false, error: "Cancelled")
                    } else {
                        guard self.activeJobID == jobID else { return }
                        self.lastError = message
                        self.finishJob(kind: "flux_prompt", jobID: jobID, success: false, error: message)
                    }
                }
            }
        )
        return jobID
    }

    private func finishJob(kind: String, jobID: String, success: Bool, error: String) {
        guard jobID == activeJobID else { return }
        isBusy = false
        activeKind = ""
        activeJobID = ""
        onJobFinished?(kind, success, error)
    }
}
