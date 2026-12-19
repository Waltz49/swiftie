import AppKit
import Foundation

/// Dynamic menu enable/visibility flags (Python `menu_manager.py` `aboutToShow` handlers).
@MainActor
@Observable
final class MenuRefreshState {
    private weak var appState: AppState?

    var canViewTrash = false
    var moveWorkFilesVisible = false
    var deleteExifDateEnabled = false
    var deleteExifDateTitle = "Delete EXIF Date from File…"
    var destinationsMenuVisible = true
    /// False while a dialog/settings/about window is key (`KeyboardHandlerController` parity).
    var browserWindowShortcutsEnabled = true
    /// SwiftUI menu items — lenient while menu bar tracking resigns the main window key.
    var browserMenuCommandsEnabled = true
    /// Tools → Exclude Thumbs from View (⌘X); thumbnail view only when exclude rules are enabled.
    var excludeFilesFromViewVisible = false
    var moveToTrashMenuTitle = "Move File to Trash"
    var undoMenuTitle = "Undo"
    var quickMassRenameMenuVisible = false
    var lockUnlockMenuVisible = false
    var editExifUserCommentEnabled = false
    var wallpaperMenuEnabled = false
    var wallpaperResizeWindowEnabled = false
    var findReferencesMenuEnabled = false
    var externalEditorMenuEnabled = true
    private var keyWindowObservers: [NSObjectProtocol] = []
    private var lastDestinationMenuAction: String?

    func bind(_ appState: AppState) {
        self.appState = appState
        installKeyWindowObservers()
        refreshAll()
    }

    /// Python `MenuManager.prime_menu_keys_for_view_change` — without trash/volume scans.
    func primeForViewChange(appState: AppState) {
        refreshBrowserWindowShortcuts()
        refreshExcludeFilesFromView(appState: appState)
        refreshDeleteExifDate(appState: appState)
        refreshMoveToTrashMenu(appState: appState)
        refreshUndoMenu(appState: appState)
        refreshQuickMassRenameMenu(appState: appState)
        refreshLockUnlockMenu(appState: appState)
        refreshSelectionSensitiveToolsMenu(appState: appState)
    }

    func refreshAll() {
        guard let appState else { return }
        refreshBrowserWindowShortcuts()
        canViewTrash = TrashDirectoryService.hasReadableTrashWithImages(
            extensions: appState.config.imageExtensions
        )
        moveWorkFilesVisible = MoveWorkFilesService.canMoveWorkFiles(
            currentDirectory: appState.fileData.currentDirectory
        )
        let destAction = appState.config.string(forKey: "destination_menu_action", default: "move")
        if let lastDestinationMenuAction, destAction != lastDestinationMenuAction {
            appState.bumpMenuCommandsRevision()
        }
        lastDestinationMenuAction = destAction
        destinationsMenuVisible = destAction != "none"
        refreshDeleteExifDate(appState: appState)
        refreshExcludeFilesFromView(appState: appState)
        refreshMoveToTrashMenu(appState: appState)
        refreshUndoMenu(appState: appState)
        refreshQuickMassRenameMenu(appState: appState)
        refreshLockUnlockMenu(appState: appState)
        refreshSelectionSensitiveToolsMenu(appState: appState)
    }

    func refreshSelectionSensitiveToolsMenu(appState: AppState) {
        editExifUserCommentEnabled = appState.canEditExifUserComment
        let mode = appState.fileData.currentViewMode
        wallpaperMenuEnabled = (mode == .thumbnail || mode == .browse) && !appState.selection.multiSelectMode
        wallpaperResizeWindowEnabled = wallpaperMenuEnabled && mode == .browse
        findReferencesMenuEnabled = !appState.selection.multiSelectMode
            && appState.fileData.currentImagePath != nil
        let editor = appState.config.string(forKey: "image_editor_app", default: "Preview")
        if appState.selection.multiSelectMode {
            externalEditorMenuEnabled = ImageGenEditorSettings.isPixelmatorProEditor(editor)
        } else {
            externalEditorMenuEnabled = !SelectionService.selectedFilesOrCurrent(appState: appState).isEmpty
        }
    }

    func refreshDeleteExifDate(appState: AppState) {
        let mode = appState.fileData.currentViewMode
        guard mode == .thumbnail || mode == .browse, !appState.specificFilesActive else {
            deleteExifDateEnabled = false
            deleteExifDateTitle = "Delete EXIF Date from File…"
            return
        }
        let paths = SelectionService.selectedFilesOrCurrent(appState: appState)
        let withExif = paths.filter { ExifService.exifTimestamp(path: $0) != nil }
        deleteExifDateEnabled = !withExif.isEmpty
        deleteExifDateTitle = withExif.count > 1
            ? "Delete EXIF Dates from Files…"
            : "Delete EXIF Date from File…"
    }

    func refreshExcludeFilesFromView(appState: AppState) {
        excludeFilesFromViewVisible = appState.fileData.currentViewMode == .thumbnail
            && ThumbnailExcludeService.hasEnabledExcludeRules(config: appState.config)
    }

    func refreshMoveToTrashMenu(appState: AppState) {
        let paths = SelectionService.selectedFilesOrCurrent(appState: appState)
        let confirm = appState.config.bool(forKey: "confirm_delete", default: true)
        let ellipsis = confirm ? "…" : ""
        moveToTrashMenuTitle = paths.count > 1
            ? "Move Files to Trash\(ellipsis)"
            : "Move File to Trash\(ellipsis)"
    }

    func refreshUndoMenu(appState: AppState) {
        if appState.wallpaperManager.canUndoWallpaper {
            undoMenuTitle = "Undo Wallpaper"
            return
        }
        guard let operation = appState.fileOperations.pendingFileUndoOperation else {
            undoMenuTitle = "Undo"
            return
        }
        switch operation {
        case .move:
            undoMenuTitle = "Undo Move"
        case .delete:
            undoMenuTitle = "Undo Delete"
        }
    }

    func refreshQuickMassRenameMenu(appState: AppState) {
        let visible = appState.config.bool(forKey: "allow_quick_mass_rename", default: false)
        guard visible != quickMassRenameMenuVisible else { return }
        quickMassRenameMenuVisible = visible
        appState.bumpMenuCommandsRevision()
    }

    func refreshLockUnlockMenu(appState: AppState) {
        let allow = appState.config.bool(forKey: "allow_thumbnail_locking", default: false)
        let mode = appState.fileData.currentViewMode
        let visible = allow && (mode == .thumbnail || mode == .browse)
        guard visible != lockUnlockMenuVisible else { return }
        lockUnlockMenuVisible = visible
        appState.bumpMenuCommandsRevision()
    }

    func refreshBrowserWindowShortcuts() {
        let shortcuts = BrowserWindowIdentity.browserWindowOwnsShortcuts()
        let menus = BrowserWindowIdentity.browserMenuCommandsEnabled()
        let changed = browserWindowShortcutsEnabled != shortcuts
            || browserMenuCommandsEnabled != menus
        browserWindowShortcutsEnabled = shortcuts
        browserMenuCommandsEnabled = menus
        if changed {
            appState?.bumpMenuCommandsRevision()
        }
    }

    private func installKeyWindowObservers() {
        guard keyWindowObservers.isEmpty else { return }
        let center = NotificationCenter.default
        // Defer past AppKit key-window notifications (sheets, modal exception panel, dialogs)
        // so @Observable access does not re-enter Observation during becomeKey.
        let refresh: () -> Void = { [weak self] in
            Task { @MainActor [weak self] in
                self?.refreshBrowserWindowShortcuts()
            }
        }
        keyWindowObservers = [
            center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { _ in refresh() },
            // Skip didResignKey — main resigns before menu tracking's transient key is key and
            // would briefly disable SwiftUI Command menus (249afee menu refresh regression).
            center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in refresh() },
            center.addObserver(
                forName: .prowserBrowserShortcutGateShouldRefresh,
                object: nil,
                queue: .main
            ) { _ in refresh() },
        ]
    }
}
