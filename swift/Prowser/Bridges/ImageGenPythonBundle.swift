import Foundation

/// Vendored `ImageGenPython` tree under the Swift package / app resources.
enum ImageGenPythonBundle {
    static let bundleResourceName = "ImageGenPython"

    /// Root directory containing `imagegen_plugins/`, placed on `PYTHONPATH`.
    static func rootURL() -> URL? {
        if let resource = ProwserResourceBundle.bundle.resourceURL?
            .appendingPathComponent(bundleResourceName, isDirectory: true),
           FileManager.default.fileExists(atPath: resource.appendingPathComponent("imagegen_plugins").path) {
            return resource
        }
        let dev = devPackageImageGenRoot()
        if FileManager.default.fileExists(atPath: dev.appendingPathComponent("imagegen_plugins").path) {
            return dev
        }
        if let env = ProcessInfo.processInfo.environment["PROWSER_IMAGEGEN_PYTHON_ROOT"],
           !env.isEmpty {
            let url = URL(fileURLWithPath: (env as NSString).expandingTildeInPath).standardizedFileURL
            if FileManager.default.fileExists(atPath: url.appendingPathComponent("imagegen_plugins").path) {
                return url
            }
        }
        return nil
    }

    /// Package-local `ImageGenPython` when running via `swift run`.
    private static func devPackageImageGenRoot() -> URL {
        // Prowser/Bridges/ImageGenPythonBundle.swift → ImageGenPython
        let bridges = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        return bridges
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(bundleResourceName, isDirectory: true)
    }

    /// Colon-separated ``PYTHONPATH`` for worker subprocesses (bundle root only).
    nonisolated static func pythonPath(forBundleRoot bundleRoot: URL) -> String {
        bundleRoot.path
    }

    nonisolated static func applyPythonEnvironment(
        _ env: inout [String: String],
        bundleRoot: URL,
        profilePath: String?
    ) {
        env["PYTHONPATH"] = pythonPath(forBundleRoot: bundleRoot)
        env["PYTHONUNBUFFERED"] = "1"
        // Framework Python + matplotlib defaults to the Cocoa "macosx" backend, which
        // registers Python.app in the Dock. Force a headless backend for workers.
        if (env["MPLBACKEND"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            env["MPLBACKEND"] = "Agg"
        }
        if let profilePath, !profilePath.isEmpty {
            env["PROWSER_PROFILE"] = profilePath
        }
    }
}
