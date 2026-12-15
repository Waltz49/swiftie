import Foundation

/// Foreground face scan marker (port of `faces/face_gathering_coordinator.py`).
@MainActor
enum FaceGatheringCoordinator {
    static weak var backgroundIdleController: BackgroundImageRecognitionController?

    /// Waits until background idle extract has fully stopped so face-cache writes cannot be
    /// overwritten by a finishing idle face batch. Pair with ``endForegroundFaceScan``.
    static func beginForegroundFaceScan(profile: ProfilePaths) async {
        let path = profile.foregroundFaceScanActiveMarker
        try? FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: path.path, contents: Data())
        await backgroundIdleController?.suspendAndWaitUntilBackgroundIdleStopped()
    }

    static func endForegroundFaceScan(profile: ProfilePaths) {
        let path = profile.foregroundFaceScanActiveMarker
        try? FileManager.default.removeItem(at: path)
        backgroundIdleController?.resumeBackgroundIdleProcessing()
    }

    static func isForegroundFaceScanActive(profile: ProfilePaths) -> Bool {
        FileManager.default.fileExists(atPath: profile.foregroundFaceScanActiveMarker.path)
    }
}
