import XCTest
@testable import Prowser

/// Simulates LM Studio delivering chunk/finish callbacks after a newer stream has started.
@MainActor
private final class DeferredFluxPromptStreamClient: FluxPromptStreamClient {
    private struct PendingRun {
        let jobID: String
        let onChunk: @MainActor (String) -> Void
        let onFinished: @MainActor (Result<String, Error>) -> Void
    }

    private var pending: [PendingRun] = []

    func probe(config: AppConfig) async -> Bool { true }

    func cancel() {}

    func streamRefinement(
        systemPrompt: String,
        userPrompt: String,
        imagePaths: [String],
        config: AppConfig,
        onChunk: @escaping @MainActor (String) -> Void,
        onFinished: @escaping @MainActor (Result<String, Error>) -> Void
    ) {
        recordRun(onChunk: onChunk, onFinished: onFinished)
    }

    func streamJobRefinement(
        systemPrompt: String,
        userPrompt: String,
        imagePaths: [String],
        config: AppConfig,
        onRejectionRestarted: @escaping @MainActor () -> Void,
        onChunk: @escaping @MainActor (String) -> Void,
        onFinished: @escaping @MainActor (Result<String, Error>) -> Void
    ) {
        recordRun(onChunk: onChunk, onFinished: onFinished)
    }

    private func recordRun(
        onChunk: @escaping @MainActor (String) -> Void,
        onFinished: @escaping @MainActor (Result<String, Error>) -> Void
    ) {
        let jobID = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        pending.append(PendingRun(jobID: jobID, onChunk: onChunk, onFinished: onFinished))
    }

    func deliverStaleCancellationForFirstRun() {
        guard let run = pending.first else { return }
        run.onFinished(.failure(LmStudioCaptionService.CaptionError.cancelled))
    }

    func deliverStaleChunkForFirstRun(_ text: String) {
        guard let run = pending.first else { return }
        run.onChunk(text)
    }
}

final class FluxPromptStaleStreamTests: XCTestCase {
    @MainActor
    func testStaleRunCompletionDoesNotClearLaterRun() throws {
        let stream = DeferredFluxPromptStreamClient()
        let tasks = FluxPromptModelTasks(streaming: stream)
        tasks.markAvailable(true)
        let config = ProwserTestSupport.ephemeralAppConfig()
        tasks.bind(config: config)

        var finishEvents: [(Bool, String)] = []
        var chunkEvents: [String] = []
        tasks.onJobFinished = { _, success, error in
            finishEvents.append((success, error))
        }
        tasks.onFluxPromptChunk = { chunk in
            chunkEvents.append(chunk)
        }

        _ = try tasks.startFluxPromptJob(
            systemPrompt: "sys",
            userPrompt: "one",
            imagePaths: []
        )
        let firstRunID = tasks.activeJobID
        tasks.cancel()
        XCTAssertFalse(tasks.isBusy)
        finishEvents.removeAll()
        chunkEvents.removeAll()

        _ = try tasks.startFluxPromptJob(
            systemPrompt: "sys",
            userPrompt: "two",
            imagePaths: []
        )
        let secondRunID = tasks.activeJobID
        XCTAssertNotEqual(firstRunID, secondRunID)
        XCTAssertTrue(tasks.isBusy)

        stream.deliverStaleChunkForFirstRun("stale")
        stream.deliverStaleCancellationForFirstRun()

        XCTAssertTrue(tasks.isBusy)
        XCTAssertEqual(tasks.activeJobID, secondRunID)
        XCTAssertTrue(chunkEvents.isEmpty)
        XCTAssertTrue(finishEvents.isEmpty)
    }
}