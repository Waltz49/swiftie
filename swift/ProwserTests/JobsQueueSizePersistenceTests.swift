import XCTest
@testable import Prowser

final class JobsQueueSizePersistenceTests: XCTestCase {
    @MainActor
    func testPaneAndPanelModesPersistIndependently() {
        let config = ProwserTestSupport.ephemeralAppConfig()
        JobsQueueSizePersistence.savePane(.strip, config: config)
        JobsQueueSizePersistence.savePanel(.one, config: config)
        XCTAssertEqual(JobsQueueSizePersistence.loadPane(config: config), .strip)
        XCTAssertEqual(JobsQueueSizePersistence.loadPanel(config: config), .one)
    }

    @MainActor
    func testPaneMigratesFromLegacySharedModeAndCompactFlag() {
        let config = ProwserTestSupport.ephemeralAppConfig()
        config.setImageGenValue("job_queue_size_mode", value: JobsQueueSizeMode.all.rawValue)
        config.updateSetting("jobs_pane_compact", value: true)
        XCTAssertEqual(JobsQueueSizePersistence.loadPane(config: config), .strip)
        XCTAssertEqual(JobsQueueSizePersistence.loadPanel(config: config), .all)
    }

    @MainActor
    func testPaneUsesDedicatedKeyWhenPresent() {
        let config = ProwserTestSupport.ephemeralAppConfig()
        config.setImageGenValue("job_queue_size_mode", value: JobsQueueSizeMode.one.rawValue)
        config.setImageGenValue("jobs_pane_queue_size_mode", value: JobsQueueSizeMode.all.rawValue)
        config.updateSetting("jobs_pane_compact", value: true)
        XCTAssertEqual(JobsQueueSizePersistence.loadPane(config: config), .all)
    }
}