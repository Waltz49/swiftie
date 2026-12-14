import AppKit
import XCTest
@testable import Prowser

final class ThumbnailPathRemapTests: XCTestCase {
    func testRemapThumbnailPathsMovesPixmapToNewKey() {
        MainActor.assumeIsolated {
            let grid = ThumbnailGridNSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
            let oldPath = "/tmp/remap-test/old-name.jpg"
            let newPath = "/tmp/remap-test/new-name.jpg"
            grid.applyDisplayedPaths([oldPath, "/tmp/remap-test/other.jpg"], updateKind: .fullReplace)

            let marker = NSImage(size: NSSize(width: 8, height: 8))
            grid.setThumbnailForTesting(marker, for: oldPath)

            grid.remapThumbnailPaths([oldPath: newPath])

            XCTAssertNil(grid.thumbnailForTesting(path: oldPath))
            XCTAssertTrue(grid.thumbnailForTesting(path: newPath) === marker)
            XCTAssertEqual(grid.imagePaths.first, newPath)
        }
    }
}