import CoreServices
import Foundation

/// Watches the current directory for changes and debounces refresh. Port of `directory_watch_manager.py`.
/// Uses FSEvents (matching Qt's `QFileSystemWatcher` on macOS) because kqueue directory descriptors
/// do not emit events when an existing file is overwritten in place (e.g. `cp f1.webp f3.webp`).
@MainActor
final class DirectoryWatcher {
    private final class CallbackContext: @unchecked Sendable {
        weak var watcher: DirectoryWatcher?
        let resolvedWatchedPath: String

        init(watcher: DirectoryWatcher, resolvedWatchedPath: String) {
            self.watcher = watcher
            self.resolvedWatchedPath = resolvedWatchedPath
        }
    }

    nonisolated(unsafe) private var stream: FSEventStreamRef?
    private var watchedPath: String?
    private var debounceTask: Task<Void, Never>?
    private let debounceNanos: UInt64 = 300_000_000
    var onRefresh: (() -> Void)?

    func watch(directory: String?) {
        guard let directory else {
            stop()
            return
        }
        let path = URL(fileURLWithPath: directory).standardizedFileURL.path
        if watchedPath == path, stream != nil {
            return
        }
        stop()

        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            return
        }

        let resolvedPath = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
        let box = CallbackContext(watcher: self, resolvedWatchedPath: resolvedPath)
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(box).toOpaque(),
            retain: { ptr in
                guard let ptr else { return nil }
                return UnsafeRawPointer(Unmanaged<CallbackContext>.fromOpaque(ptr).retain().toOpaque())
            },
            release: { ptr in
                guard let ptr else { return }
                Unmanaged<CallbackContext>.fromOpaque(ptr).release()
            },
            copyDescription: nil
        )
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagUseCFTypes
                | kFSEventStreamCreateFlagFileEvents
                | kFSEventStreamCreateFlagNoDefer
        )
        let callback: FSEventStreamCallback = { streamRef, clientCallBackInfo, numEvents, eventPaths, eventFlags, _ in
            guard let clientCallBackInfo else { return }
            let box = Unmanaged<CallbackContext>.fromOpaque(clientCallBackInfo).takeUnretainedValue()
            guard let paths = unsafeBitCast(eventPaths, to: NSArray.self) as? [String] else { return }
            let rescanMask = FSEventStreamEventFlags(
                kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged
            )
            var shouldRefresh = false
            for index in 0..<min(numEvents, paths.count) {
                if (eventFlags[index] & rescanMask) != 0 {
                    shouldRefresh = true
                    break
                }
                let raw = paths[index]
                let clean = raw.count > 1 && raw.hasSuffix("/") ? String(raw.dropLast()) : raw
                let parent = (clean as NSString).deletingLastPathComponent
                if clean == box.resolvedWatchedPath || parent == box.resolvedWatchedPath {
                    shouldRefresh = true
                    break
                }
            }
            guard shouldRefresh else { return }
            // Stream is scheduled on `DispatchQueue.main`; verify it is still the active stream synchronously.
            MainActor.assumeIsolated {
                guard let watcher = box.watcher, watcher.stream == streamRef else { return }
                watcher.scheduleRefresh()
            }
        }
        let createdStream = withExtendedLifetime(box) {
            FSEventStreamCreate(
                kCFAllocatorDefault,
                callback,
                &context,
                [resolvedPath] as CFArray,
                FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                0.1,
                flags
            )
        }
        guard let createdStream else { return }
        FSEventStreamSetDispatchQueue(createdStream, DispatchQueue.main)
        if !FSEventStreamStart(createdStream) {
            Self.tearDown(createdStream, started: false)
            return
        }
        stream = createdStream
        watchedPath = path
    }

    func stop() {
        debounceTask?.cancel()
        debounceTask = nil
        if let stream {
            Self.tearDown(stream, started: true)
            self.stream = nil
        }
        watchedPath = nil
    }

    private func scheduleRefresh() {
        debounceTask?.cancel()
        debounceTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: debounceNanos)
            guard !Task.isCancelled else { return }
            onRefresh?()
        }
    }

    nonisolated private static func tearDown(_ stream: FSEventStreamRef, started: Bool) {
        if started {
            FSEventStreamStop(stream)
        }
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }

    deinit {
        if let stream {
            Self.tearDown(stream, started: true)
        }
    }
}
