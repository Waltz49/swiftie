import XCTest
@testable import Prowser

final class ThumbnailExcludeServiceTests: XCTestCase {
    @MainActor
    func testPathMatchesExcludeRuleIsCaseInsensitive() {
        let imagePath = "/Volumes/Photos/Vacation/IMG_0001.jpg"
        XCTAssertTrue(ThumbnailExcludeService.pathMatchesExcludeRule(fullPath: imagePath, rule: "vacation"))
        XCTAssertTrue(ThumbnailExcludeService.pathMatchesExcludeRule(fullPath: imagePath, rule: "VACATION"))
        XCTAssertFalse(ThumbnailExcludeService.pathMatchesExcludeRule(fullPath: imagePath, rule: "winter"))
    }

    @MainActor
    func testPathMatchesExcludeRuleHonorsSpacesInDirectoryNames() {
        let imagePath = "/Users/me/Pictures/My Holiday Album/photo.jpg"
        XCTAssertTrue(
            ThumbnailExcludeService.pathMatchesExcludeRule(fullPath: imagePath, rule: "My Holiday Album")
        )
        XCTAssertTrue(
            ThumbnailExcludeService.pathMatchesExcludeRule(fullPath: imagePath, rule: "my holiday album")
        )
        XCTAssertFalse(
            ThumbnailExcludeService.pathMatchesExcludeRule(fullPath: imagePath, rule: "MyHoliday Album")
        )
    }

    @MainActor
    func testPathMatchesExcludeRuleExpandsTildeInRule() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let imagePath = "\(home)/Downloads/Set A/one.jpg"
        XCTAssertTrue(ThumbnailExcludeService.pathMatchesExcludeRule(fullPath: imagePath, rule: "~/Downloads/Set A"))
    }
}
