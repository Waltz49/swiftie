import Foundation

@MainActor
final class FluxPromptLMStudioService {
    private let caption = LmStudioCaptionService.shared
    private var activeTask: Task<Void, Never>?
    /// When a new stream starts, older async completions must not clear state or fire callbacks.
    private var streamSessionID: UUID?

    func probe(config: AppConfig) async -> Bool {
        await caption.probeServicesIfNeeded(config: config)
    }

    func cancel() {
        activeTask?.cancel()
        activeTask = nil
        streamSessionID = nil
    }

    func streamRefinement(
        systemPrompt: String,
        userPrompt: String,
        imagePaths: [String],
        config: AppConfig,
        onChunk: @escaping @MainActor (String) -> Void,
        onFinished: @escaping @MainActor (Result<String, Error>) -> Void
    ) {
        streamRefinement(
            systemPrompt: systemPrompt,
            userPrompt: userPrompt,
            imagePaths: imagePaths,
            config: config,
            rejectedPhraseRetry: false,
            onRejectionRestarted: nil,
            onChunk: onChunk,
            onFinished: onFinished
        )
    }

    /// Batch job AI: retry LM Studio stream up to 5 times when a forbidden phrase appears (port of chat rejection retry).
    func streamJobRefinement(
        systemPrompt: String,
        userPrompt: String,
        imagePaths: [String],
        config: AppConfig,
        onRejectionRestarted: @escaping @MainActor () -> Void,
        onChunk: @escaping @MainActor (String) -> Void,
        onFinished: @escaping @MainActor (Result<String, Error>) -> Void
    ) {
        streamRefinement(
            systemPrompt: systemPrompt,
            userPrompt: userPrompt,
            imagePaths: imagePaths,
            config: config,
            rejectedPhraseRetry: true,
            onRejectionRestarted: onRejectionRestarted,
            onChunk: onChunk,
            onFinished: onFinished
        )
    }

    private func streamRefinement(
        systemPrompt: String,
        userPrompt: String,
        imagePaths: [String],
        config: AppConfig,
        rejectedPhraseRetry: Bool,
        onRejectionRestarted: (@MainActor () -> Void)?,
        onChunk: @escaping @MainActor (String) -> Void,
        onFinished: @escaping @MainActor (Result<String, Error>) -> Void
    ) {
        cancel()
        let sessionID = UUID()
        streamSessionID = sessionID
        let guardedChunk: @MainActor (String) -> Void = { [self] chunk in
            guard streamSessionID == sessionID else { return }
            onChunk(chunk)
        }
        let guardedRestarted: (@MainActor () -> Void)? = onRejectionRestarted.map { handler in
            { [self] in
                guard streamSessionID == sessionID else { return }
                handler()
            }
        }
        let task = Task { @MainActor in
            defer {
                if self.streamSessionID == sessionID {
                    self.activeTask = nil
                }
            }
            do {
                let final: String
                if rejectedPhraseRetry {
                    let outcome = try await ChatRejectedPhraseStreamRetry.runWithRejectionRetry(
                        config: config,
                        logLabel: "job-ai",
                        onChunk: guardedChunk,
                        onRestarted: guardedRestarted,
                        streamOnce: { [self] emit in
                            _ = try await caption.streamChatCompletion(
                                systemPrompt: systemPrompt,
                                userPrompt: userPrompt,
                                imagePaths: imagePaths,
                                config: config,
                                onChunk: emit
                            )
                        }
                    )
                    guard self.streamSessionID == sessionID else { return }
                    let text = LmStudioCaptionService.finalizeChatResponse(outcome.accumulated)
                    guard !text.isEmpty else {
                        throw LmStudioCaptionService.CaptionError.runtime(
                            "The model returned an empty response.\n\n"
                                + "Try a different prompt or check the loaded model."
                        )
                    }
                    final = text
                } else {
                    final = try await caption.streamChatCompletion(
                        systemPrompt: systemPrompt,
                        userPrompt: userPrompt,
                        imagePaths: imagePaths,
                        config: config,
                        onChunk: guardedChunk
                    )
                }
                guard self.streamSessionID == sessionID else { return }
                guard !Task.isCancelled else {
                    onFinished(.failure(LmStudioCaptionService.CaptionError.cancelled))
                    return
                }
                onFinished(.success(final))
            } catch {
                guard self.streamSessionID == sessionID else { return }
                if error is CancellationError
                    || (error as? LmStudioCaptionService.CaptionError) == .cancelled {
                    onFinished(.failure(LmStudioCaptionService.CaptionError.cancelled))
                } else {
                    onFinished(.failure(error))
                }
            }
        }
        activeTask = task
    }
}
