import XCTest
@testable import Prowser

final class CheckLorasImportOptionsTests: XCTestCase {
    func testApplyingLaunchSelectionPreservesOtherOptions() {
        let saved = CheckLorasOptions(
            modelScope: CheckLorasOptions.modelScopeAll,
            selectedModelKeys: [],
            loraScope: CheckLorasOptions.loraScopeAll,
            selectedLoraKeys: [],
            registrationMode: CheckLorasOptions.registrationSkipRegistered,
            probePrompt: "persisted prompt",
            skipUnchanged: false,
            checkCrossFamilies: false,
            removeDownloadsAfterImport: true
        )
        let choices = [
            CheckLorasProbeChoice(
                key: "path:/Users/me/Library/foo.safetensors",
                label: "foo",
                displayName: "foo",
                fromDownloads: false,
                weightsPath: "/Users/me/Library/foo.safetensors"
            ),
        ]
        let merged = saved.applyingLaunchSelection(
            CheckLorasLaunchSelection(
                modelKey: "flux1Dev",
                weightsPath: "/Users/me/Library/foo.safetensors",
                probePrompt: "  custom probe  "
            ),
            choices: choices,
            installedModelKeys: ["flux1Dev", "flux1Schnell"]
        )
        XCTAssertEqual(merged.modelScope, CheckLorasOptions.modelScopeSelected)
        XCTAssertEqual(merged.selectedModelKeys, ["flux1Dev"])
        XCTAssertEqual(merged.loraScope, CheckLorasOptions.loraScopeSelected)
        XCTAssertEqual(merged.selectedLoraKeys, ["path:/Users/me/Library/foo.safetensors"])
        XCTAssertEqual(merged.probePrompt, "custom probe")
        XCTAssertEqual(merged.registrationMode, CheckLorasOptions.registrationSkipRegistered)
        XCTAssertFalse(merged.skipUnchanged)
        XCTAssertFalse(merged.checkCrossFamilies)
        XCTAssertTrue(merged.removeDownloadsAfterImport)
    }

    func testSelectedLoraKeysForWeightPaths() {
        let paths = [
            "/Users/me/Downloads/foo.safetensors",
            "~/Downloads/bar.safetensors",
        ]
        let keys = CheckLorasOptions.selectedLoraKeys(forWeightPaths: paths)
        XCTAssertEqual(keys.count, 2)
        XCTAssertTrue(keys.allSatisfy { $0.hasPrefix("path:") })
        let stdFoo = (paths[0] as NSString).standardizingPath
        XCTAssertTrue(keys.contains("path:\(stdFoo)"))
    }
}