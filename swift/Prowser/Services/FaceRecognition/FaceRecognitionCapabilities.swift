import Foundation

enum FaceRecognitionCapabilities {
    static func facesUIEnabled(launchOptions: LaunchOptions) -> Bool {
        _ = launchOptions
        return BundleCapabilities.facesUIEnabled
    }

    static func faceFeaturesAvailable(profile: ProfilePaths) -> Bool {
        FaceEngine.isBridgeLinked() && FaceModelManifest.isInstalled(profile: profile)
    }
}
