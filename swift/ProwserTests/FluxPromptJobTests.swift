import XCTest
@testable import Prowser

final class FluxPromptJobTests: XCTestCase {
    @MainActor
    func testSyncJobCheckboxClearsWhenJobHasNoAIMeta() {
        let context = ImageGenFluxPromptSubmitContext()
        context.jobCheckbox = true
        FluxPromptJob.syncJobCheckboxFromValues(values: ["prompt": "test"], context: context)
        XCTAssertFalse(context.jobCheckbox)
    }

    @MainActor
    func testPrepareRunValuesStripsAIWhenSectionCollapsedAndJobAIOff() {
        let context = ImageGenFluxPromptSubmitContext()
        context.lmStudioMounted = true
        context.sectionExpanded = false
        context.jobCheckbox = false
        context.promptText = "a prompt"
        context.taskKind = "create"
        var values: [String: Any] = [
            "prompt": "a prompt",
            JobStepQueue.fluxPromptAIJobKey: ["user_prompt": "old"],
        ]
        let config = ProwserTestSupport.ephemeralAppConfig()
        let ok = FluxPromptJob.applyFluxPromptJobToPrepareRunValues(
            context: context,
            config: config,
            values: &values,
            force: false
        )
        XCTAssertTrue(ok)
        XCTAssertFalse(JobStepQueue.hasFluxPromptAIJob(values))
    }

    @MainActor
    func testPrepareRunValuesAttachesAIWhenJobCheckboxOnSectionCollapsed() {
        let context = ImageGenFluxPromptSubmitContext()
        context.lmStudioMounted = true
        context.sectionExpanded = false
        context.jobCheckbox = true
        context.promptText = "a prompt"
        context.taskKind = "create"
        var values: [String: Any] = ["prompt": "a prompt"]
        let config = ProwserTestSupport.ephemeralAppConfig()
        let ok = FluxPromptJob.applyFluxPromptJobToPrepareRunValues(
            context: context,
            config: config,
            values: &values,
            force: false
        )
        XCTAssertTrue(ok)
        XCTAssertTrue(JobStepQueue.hasFluxPromptAIJob(values))
    }

    @MainActor
    func testSyncNextCopyPreservesSystemPrompt() {
        var values: [String: Any] = [
            JobStepQueue.fluxPromptAIJobKey: [
                "system_prompt": "Per-job system",
                "user_prompt": "first",
                "pass_image": false,
            ],
            "prompt": "second copy",
        ]
        FluxPromptJobValues.syncFluxPromptAIUserPromptForNextCopy(values: &values)
        guard let meta = values[JobStepQueue.fluxPromptAIJobKey] as? [String: Any] else {
            XCTFail("missing meta")
            return
        }
        XCTAssertEqual(meta["system_prompt"] as? String, "Per-job system")
        XCTAssertEqual(meta["user_prompt"] as? String, "second copy")
        XCTAssertEqual(meta["pass_image"] as? Bool, false)
    }

    @MainActor
    func testPrepareRunValuesFailsWhenJobCheckboxOnButAttachFails() {
        let context = ImageGenFluxPromptSubmitContext()
        context.lmStudioMounted = true
        context.sectionExpanded = false
        context.jobCheckbox = true
        context.passImage = true
        context.promptText = ""
        context.taskKind = "create"
        var values: [String: Any] = [
            "prompt": "",
            JobStepQueue.fluxPromptAIJobKey: ["user_prompt": "prior"],
        ]
        let config = ProwserTestSupport.ephemeralAppConfig()
        let ok = FluxPromptJob.applyFluxPromptJobToPrepareRunValues(
            context: context,
            config: config,
            values: &values,
            force: false
        )
        XCTAssertFalse(ok)
        XCTAssertFalse(JobStepQueue.hasFluxPromptAIJob(values))
    }

    @MainActor
    func testSyncJobCheckboxOnWhenJobHasAIMeta() {
        let context = ImageGenFluxPromptSubmitContext()
        context.jobCheckbox = false
        let values: [String: Any] = [
            JobStepQueue.fluxPromptAIJobKey: [
                "user_prompt": "hello",
                "system_prompt": "sys",
                "pass_image": false,
            ],
        ]
        FluxPromptJob.syncJobCheckboxFromValues(values: values, context: context)
        XCTAssertTrue(context.jobCheckbox)
    }

    @MainActor
    func testPrepareRunValuesAttachesAIWhenSectionExpandedAndCheckboxOn() {
        let context = ImageGenFluxPromptSubmitContext()
        context.lmStudioMounted = true
        context.sectionExpanded = true
        context.jobCheckbox = true
        context.promptText = "a prompt"
        context.taskKind = "create"
        var values: [String: Any] = ["prompt": "a prompt"]
        let config = ProwserTestSupport.ephemeralAppConfig()
        let ok = FluxPromptJob.applyFluxPromptJobToPrepareRunValues(
            context: context,
            config: config,
            values: &values,
            force: false
        )
        XCTAssertTrue(ok)
        XCTAssertTrue(JobStepQueue.hasFluxPromptAIJob(values))
        let meta = values[JobStepQueue.fluxPromptAIJobKey] as? [String: Any]
        XCTAssertEqual(meta?["pass_image"] as? Bool, false)
        XCTAssertFalse((meta?["system_prompt"] as? String ?? "").isEmpty)
    }

    @MainActor
    func testFunctionSupportsTextSeriesRefinement() {
        XCTAssertTrue(FluxPromptJob.functionSupportsTextSeriesRefinement("create"))
        XCTAssertTrue(FluxPromptJob.functionSupportsTextSeriesRefinement("edit"))
        XCTAssertTrue(FluxPromptJob.functionSupportsTextSeriesRefinement("expand"))
        XCTAssertFalse(FluxPromptJob.functionSupportsTextSeriesRefinement("infill"))
        XCTAssertFalse(FluxPromptJob.functionSupportsTextSeriesRefinement("infill_paint"))
    }

    func testCopyStepPreservesStepID() {
        let values: [String: Any] = ["prompt": "a", "copies": 2]
        let step = JobStepQueue.copyStep(from: values, needsAI: false, stepID: "abc123")
        XCTAssertEqual(step["step_id"] as? String, "abc123")
    }

    func testMaterializePendingStepsFromUpdateNeedsAIForTextRefinement() throws {
        let values: [String: Any] = [
            "prompt": "chain",
            "copies": 2,
            "series_prompt_refinement": true,
        ]
        let steps = try JobStepQueue.materializePendingStepsFromUpdate(
            pluginID: "flux_schnell_mflux",
            templateValues: values,
            count: 1
        )
        XCTAssertEqual(steps.count, 1)
        XCTAssertTrue(JobStepQueue.stepNeedsAI(steps[0]))
    }

    func testResolveStepBeforeRunUsesPriorPromptForTextChain() {
        let step: [String: Any] = [
            "step_id": "s1",
            "values": [
                "prompt": "original",
                "series_prompt_refinement": true,
                JobStepQueue.fluxPromptAIJobKey: [
                    "user_prompt": "original",
                    "system_prompt": "sys",
                ],
            ] as [String: Any],
            "needs_ai": true,
            JobStepQueue.fluxPromptAIJobKey: [
                "user_prompt": "original",
                "system_prompt": "sys",
            ],
        ]
        let resolved = JobStepQueue.resolveStepBeforeRun(
            step: step,
            priorPrompt: "refined from prior copy"
        )
        guard let meta = resolved[JobStepQueue.fluxPromptAIJobKey] as? [String: Any] else {
            XCTFail("missing meta")
            return
        }
        XCTAssertEqual(meta["user_prompt"] as? String, "refined from prior copy")
    }

    func testResolveStepBeforeRunReadsNestedSeriesTextRefinementFlag() {
        let step: [String: Any] = [
            "step_id": "s1",
            "values": [
                "prompt": "original",
                "series_prompt_refinement": true,
                JobStepQueue.fluxPromptAIJobKey: ["user_prompt": "original"],
            ] as [String: Any],
            "needs_ai": true,
        ]
        let resolved = JobStepQueue.resolveStepBeforeRun(step: step, priorPrompt: "next")
        guard let meta = resolved[JobStepQueue.fluxPromptAIJobKey] as? [String: Any] else {
            XCTFail("missing meta")
            return
        }
        XCTAssertEqual(meta["user_prompt"] as? String, "next")
    }
}