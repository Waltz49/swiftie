import XCTest
@testable import Prowser

final class ImageGenCooldownToggleTests: XCTestCase {
    @MainActor
    func testDefaultsEnableBothCooldowns() {
        let defaults = AppConfig.defaultSettings()
        XCTAssertEqual(defaults[ImageGenDimLimits.jobCooldownEnabledKey] as? Bool, true)
        XCTAssertEqual(defaults[ImageGenDimLimits.interCopyCooldownEnabledKey] as? Bool, true)
        XCTAssertEqual(ImageGenDimLimits.appJobCooldownSeconds(settings: defaults), 0)
        XCTAssertEqual(ImageGenDimLimits.appInterCopyCooldownSeconds(settings: defaults), 23)
    }

    func testDisabledCooldownReturnsZeroWithoutChangingStoredValue() {
        var settings: [String: Any] = [
            "imagegen_job_cooldown_seconds": 15,
            ImageGenDimLimits.jobCooldownEnabledKey: false,
            "imagegen_inter_copy_cooldown_seconds": 40,
            ImageGenDimLimits.interCopyCooldownEnabledKey: false,
        ]
        XCTAssertEqual(ImageGenDimLimits.appJobCooldownSeconds(settings: settings), 0)
        XCTAssertEqual(ImageGenDimLimits.appInterCopyCooldownSeconds(settings: settings), 0)

        settings[ImageGenDimLimits.jobCooldownEnabledKey] = true
        settings[ImageGenDimLimits.interCopyCooldownEnabledKey] = true
        XCTAssertEqual(ImageGenDimLimits.appJobCooldownSeconds(settings: settings), 15)
        XCTAssertEqual(ImageGenDimLimits.appInterCopyCooldownSeconds(settings: settings), 40)
    }

    func testDisabledInterCopyCooldownOverridesLegacySeriesKey() {
        let settings: [String: Any] = [
            "imagegen_series_cooldown_seconds": 30,
            ImageGenDimLimits.interCopyCooldownEnabledKey: false,
        ]
        XCTAssertEqual(ImageGenDimLimits.appInterCopyCooldownSeconds(settings: settings), 0)
    }

    @MainActor
    func testToggleStatePersistsAcrossAppConfigReload() {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("prowser-cooldown-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let config = ProwserTestSupport.ephemeralAppConfig(profileRoot: root)
        config.setValue(25, forKey: "imagegen_job_cooldown_seconds")
        config.setValue(false, forKey: ImageGenDimLimits.jobCooldownEnabledKey)
        config.setValue(18, forKey: "imagegen_inter_copy_cooldown_seconds")
        config.setValue(false, forKey: ImageGenDimLimits.interCopyCooldownEnabledKey)

        let reloaded = ProwserTestSupport.ephemeralAppConfig(profileRoot: root)
        reloaded.loadSettings()
        XCTAssertFalse(reloaded.bool(forKey: ImageGenDimLimits.jobCooldownEnabledKey, default: true))
        XCTAssertFalse(reloaded.bool(forKey: ImageGenDimLimits.interCopyCooldownEnabledKey, default: true))
        XCTAssertEqual(reloaded.int(forKey: "imagegen_job_cooldown_seconds"), 25)
        XCTAssertEqual(reloaded.int(forKey: "imagegen_inter_copy_cooldown_seconds"), 18)
        XCTAssertEqual(ImageGenDimLimits.appJobCooldownSeconds(settings: reloaded.rawSettings()), 0)
        XCTAssertEqual(ImageGenDimLimits.appInterCopyCooldownSeconds(settings: reloaded.rawSettings()), 0)
    }
}
