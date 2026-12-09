import Foundation

/// Foreground face scan marker (port of `faces/face_gathering_coordinator.py`).
@MainActor
enum FaceGatheringCoordinator {
    static weak var backgroundIdleController: BackgroundImageRecognitionController?

    static func setForegroundFaceScanActive(_ active: Bool, profile: ProfilePaths) {
        let path = profile.foregroundFaceScanActiveMarker
        if active {
            try? FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: path.path, contents: Data())
            backgroundIdleController?.suspendBackgroundIdleProcessing()
        } else {
            try? FileManager.default.removeItem(at: path)
            backgroundIdleController?.resumeBackgroundIdleProcessing()
        }
    }

    static func isForegroundFaceScanActive(profile: ProfilePaths) -> Bool {
        FileManager.default.fileExists(atPath: profile.foregroundFaceScanActiveMarker.path)
    }
}
