import Foundation

extension AppState {
    var isChatVisible: Bool {
        BundleCapabilities.chatUIEnabled
            && config.bool(forKey: "chat_visible", default: false)
    }

    /// Reserved for future finer-grained ⌘R routing; chat redo uses pane visibility today.

    func bindChatNotifications() {
        NotificationCenter.default.addObserver(
            forName: .prowserChatOpenImagePaths,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self else { return }
            Task { @MainActor in
                self.openChatImagePaths(note: note)
            }
        }
    }

    func openChatImagePaths(note: Notification) {
        guard let paths = note.userInfo?["paths"] as? [String], !paths.isEmpty else { return }
        let readable = paths.filter { FileManager.default.isReadableFile(atPath: $0) }
        guard !readable.isEmpty else { return }
        // Match Python ``open_chat_image_paths``: one file → browse with directory pin;
        // multiple → specific-files thumbnail level. Do not use unpinned ``loadDirectory`` —
        // an empty/filtered scan clears ``currentImagePath`` after browse briefly shows the image.
        if readable.count == 1 {
            // Chat copies use message-id prefixes; ignore unrelated global filters (Python skip_filter_pattern).
            directoryLoader.loadFileWithDirectoryThumbnails(readable[0], scanFilterPattern: "*")
            return
        }
        directoryLoader.applySpecificFilesLevel(
            paths: readable,
            focusPath: readable[0],
            saveHistory: true,
            statusMessage: "Showing \(readable.count) chat images"
        )
    }

    func toggleChat() {
        guard BundleCapabilities.chatUIEnabled else { return }
        let visible = config.bool(forKey: "chat_visible", default: false)
        config.updateSetting("chat_visible", value: !visible)
        if !visible {
            revealSidebarColumn(.left)
        }
        noteSidebarLayoutChanged()
    }

    func setChatVisible(_ visible: Bool) {
        guard BundleCapabilities.chatUIEnabled else { return }
        let current = config.bool(forKey: "chat_visible", default: false)
        guard current != visible else { return }
        config.updateSetting("chat_visible", value: visible)
        if visible {
            revealSidebarColumn(.left)
        }
        noteSidebarLayoutChanged()
    }

    func openLmStudioOrShowInstallHelp() {
        LmStudioLauncher.openOrShowInstallHelp()
    }
}
