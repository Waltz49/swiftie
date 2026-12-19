import XCTest
@testable import Prowser

final class DirectoryHistoryTests: XCTestCase {
    @MainActor
    func testApplyEntryRestoresPathWithoutStaleIndexOverwrite() {
        let history = DirectoryHistory()
        let model = FileDataModel()

        model.setDisplayedImages(["/tmp/a.jpg", "/tmp/b.jpg", "/tmp/c.jpg"], notify: false)
        model.setCurrentImagePath("/tmp/c.jpg")

        let entry = DirectoryHistory.Entry(
            directory: nil,
            currentPath: "/tmp/c.jpg",
            index: 2,
            displayedImages: ["/tmp/a.jpg", "/tmp/b.jpg", "/tmp/c.jpg"],
            selectedFiles: [],
            viewMode: .thumbnail,
            sortMode: SortMode.date.rawValue,
            sortReversed: false
        )

        model.setDisplayedImages(["/tmp/x.jpg", "/tmp/y.jpg", "/tmp/c.jpg"], notify: false)
        model.setCurrentImagePath("/tmp/x.jpg")
        model.setCurrentIndex(0)

        history.applyEntry(entry, to: model)

        XCTAssertEqual(model.currentImagePath, "/tmp/c.jpg")
        XCTAssertEqual(model.currentIndex, 2)
    }

    @MainActor
    func testApplyEntryFallsBackToIndexWhenPathMissing() {
        let history = DirectoryHistory()
        let model = FileDataModel()
        model.setDisplayedImages(["/tmp/one.jpg", "/tmp/two.jpg"], notify: false)

        let entry = DirectoryHistory.Entry(
            directory: nil,
            currentPath: "/tmp/missing.jpg",
            index: 1,
            displayedImages: ["/tmp/one.jpg", "/tmp/two.jpg"],
            selectedFiles: [],
            viewMode: .thumbnail,
            sortMode: SortMode.date.rawValue,
            sortReversed: false
        )

        history.applyEntry(entry, to: model)

        XCTAssertEqual(model.currentImagePath, "/tmp/two.jpg")
        XCTAssertEqual(model.currentIndex, 1)
    }
}