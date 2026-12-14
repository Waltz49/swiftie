import Foundation

/// CNN/CLIP/Vision and face caches preserved across mass rename.
/// Thumbnail disk keys are path+mtime (same as Python): they are not rewritten on rename;
/// the grid reloads icons after ``DirectoryRefreshService.reloadListingAfterRename``.
struct RenameCacheSnapshot: Sendable {
    var features: FeatureRenameSnapshot
    var faces: FaceRenameSnapshot
}

@MainActor
enum RenameCacheHandoff {
    static func capture(appState: AppState, paths: [String]) -> RenameCacheSnapshot {
        RenameCacheSnapshot(
            features: appState.imageRecognition.snapshotFeaturesForRename(paths: paths),
            faces: appState.faceCache.snapshotEncodingsForRename(paths: paths)
        )
    }

    static func restore(appState: AppState, pathMap: [String: String], snapshot: RenameCacheSnapshot) async {
        guard !pathMap.isEmpty else { return }
        let featurePathMap = pathMap.filter { snapshot.features.byPath[$0.key] != nil }
        let facePathMap = pathMap.filter { snapshot.faces.byPath[$0.key] != nil }

        let faceCache = appState.faceCache
        let faceSnapshot = snapshot.faces
        async let featureRestore: Void = appState.imageRecognition.restoreFeaturesAfterRename(
            snapshot.features,
            pathMap: featurePathMap
        )
        async let faceRestore: Void = Task.detached(priority: .utility) {
            faceCache.restoreEncodingsAfterRename(faceSnapshot, pathMap: facePathMap)
        }.value
        _ = await (featureRestore, faceRestore)

        appState.knownFaces.updateSamplePathsForRename(pathMap: pathMap)
        FaceSampleCache.migratePathsForRename(profile: appState.config.profilePaths, pathMap: pathMap)
    }
}