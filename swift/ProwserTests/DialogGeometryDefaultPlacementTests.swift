import AppKit
import XCTest
@testable import Prowser

final class DialogGeometryDefaultPlacementTests: XCTestCase {
    @MainActor
    func testMainClientAreaLowerLeftUsesStatusBarInset() {
        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 200, width: 800, height: 600),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        let size = NSSize(width: 320, height: 420)
        let statusInset: CGFloat = 24

        let frame = DialogGeometryPersistence.defaultFrame(
            placement: .mainClientAreaLowerLeft,
            size: size,
            statusBarInset: statusInset,
            mainWindow: window
        )

        XCTAssertNotNil(frame)
        guard let frame else { return }
        XCTAssertEqual(frame.width, 320)
        XCTAssertEqual(frame.height, 420)
        XCTAssertEqual(frame.origin.x, 108)
        XCTAssertEqual(frame.origin.y, 232)
    }

    @MainActor
    func testMainClientAreaLowerLeftReturnsNilWithoutMainWindow() {
        let frame = DialogGeometryPersistence.defaultFrame(
            placement: .mainClientAreaLowerLeft,
            size: NSSize(width: 320, height: 420),
            statusBarInset: 24,
            mainWindow: nil
        )
        XCTAssertNil(frame)
    }
}