import XCTest
@testable import Prowser

final class StartupImageDirectoryDiscoveryTests: XCTestCase {
    func testPrefersHomeBeforeOtherSubfolders() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("startup-disc-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let other = home.appendingPathComponent("OtherAlbum", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try Data().write(to: other.appendingPathComponent("a.jpg"))

        try Data().write(to: home.appendingPathComponent("home.jpg"))

        let options = makeOptions(home: home.path)
        XCTAssertEqual(
            StartupImageDirectoryDiscovery.firstDirectoryContainingImages(options: options),
            home.path
        )
    }

    func testPrioritizesPicturesOverAlphabeticalSibling() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("startup-disc-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let alpha = home.appendingPathComponent("AAA", isDirectory: true)
        let pictures = home.appendingPathComponent("Pictures", isDirectory: true)
        try FileManager.default.createDirectory(at: alpha, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: pictures, withIntermediateDirectories: true)
        try Data().write(to: alpha.appendingPathComponent("first.jpg"))
        try Data().write(to: pictures.appendingPathComponent("pic.jpg"))

        let options = makeOptions(home: home.path)
        XCTAssertEqual(
            StartupImageDirectoryDiscovery.firstDirectoryContainingImages(options: options),
            pictures.path
        )
    }

    func testFindsNestedFolderWithinDepthLimit() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("startup-disc-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let nested = home
            .appendingPathComponent("Level1", isDirectory: true)
            .appendingPathComponent("Level2", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data().write(to: nested.appendingPathComponent("deep.png"))

        var options = makeOptions(home: home.path)
        options = StartupImageDirectoryDiscovery.Options(
            homeDirectory: options.homeDirectory,
            extensions: options.extensions,
            maxDepth: 4,
            excludedPaths: options.excludedPaths,
            includeHidden: options.includeHidden,
            followSymlinks: options.followSymlinks,
            enabledRootPaths: options.enabledRootPaths
        )
        XCTAssertEqual(
            StartupImageDirectoryDiscovery.firstDirectoryContainingImages(options: options),
            nested.path
        )
    }

    private func makeOptions(home: String) -> StartupImageDirectoryDiscovery.Options {
        StartupImageDirectoryDiscovery.Options(
            homeDirectory: home,
            extensions: ["jpg", "png"],
            maxDepth: 4,
            excludedPaths: [],
            includeHidden: false,
            followSymlinks: false,
            enabledRootPaths: []
        )
    }
}