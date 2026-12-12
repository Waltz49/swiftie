import Darwin
import Foundation

/// Mirrors Python `bundle_capabilities.py` for `--min` builds.
enum BundleCapabilities {
    /// When set, overrides launch flags for Tools ▸ Debug ▸ Toggle --min mode.
    private static var runtimeMinBundleOverride: Bool?

    static var isMinBundle: Bool {
        if let runtimeMinBundleOverride {
            return runtimeMinBundleOverride
        }
        return launchTimeMinBundleActive
    }

    private static var launchTimeMinBundleActive: Bool {
        LaunchOptions.parse().minBundle
            || ProcessInfo.processInfo.environment["PROWSER_MIN_BUNDLE"] == "1"
    }

    @discardableResult
    static func toggleMinBundleMode() -> Bool {
        let next = !isMinBundle
        runtimeMinBundleOverride = next
        if next {
            setenv("PROWSER_MIN_BUNDLE", "1", 1)
        } else {
            unsetenv("PROWSER_MIN_BUNDLE")
        }
        return next
    }

    static var imageGenUIEnabled: Bool { !isMinBundle }
    static var lmStudioUIEnabled: Bool { !isMinBundle }
    static var voiceInputUIEnabled: Bool { !isMinBundle }
    static var chatUIEnabled: Bool { !isMinBundle }
    static var facesUIEnabled: Bool { !isMinBundle }
    static var modelJobsUIEnabled: Bool { !isMinBundle }
}
