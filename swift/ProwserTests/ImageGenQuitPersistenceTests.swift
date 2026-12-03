import XCTest
@testable import Prowser

final class ImageGenQuitPersistenceTests: XCTestCase {
    @MainActor
    func testFinalRunningCopySurvivesExitPersistence() throws {
        let config = ProwserTestSupport.ephemeralAppConfig()
        let step: [String: Any] = [
            "step_id": "final-copy",
            "values": [
                "prompt": "restart me",
                "copies": 3,
            ],
            "needs_ai": false,
        ]
        let pending = JobStepQueue.buildPendingJobDoc(
            jobID: "job-1",
            pluginID: "flux_schnell_mflux_play",
            function: "create",
            steps: [],
            fullPrompt: "restart me",
            thumbnailPaths: [],
            stepsDone: 2
        )
        let docs = JobStepQueue.activeJobStepDocsForPersist(
            jobID: "job-1",
            pluginID: "flux_schnell_mflux_play",
            function: "create",
            runningStep: step,
            pendingDoc: pending,
            outputPath: "/tmp/interrupted.png",
            fullPrompt: "restart me",
            thumbnailPaths: [],
            jobNumber: 1,
            held: false
        )

        JobStepPersistence.persistStepJobFiles(
            running: docs.running,
            pending: docs.pending,
            queue: ImageGenQueueFile(),
            config: config
        )

        let restoredRunning = try XCTUnwrap(JobStepPersistence.loadActiveRunning(config: config))
        let restoredStep = try XCTUnwrap(restoredRunning["step"] as? [String: Any])
        XCTAssertEqual(restoredStep["step_id"] as? String, "final-copy")

        let restoredPending = try XCTUnwrap(JobStepPersistence.loadActivePending(config: config))
        XCTAssertEqual(restoredPending["steps_done"] as? Int, 2)
        XCTAssertEqual((restoredPending["steps"] as? [[String: Any]])?.count, 0)
    }
}
