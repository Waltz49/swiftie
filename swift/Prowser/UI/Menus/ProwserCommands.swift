import Darwin
import SwiftUI
import AppKit

struct ProwserCommands: Commands {
    @Bindable var appState: AppState

    private var allowBrowserMenuCommands: Bool {
        MainActor.assumeIsolated {
            _ = appState.menuCommandsRevision
            return appState.menuRefresh.browserMenuCommandsEnabled
        }
    }

    private var moveDestinationsMenuTitle: String {
        MainActor.assumeIsolated {
            _ = appState.menuCommandsRevision
            return MenuStateHelpers.moveDestinationsMenuBarTitle(config: appState.config)
        }
    }

    private var filterMenuEnabled: Bool {
        MainActor.assumeIsolated {
            _ = appState.fileData.currentViewMode
            let mode = appState.fileData.currentViewMode
            return mode == .thumbnail || mode == .list
        }
    }

    var body: some Commands {
        CommandGroup(replacing: .newItem) { }

        CommandGroup(replacing: .appInfo) {
            Button("About Prowser") {
                Task { @MainActor in appState.showAboutDialog() }
            }
            Button("Preferences…") {
                Task { @MainActor in appState.openSettingsWindow() }
            }
            .keyboardShortcut(",", modifiers: .command)
        }

        // Python File → Exit uses QuitRole and `main_window.close`. Putting Quit in the
        // custom File menu steals ⌘Q from the app menu and does not close the window.
        CommandGroup(replacing: .appTermination) {
            Button("Quit Prowser") {
                Task { @MainActor in appState.closeMainWindow() }
            }
            .keyboardShortcut("q", modifiers: .command)
        }

        // Empty SwiftUI's auto View menu (toolbar) so it does not compete with our View menu.
        CommandGroup(replacing: .toolbar) {
            Divider()
        }

        CommandMenu(MenuBarTitles.file) {
            Group {
                Button("Open File…") {
                    Task { @MainActor in appState.openFileDialog() }
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])

                Button("Open Directory…") {
                    Task { @MainActor in openDirectory() }
                }
                .keyboardShortcut("o", modifiers: .command)

                Button("Refresh") {
                    Task { @MainActor in appState.refreshDirectory() }
                }
                .keyboardShortcut("r", modifiers: .command)

                Divider()

                MoveToTrashMenuButton(appState: appState)

                TrashViewCopyMenuButton(appState: appState)

                Divider()

                Menu("Recent…") {
                    RecentDirectoriesMenuContent(appState: appState)
                }

                Menu("Favorites") {
                    ForEach(1...9, id: \.self) { slot in
                        FavoriteMenuButton(appState: appState, slot: slot)
                    }
                }

                LastImageMenuButton(appState: appState)

                Button("Image History") {
                    Task { @MainActor in appState.openBrowseImageHistory() }
                }
                .keyboardShortcut(KeyEquivalent(Character(UnicodeScalar(NSF3FunctionKey)!)), modifiers: [])

                Divider()

                Button("Back") {
                    Task { @MainActor in appState.goBack() }
                }
                .keyboardShortcut("[", modifiers: .command)

                Button("Forward") {
                    Task { @MainActor in appState.goForward() }
                }
                .keyboardShortcut("]", modifiers: .command)

                Button("Reveal in Finder") {
                    Task { @MainActor in revealSelection() }
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
            }
            .disabled(!allowBrowserMenuCommands)

            Button("Close Window") {
                Task { @MainActor in NSApp.keyWindow?.performClose(nil) }
            }
            .keyboardShortcut("w", modifiers: .command)
        }

        CommandMenu(MenuBarTitles.edit) {
            Group {
                Button("Select All") {
                    Task { @MainActor in appState.fileOperations.selectAllDisplayed() }
                }
                .keyboardShortcut("a", modifiers: .command)

                Divider()

                Button("Copy Path") {
                    Task { @MainActor in copyPath() }
                }
                .keyboardShortcut("c", modifiers: .command)

                Button("Copy Image") {
                    Task { @MainActor in appState.fileOperations.copyImageToClipboard() }
                }
                .keyboardShortcut("c", modifiers: .control)

                Button("Copy User Comment") {
                    Task { @MainActor in appState.copyUserCommentToClipboard() }
                }

                Divider()

                UndoMenuButton(appState: appState)

                Divider()

                Button("Rename with Custom Prefix…") {
                    Task { @MainActor in appState.renameWithCustomPrefix() }
                }
                .keyboardShortcut("n", modifiers: .command)

                Button("Convert Image Format…") {
                    Task { @MainActor in appState.presentConvertFormatSheet() }
                }
                .keyboardShortcut("m", modifiers: .command)

                Button("Resize…") {
                    Task { @MainActor in appState.presentResizeSheet() }
                }
                .keyboardShortcut("z", modifiers: [.command, .shift])

                Divider()

                ExternalEditorButton(appState: appState)

                Divider()

                Button("Deselect All") {
                    Task { @MainActor in appState.fileOperations.deselectAll() }
                }
            }
            .disabled(!allowBrowserMenuCommands)
        }

        CommandMenu(MenuBarTitles.view) {
            Group {
                Button("Enter Image Viewer") {
                    Task { @MainActor in
                        guard appState.fileData.currentImagePath != nil else { return }
                        appState.fileData.setViewMode(.browse)
                    }
                }
                .keyboardShortcut("f", modifiers: [])

                Divider()

                PaneToggleButton(appState: appState, pane: .fileTree)
                    .keyboardShortcut("t", modifiers: [])

                PaneToggleButton(appState: appState, pane: .informationSidebar)
                    .keyboardShortcut("i", modifiers: [])

                PaneToggleButton(appState: appState, pane: .preview)
                    .keyboardShortcut("p", modifiers: [])

                if BundleCapabilities.chatUIEnabled {
                    ChatToggleMenuButton(appState: appState)
                }

                if BundleCapabilities.imageGenUIEnabled {
                    PaneToggleButton(appState: appState, pane: .jobsSidebar)
                        .keyboardShortcut("j", modifiers: [])
                }

                PaneToggleButton(appState: appState, pane: .organizeSidebar)
                    .keyboardShortcut("o", modifiers: [])

                PaneToggleButton(appState: appState, pane: .statusBar)
                    .keyboardShortcut("b", modifiers: [])

                ListViewToggleButton(appState: appState)
                    .keyboardShortcut(KeyEquivalent(Character(UnicodeScalar(NSF12FunctionKey)!)), modifiers: [])

                Menu("Sort By") {
                    SortMenuButton(appState: appState, title: "Date (Newest First)", mode: .date, reversed: false, apply: applySortMode, shortcutKey: "d")
                    SortMenuButton(appState: appState, title: "Date (Oldest First)", mode: .date, reversed: true, apply: applySortMode, shortcutKey: "d", shortcutModifiers: .shift)
                    SortMenuButton(appState: appState, title: "EXIF Date (Newest First)", mode: .exifDate, reversed: false, apply: applySortMode, shortcutKey: "x")
                    SortMenuButton(appState: appState, title: "EXIF Date (Oldest First)", mode: .exifDate, reversed: true, apply: applySortMode, shortcutKey: "x", shortcutModifiers: .shift)
                    SortMenuButton(appState: appState, title: "EXIF Year (Newest First)", mode: .exifYear, reversed: false, apply: applySortMode, shortcutKey: "y")
                    SortMenuButton(appState: appState, title: "EXIF Year (Oldest First)", mode: .exifYear, reversed: true, apply: applySortMode, shortcutKey: "y", shortcutModifiers: .shift)
                    SortMenuButton(appState: appState, title: "Name (A-Z)", mode: .name, reversed: false, apply: applySortMode, shortcutKey: "n")
                    SortMenuButton(appState: appState, title: "Name (Z-A)", mode: .name, reversed: true, apply: applySortMode, shortcutKey: "n", shortcutModifiers: .shift)
                    SortMenuButton(appState: appState, title: "Size (Largest First)", mode: .size, reversed: false, apply: applySortMode, shortcutKey: "z")
                    SortMenuButton(appState: appState, title: "Size (Smallest First)", mode: .size, reversed: true, apply: applySortMode, shortcutKey: "z", shortcutModifiers: .shift)
                    Divider()
                    Button("Reverse Sort Order") {
                        Task { @MainActor in appState.reverseSortOrder() }
                    }
                    .keyboardShortcut("t", modifiers: .command)
                    RandomSortMenuButton(appState: appState)
                    SortMenuButton(appState: appState, title: "Custom Sort", mode: .custom, reversed: false, apply: applySortMode, shortcutKey: "c")
                }

                ActualSizeToggleButton(appState: appState)

                Button("Cycle Thumbnail Overlay") {
                    Task { @MainActor in appState.cycleThumbnailOverlay() }
                }
                .keyboardShortcut("i", modifiers: .command)

                Divider()

                ThemeMenuContent(appState: appState, applyTheme: applyTheme)

                MacOSSpaceToggleButton()

                ChromeToggleMenuButton(appState: appState)
            }
            .disabled(!allowBrowserMenuCommands)
        }

        CommandMenu("Search") {
            Group {
                Button("Search for Similar Images…") {
                    MainActor.assumeIsolated {
                        appState.searchOperations.presentSimilaritySearchDialog()
                    }
                }
                .keyboardShortcut("k", modifiers: .command)

                Button("Search by Text…") {
                    MainActor.assumeIsolated {
                        guard !appState.fileTreePaneHasKeyboardFocus() else { return }
                        appState.searchOperations.presentClipSearchDialog()
                    }
                }
                .keyboardShortcut("f", modifiers: .command)

                if FaceRecognitionCapabilities.facesUIEnabled(launchOptions: appState.launchOptions) {
                    Button("Search for Known Person…") {
                        MainActor.assumeIsolated {
                            guard !appState.fileTreePaneHasKeyboardFocus() else { return }
                            appState.searchOperations.presentPersonSearchDialog()
                        }
                    }
                    .keyboardShortcut("p", modifiers: .command)

                    Button("Search for Person in Current Image…") {
                        Task { @MainActor in appState.searchOperations.runQuickPersonSearch() }
                    }
                    .keyboardShortcut("p", modifiers: [.command, .control])

                    Button("Identify Faces in Current Image...") {
                        Task { @MainActor in appState.searchOperations.extractFaces() }
                    }
                    .keyboardShortcut("p", modifiers: [.command, .shift])
                }

                Menu("Find Duplicate Image Files") {
                    Button("Find in This Directory") {
                        Task { @MainActor in appState.searchOperations.findExactDuplicatesInDisplayed() }
                    }
                    Button("Find in This and Subdirectories") {
                        Task { @MainActor in appState.searchOperations.findExactDuplicatesRecursive() }
                    }
                }

                Menu("Find Similar Image Files") {
                    Button("Find in This Directory") {
                        Task { @MainActor in appState.searchOperations.findSimilarImageFilesInDisplayed() }
                    }
                    Button("Find in This and Subdirectories") {
                        Task { @MainActor in appState.searchOperations.findSimilarImageFilesRecursive() }
                    }
                }

                Button("Show Image in Directory") {
                    Task { @MainActor in appState.showImageInDirectory() }
                }
                .keyboardShortcut("h", modifiers: [.command, .shift])
            }
            .disabled(!allowBrowserMenuCommands)
        }

        CommandMenu(moveDestinationsMenuTitle) {
            Group {
                MoveDestinationsMenuContent(appState: appState)
            }
            .disabled(!allowBrowserMenuCommands)
        }

        CommandMenu("Filter") {
            FilterMenuCommandsContent(
                appState: appState,
                commandsEnabled: allowBrowserMenuCommands && filterMenuEnabled
            )
        }
    }

    @MainActor
    private func openDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Open"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        appState.loadDirectory(url.path)
    }

    @MainActor
    private func revealSelection() {
        let paths = selectedPaths()
        guard !paths.isEmpty else { return }
        appState.fileOperations.revealInFinder(paths)
    }

    @MainActor
    private func applySortMode(_ mode: SortMode, reversed: Bool = false) {
        appState.applySortMode(mode, reversed: reversed)
    }

    @MainActor
    private func applyTheme(_ themeID: String) {
        appState.theme.setThemeID(themeID)
        appState.config.applySettingsChange(emit: appState.eventBus)
    }

    @MainActor
    private func copyPath() {
        let paths = appState.pathsForCopyPathCommand()
        guard !paths.isEmpty else {
            appState.status.show("No files selected")
            return
        }
        appState.fileOperations.copyPathsToClipboard(paths)
    }

    @MainActor
    private func selectedPaths() -> [String] {
        let paths = appState.pathsForCopyPathCommand()
        if !paths.isEmpty { return paths }
        return []
    }

}

@MainActor
private struct UndoMenuButton: View {
    @Bindable var appState: AppState

    var body: some View {
        Button(appState.menuRefresh.undoMenuTitle) {
            appState.fileOperations.undoLastFileOperation()
        }
        .keyboardShortcut("z", modifiers: .command)
    }
}

@MainActor
private struct MoveToTrashMenuButton: View {
    @Bindable var appState: AppState

    var body: some View {
        Button(appState.menuRefresh.moveToTrashMenuTitle) {
            Task { @MainActor in deleteSelection() }
        }
        .keyboardShortcut(.delete, modifiers: .command)
    }

    @MainActor
    private func deleteSelection() {
        appState.fileOperations.deleteSelectedFiles()
    }
}

@MainActor
private struct QuickMassRenameMenuButton: View {
    @Bindable var appState: AppState

    var body: some View {
        if appState.menuRefresh.quickMassRenameMenuVisible {
            Button("Quick Mass Rename…") {
                Task { @MainActor in appState.quickMassRename() }
            }
            .keyboardShortcut("m", modifiers: [.command, .shift])
        }
    }
}

@MainActor
private struct LockUnlockMenuButtons: View {
    @Bindable var appState: AppState

    var body: some View {
        if appState.menuRefresh.lockUnlockMenuVisible {
            Button("Lock Selected File") {
                Task { @MainActor in appState.fileOperations.lockSelectedFiles() }
            }
            .keyboardShortcut("l", modifiers: .command)

            Button("Unlock Selected File") {
                Task { @MainActor in appState.fileOperations.unlockSelectedFiles() }
            }
            .keyboardShortcut("l", modifiers: [.command, .shift])
        }
    }
}

@MainActor
private struct ExcludeThumbsFromViewMenuButton: View {
    @Bindable var appState: AppState

    var body: some View {
        if appState.menuRefresh.excludeFilesFromViewVisible {
            Button("Exclude Thumbs from View") {
                Task { @MainActor in appState.excludeFilesFromView() }
            }
            .keyboardShortcut("x", modifiers: .command)
        }
    }
}

private struct MapLocationButton: View {
    @Bindable var appState: AppState

    var body: some View {
        Button("Show GPS Location on Map") {
            appState.openMapForCurrentImage()
        }
        .keyboardShortcut("g", modifiers: .command)
        .disabled(appState.fileData.currentViewMode != .thumbnail
            && appState.fileData.currentViewMode != .browse)
    }
}

private struct ScreenSizeCopyFitMenuButton: View {
    @Bindable var appState: AppState
    let method: ScreenSizeCopyService.FitMethod
    let title: String

    var body: some View {
        Toggle(isOn: Binding(
            get: {
                _ = appState.menuCommandsRevision
                return appState.screenCopyMenuFitMethod == method
            },
            set: { newValue in
                if newValue {
                    Task { @MainActor in
                        appState.createScreenSizeCopy(fitMethod: method)
                    }
                }
            }
        )) {
            Text(title)
        }
    }
}

private struct ActualSizeToggleButton: View {
    @Bindable var appState: AppState

    var body: some View {
        Toggle(isOn: Binding(
            get: {
                _ = appState.menuCommandsRevision
                return appState.browseActualSizeMenuChecked
            },
            set: { newValue in
                let current = appState.browseActualSizeMenuChecked
                if newValue != current {
                    appState.toggleBrowseActualSize()
                }
            }
        )) {
            Text("Actual Size")
        }
        .keyboardShortcut("a", modifiers: [])
        .disabled(appState.fileData.currentViewMode != .browse)
    }
}

private struct ExternalEditorButton: View {
    @Bindable var appState: AppState

    var body: some View {
        Button("Edit with \(appState.config.string(forKey: "image_editor_app", default: "Preview"))") {
            appState.fileOperations.openWithExternalEditor()
        }
        .keyboardShortcut("e", modifiers: .command)
        .disabled(!appState.menuRefresh.externalEditorMenuEnabled)
    }
}

@MainActor
private struct EditExifUserCommentMenuButton: View {
    @Bindable var appState: AppState

    var body: some View {
        Button("Edit EXIF User Comment…") {
            Task { @MainActor in appState.beginEditUserComment() }
        }
        .keyboardShortcut("e", modifiers: [.command, .shift])
        .disabled(!appState.menuRefresh.editExifUserCommentEnabled)
    }
}

@MainActor
private struct FindReferencesMenuButton: View {
    @Bindable var appState: AppState

    var body: some View {
        Button("Find References to This Image…") {
            Task { @MainActor in
                if let path = appState.fileData.currentImagePath {
                    appState.findReferences(to: path)
                }
            }
        }
        .disabled(!appState.menuRefresh.findReferencesMenuEnabled)
    }
}

@MainActor
private struct WallpaperMenuContents: View {
    @Bindable var appState: AppState

    var body: some View {
        Menu("Wallpaper") {
            Button("Set Wallpaper (Last Used)") {
                Task { @MainActor in
                    appState.setCurrentImageAsDesktopBackground()
                }
            }
            .keyboardShortcut("w", modifiers: [.command, .shift])

            Divider()

            Button("Fit (Contain)") {
                Task { @MainActor in
                    appState.setCurrentImageAsDesktopBackground(fitMethod: .contain, persistFitMethod: true)
                }
            }
            Button("Fill (Cover)") {
                Task { @MainActor in
                    appState.setCurrentImageAsDesktopBackground(fitMethod: .cover, persistFitMethod: true)
                }
            }
            Button("Fit to Width") {
                Task { @MainActor in
                    appState.setCurrentImageAsDesktopBackground(fitMethod: .width, persistFitMethod: true)
                }
            }
            Button("Fit to Height") {
                Task { @MainActor in
                    appState.setCurrentImageAsDesktopBackground(fitMethod: .height, persistFitMethod: true)
                }
            }

            Divider()

            Toggle(isOn: Binding(
                get: {
                    _ = appState.menuCommandsRevision
                    return appState.wallpaperUseZoomedDisplay
                },
                set: { appState.wallpaperUseZoomedDisplay = $0 }
            )) {
                Text("Use Current Zoomed Display")
            }

            Button("Resize Window") {
                Task { @MainActor in appState.resizeWindowToScreenAspectRatio() }
            }
            .keyboardShortcut("w", modifiers: .shift)
            .disabled(!appState.menuRefresh.wallpaperResizeWindowEnabled)
        }
        .disabled(!appState.menuRefresh.wallpaperMenuEnabled)
    }
}

private struct MacOSSpaceToggleButton: View {
    @State private var inMacOSSpace = false

    var body: some View {
        Toggle(isOn: Binding(
            get: { inMacOSSpace },
            set: { newValue in
                if newValue != inMacOSSpace {
                    WindowFullscreen.toggleMacOSSpace()
                    inMacOSSpace = WindowFullscreen.isInMacOSSpace
                }
            }
        )) {
            Text("Show in MacOS Space")
        }
        .keyboardShortcut("f", modifiers: [.command, .control])
        .onAppear {
            inMacOSSpace = WindowFullscreen.isInMacOSSpace
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { _ in
            inMacOSSpace = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { _ in
            inMacOSSpace = false
        }
    }
}

private struct ChromeToggleMenuButton: View {
    @Bindable var appState: AppState

    var body: some View {
        let visible = appState.isAnyChromeVisible
        Toggle(isOn: Binding(
            get: { visible },
            set: { newValue in
                if newValue != visible {
                    appState.toggleChrome()
                }
            }
        )) {
            Text(MenuStateHelpers.chromeToggleTitle(appState: appState))
        }
        .keyboardShortcut(".", modifiers: [])
        .keyboardShortcut(".", modifiers: .control)
    }
}

@MainActor
private struct ListViewToggleButton: View {
    @Bindable var appState: AppState

    var body: some View {
        let isList = appState.fileData.currentViewMode == .list
        Toggle(isOn: Binding(
            get: { isList },
            set: { newValue in
                if newValue != isList {
                    Task { @MainActor in appState.toggleListView() }
                }
            }
        )) {
            Text("Show List View")
        }
    }
}

@MainActor
private struct TrashViewCopyMenuButton: View {
    @Bindable var appState: AppState

    var body: some View {
        if appState.menuRefresh.canViewTrash {
            Button("View Copy of Trash…") {
                appState.browseTrashImages()
            }
            .keyboardShortcut("t", modifiers: [.command, .shift])
        }
    }
}

@MainActor
private struct DeleteExifDateMenuButton: View {
    @Bindable var appState: AppState

    private var pathsWithExifDate: [String] {
        let mode = appState.fileData.currentViewMode
        guard mode == .thumbnail || mode == .browse, !appState.specificFilesActive else { return [] }
        return SelectionService.selectedFilesOrCurrent(appState: appState)
            .filter { ExifService.exifTimestamp(path: $0) != nil }
    }

    var body: some View {
        let _ = appState.menuCommandsRevision
        let _ = appState.fileData.currentImagePath
        let _ = appState.fileData.currentViewMode
        let _ = appState.specificFilesActive
        let targets = pathsWithExifDate
        Button(targets.count > 1 ? "Delete EXIF Dates from Files…" : "Delete EXIF Date from File…") {
            appState.deleteExifDateFromSelection()
        }
        .disabled(targets.isEmpty)
    }
}

@MainActor
private struct MoveWorkFilesMenuButton: View {
    @Bindable var appState: AppState

    var body: some View {
        if appState.menuRefresh.destinationsMenuVisible,
           appState.menuRefresh.moveWorkFilesVisible {
            Divider()
            Button("Move Work Files…") {
                appState.showMoveWorkFilesSheet = true
            }
        }
    }
}

@MainActor
private struct MoveDestinationsMenuContent: View {
    @Bindable var appState: AppState

    var body: some View {
        Button("Move to Directory…") {
            Task { @MainActor in
                appState.presentMoveToDirectorySheet()
            }
        }
        Divider()
        if appState.menuRefresh.destinationsMenuVisible {
            ForEach(1...9, id: \.self) { slot in
                DestinationMenuButton(appState: appState, slot: slot)
            }
            Divider()
            Button(MenuStateHelpers.lastDropDestinationMenuLabel(
                config: appState.config,
                lastDropLocation: appState.lastDropLocation
            )) {
                Task { @MainActor in
                    appState.fileOperations.moveToLastDropLocation(copyOnly: nil)
                }
            }
            .keyboardShortcut("0", modifiers: .command)
            MoveWorkFilesMenuButton(appState: appState)
            Divider()
        } else {
            Button("Action is set to None") {}
                .disabled(true)
            Divider()
        }
        Button("Edit Destinations…") {
            Task { @MainActor in appState.openSettingsWindow(tab: .destinations) }
        }
    }
}

private struct LastImageMenuButton: View {
    @Bindable var appState: AppState

    var body: some View {
        Button("Last Image") {
            Task { @MainActor in appState.swapBrowseImageHistoryFirstTwoAndShow() }
        }
        .keyboardShortcut(";", modifiers: .command)
        .disabled(appState.fileData.currentViewMode != .browse)
    }
}

@MainActor
private struct FavoriteMenuButton: View {
    @Bindable var appState: AppState
    let slot: Int

    var body: some View {
        let enabled = MenuStateHelpers.favoriteIsEnabled(slot: slot, config: appState.config)
        let button = Button(MenuStateHelpers.favoriteMenuLabel(slot: slot, config: appState.config)) {
            Task { @MainActor in appState.fileOperations.openFavoriteDirectory(slot: slot) }
        }
        .disabled(!enabled)
        if enabled {
            button.keyboardShortcut(menuBarDigitKeyEquivalent(slot: slot), modifiers: .control)
        } else {
            button
        }
    }
}

private struct DestinationMenuButton: View {
    @Bindable var appState: AppState
    let slot: Int

    var body: some View {
        if MenuStateHelpers.destinationIsVisible(slot: slot, config: appState.config) {
            Button(MenuStateHelpers.destinationMenuLabel(
                slot: slot,
                config: appState.config,
                lastDropLocation: appState.lastDropLocation
            )) {
                Task { @MainActor in
                    appState.fileOperations.moveToDestination(slot: slot, copyOnly: nil)
                }
            }
            .keyboardShortcut(menuBarDigitKeyEquivalent(slot: slot), modifiers: .command)
        }
    }
}

private func menuBarDigitKeyEquivalent(slot: Int) -> KeyEquivalent {
    KeyEquivalent(Character(UnicodeScalar(48 + slot)!))
}

private struct SortMenuButton: View {
    @Bindable var appState: AppState
    let title: String
    let mode: SortMode
    let reversed: Bool
    let apply: @MainActor (SortMode, Bool) -> Void
    var shortcutKey: KeyEquivalent?
    var shortcutModifiers: EventModifiers = []

    var body: some View {
        let checked = MenuStateHelpers.sortMenuItemChecked(mode: mode, reversed: reversed, config: appState.config)
        let button = Toggle(isOn: Binding(
            get: { checked },
            set: { _ in Task { @MainActor in apply(mode, reversed) } }
        )) {
            Text(title)
        }
        if let shortcutKey {
            button.keyboardShortcut(shortcutKey, modifiers: shortcutModifiers)
        } else {
            button
        }
    }
}

private struct RandomSortMenuButton: View {
    @Bindable var appState: AppState

    var body: some View {
        let checked = MenuStateHelpers.sortMenuItemChecked(mode: .random, reversed: false, config: appState.config)
        Toggle(isOn: Binding(
            get: { checked },
            set: { _ in Task { @MainActor in appState.applyRandomSort() } }
        )) {
            Text("Random Sort")
        }
        .keyboardShortcut("r", modifiers: [])
    }
}

private enum PaneToggleKind {
    case fileTree
    case preview
    case organizeSidebar
    case informationSidebar
    case jobsSidebar
    case statusBar
}

private struct ChatToggleMenuButton: View {
    @Bindable var appState: AppState

    var body: some View {
        Toggle(isOn: Binding(
            get: { appState.isChatVisible },
            set: { newValue in
                if newValue != appState.isChatVisible {
                    appState.toggleChat()
                }
            }
        )) {
            Text(appState.isChatVisible ? "Hide Chat" : "Show Chat")
        }
    }
}

@MainActor
private struct PaneToggleButton: View {
    @Bindable var appState: AppState
    let pane: PaneToggleKind

    var body: some View {
        let (name, visible) = paneLabelState
        Toggle(isOn: Binding(
            get: { paneIsVisible },
            set: { newValue in
                // Set desired visibility (idempotent). Do not call toggle() — SwiftUI
                // may invoke the setter more than once per key equivalent.
                guard newValue != paneIsVisible else { return }
                setPaneVisible(newValue)
            }
        )) {
            Text(MenuStateHelpers.paneToggleLabel(name))
        }
        // Keep `visible` / revision in the view graph so the checkmark tracks layout.
        .id("\(name)-\(visible)-\(appState.sidebarLayoutRevision)")
    }

    @MainActor
    private var paneLabelState: (String, Bool) {
        switch pane {
        case .fileTree:
            // On-screen truth (column + flag), not config alone — avoids a stale checkmark
            // when `file_tree_visible` is true but the left column is still hidden.
            return ("File Tree", appState.fileTreePaneExpanded)
        case .preview:
            return ("Preview", appState.previewPaneExpanded)
        case .organizeSidebar:
            return ("Organization Pane", appState.config.bool(forKey: "shortcuts_sidebar_visible", default: true))
        case .informationSidebar:
            return ("File Information", appState.config.bool(forKey: "information_sidebar_visible", default: true))
        case .jobsSidebar:
            let paneShowing = appState.jobsDisplayMode == .pane
                && appState.config.bool(forKey: "jobs_visible", default: true)
            return ("Jobs Pane", paneShowing)
        case .statusBar:
            return ("Status Bar", appState.statusBarColumnVisible)
        }
    }

    @MainActor
    private var paneIsVisible: Bool { paneLabelState.1 }

    @MainActor
    private func setPaneVisible(_ visible: Bool) {
        switch pane {
        case .fileTree:
            if visible {
                appState.ensureFileTreeShown()
                if appState.fileTreeActiveImageHighlightSynced() {
                    appState.requestFileTreeFocus()
                } else {
                    appState.revealFileTreeFocusedOnActiveImage()
                }
            } else if appState.fileTreePaneExpanded {
                appState.setLeftSidebarPaneVisible(configKey: "file_tree_visible", visible: false)
            }
        case .preview:
            if visible {
                appState.ensurePreviewPaneShown()
            } else if appState.previewPaneExpanded {
                appState.setLeftSidebarPaneVisible(configKey: "preview_visible", visible: false)
            }
        case .organizeSidebar:
            if visible != appState.config.bool(forKey: "shortcuts_sidebar_visible", default: true) {
                appState.toggleShortcutsSidebar()
            }
        case .informationSidebar:
            if visible != appState.config.bool(forKey: "information_sidebar_visible", default: true) {
                appState.toggleInformationSidebar()
            }
        case .jobsSidebar:
            let showing = appState.jobsDisplayMode == .pane
                && appState.config.bool(forKey: "jobs_visible", default: true)
            if visible != showing {
                appState.toggleJobsPane()
            }
        case .statusBar:
            if visible != appState.statusBarColumnVisible {
                appState.toggleStatusBar()
            }
        }
    }
}

private struct RecentDirectoriesMenuContent: View {
    @Bindable var appState: AppState

    var body: some View {
        let recent = appState.config.recentDirectories()
        if recent.isEmpty {
            Button("No recent directories") {}
                .disabled(true)
        } else {
            ForEach(recent, id: \.self) { path in
                Button(Self.label(for: path)) {
                    appState.loadDirectory(path, saveHistory: true)
                }
            }
        }
    }

    private static func label(for path: String) -> String {
        let expanded = (path as NSString).expandingTildeInPath
        if expanded.hasPrefix(NSHomeDirectory()) {
            return "~" + String(expanded.dropFirst(NSHomeDirectory().count))
        }
        return (expanded as NSString).lastPathComponent
    }
}

@MainActor
private struct ThemeMenuContent: View {
    @Bindable var appState: AppState
    let applyTheme: @MainActor (String) -> Void

    var body: some View {
        Menu("Theme") {
            Button("Light") { applyTheme("light") }
            Button("Dark") { applyTheme("dark") }
            Button("User") { applyTheme("user") }
            let customIDs = appState.theme.customThemeIDs
            if !customIDs.isEmpty {
                Divider()
                ForEach(customIDs, id: \.self) { themeID in
                    Button(appState.theme.customThemeDisplayName(themeID)) {
                        applyTheme(themeID)
                    }
                }
            }
            Divider()
            Button("Use System Setting") { applyTheme("system") }
        }
    }
}

/// Top-level menu registration (refreshes when ``AppState/menuCommandsRevision`` changes).
struct ProwserAppMenuCommands: Commands {
    @Bindable var appState: AppState

    private var imageGenMenuEnabled: Bool {
        MainActor.assumeIsolated {
            _ = appState.menuCommandsRevision
            return BundleCapabilities.imageGenUIEnabled
        }
    }

    var body: some Commands {
        ProwserCommands(appState: appState)
        ProwserToolsCommands(appState: appState)
        if imageGenMenuEnabled {
            ProwserImageCommands(appState: appState)
        }
        ProwserHelpCommands(appState: appState)
    }
}

/// Tools menu (separate type — `ProwserCommands` is at the ten-entry `CommandsBuilder` limit).
struct ProwserToolsCommands: Commands {
    @Bindable var appState: AppState

    private var allowBrowserMenuCommands: Bool {
        MainActor.assumeIsolated {
            _ = appState.menuCommandsRevision
            return appState.menuRefresh.browserMenuCommandsEnabled
        }
    }

    private var removePixelmatorMarkersEnabled: Bool {
        MainActor.assumeIsolated {
            _ = appState.menuCommandsRevision
            let mode = appState.fileData.currentViewMode
            return mode == .thumbnail || (mode == .browse && appState.fileData.currentImagePath != nil)
        }
    }

    var body: some Commands {
        CommandMenu("Tools") {
            Group {
                QuickMassRenameMenuButton(appState: appState)

                Button("Backup Custom Sort") {
                    Task { @MainActor in appState.backupCustomSort() }
                }

                Button("Restore Custom Sort") {
                    Task { @MainActor in appState.restoreCustomSort() }
                }

                LockUnlockMenuButtons(appState: appState)

                Menu("EXIF and Dates") {
                    Button("Reset File Date to EXIF Timestamp…") {
                        Task { @MainActor in appState.exifOperations.resetFileDateToExifForSelection() }
                    }
                    Button("Reset EXIF Timestamp to File Date…") {
                        Task { @MainActor in appState.exifOperations.resetExifDateToFileDateForSelection() }
                    }

                    DeleteExifDateMenuButton(appState: appState)

                    Divider()

                    EditExifUserCommentMenuButton(appState: appState)

                    Button("Delete User Comment from File…") {
                        Task { @MainActor in appState.exifOperations.deleteUserCommentForSelection() }
                    }

                    Divider()

                    FindReferencesMenuButton(appState: appState)
                }

                MapLocationButton(appState: appState)

                Menu("Slideshows") {
                    Button("Multiple Images Slideshow") {
                        Task { @MainActor in appState.startSlideshow(.slideshow) }
                    }
                    .keyboardShortcut("s", modifiers: [])

                    Button("Panning Slideshow") {
                        Task { @MainActor in appState.startSlideshow(.slideshow2) }
                    }
                    .keyboardShortcut("s", modifiers: .shift)

                    Button("Floating Frames Slideshow") {
                        Task { @MainActor in appState.startSlideshow(.slideshow3) }
                    }
                    .keyboardShortcut("s", modifiers: [.shift, .control])
                }

                WallpaperMenuContents(appState: appState)

                Menu("Create Screen Size Copy...") {
                    Button("Create Screen Size Copy (Last Used)") {
                        Task { @MainActor in appState.createScreenSizeCopy() }
                    }
                    .keyboardShortcut("u", modifiers: [.command, .shift])

                    Divider()

                    ScreenSizeCopyFitMenuButton(appState: appState, method: .contain, title: "Fit (Contain)")
                    ScreenSizeCopyFitMenuButton(appState: appState, method: .cover, title: "Fill (Cover)")
                    ScreenSizeCopyFitMenuButton(appState: appState, method: .width, title: "Fit to Width")
                    ScreenSizeCopyFitMenuButton(appState: appState, method: .height, title: "Fit to Height")
                }

                Button("Open Home Directory") {
                    Task { @MainActor in appState.openHomeDirectory() }
                }
                .keyboardShortcut("h", modifiers: .control)

                Button("Cache Subdirectories' Thumbnails") {
                    Task { @MainActor in appState.prepopulateSubdirectoryThumbnails() }
                }
                .keyboardShortcut("c", modifiers: [.command, .shift])

                if FaceRecognitionCapabilities.facesUIEnabled(launchOptions: appState.launchOptions) {
                    Button("Cache Subdirectories' Faces") {
                        Task { @MainActor in appState.searchOperations.cacheFaces() }
                    }
                    .keyboardShortcut("=", modifiers: .command)
                }

                ExcludeThumbsFromViewMenuButton(appState: appState)

                Menu("Debug") {
                    Button("Toggle Debug Mode") {
                        Task { @MainActor in appState.toggleDebugMode() }
                    }
                    .keyboardShortcut("d", modifiers: [.command, .shift])

                    Button("View log") {
                        Task { @MainActor in appState.openLiveLog() }
                    }
                    .keyboardShortcut("l", modifiers: .control)

                    Button("Show EXIF API Structure") {
                        Task { @MainActor in appState.openExifAPIStructureDebug() }
                    }

                    Button("EXIF Comment Transfer") {
                        Task { @MainActor in appState.openExifCommentRecoverUtility() }
                    }

                    Divider()

                    if BundleCapabilities.imageGenUIEnabled {
                        Button("Enable Compatible LoRAs") {
                            Task { @MainActor in appState.enableCompatibleLorasForAllModels() }
                        }
                    }

                    Button("Remove Pixelmator markers") {
                        Task { @MainActor in appState.exifOperations.removePixelmatorMarkersForSelection() }
                    }
                    .disabled(!removePixelmatorMarkersEnabled)

                    Button("Random Images") {
                        Task { @MainActor in appState.loadRandomImagesFromRecents() }
                    }

                    Button("Documentation screencaps") {
                        Task { @MainActor in appState.runDocumentationScreencaps() }
                    }

                    Divider()

                    Button("Reset window geometries…") {
                        Task { @MainActor in appState.resetPersistedWindowGeometriesToDefaults() }
                    }

                    if BundleCapabilities.imageGenUIEnabled {
                        Button("Import Lora Defaults") {
                            Task { @MainActor in appState.importLoraDefaults() }
                        }
                        .disabled(AppAssets.url(name: "lorablob", fileExtension: "") == nil)
                    }

                    Button("Toggle --min mode") {
                        Task { @MainActor in appState.toggleMinBundleMode() }
                    }

                    if FaceRecognitionCapabilities.facesUIEnabled(launchOptions: appState.launchOptions) {
                        Button("Remove Facial Rec Models") {
                            Task { @MainActor in appState.removeFacialRecognitionModels() }
                        }
                    }
                }
            }
            .disabled(!allowBrowserMenuCommands)
        }
    }

}

/// Image generation menu (separate `Commands` type — registered after ``ProwserToolsCommands``).
struct ProwserImageCommands: Commands {
    @Bindable var appState: AppState

    private var imageGenCommandsEnabled: Bool {
        MainActor.assumeIsolated {
            _ = appState.menuCommandsRevision
            return BundleCapabilities.imageGenUIEnabled && appState.imageGen.isEnabled
        }
    }

    var body: some Commands {
        CommandMenu("Image") {
            Button("Create an image from text…") {
                Task { @MainActor in appState.openImageGenDialog(function: "create") }
            }
            .disabled(!imageGenCommandsEnabled)

            Button("Fast Open Image Generation") {
                Task { @MainActor in appState.openFastImageGenDialog() }
            }
            .keyboardShortcut("/", modifiers: [.shift, .option])
            .disabled(!imageGenCommandsEnabled)

            Divider()

            Button("Edit this image with AI…") {
                Task { @MainActor in appState.openImageGenDialog(function: "edit") }
            }
            .disabled(!imageGenCommandsEnabled)

            Button("Expand this image…") {
                Task { @MainActor in appState.openImageGenDialog(function: "expand") }
            }
            .disabled(!imageGenCommandsEnabled)

            Button("Infill / paint this image…") {
                Task { @MainActor in appState.openImageGenDialog(function: "infill") }
            }
            .disabled(!imageGenCommandsEnabled)

            Divider()

            Button("Cancel Generation") {
                Task { @MainActor in appState.confirmCancelGeneration() }
            }
            .disabled(!imageGenCommandsEnabled)

            Divider()

            Button("Toggle Job Queue") {
                Task { @MainActor in appState.toggleJobsPanel() }
            }
            .keyboardShortcut("j", modifiers: .command)
            .disabled(!BundleCapabilities.imageGenUIEnabled)

            Divider()

            Button("Manage models…") {
                Task { @MainActor in appState.showManageModelsDialog() }
            }
            .disabled(!BundleCapabilities.imageGenUIEnabled)

            Button("Test LoRAs…") {
                Task { @MainActor in CheckLorasController.present(from: appState) }
            }
            .disabled(!BundleCapabilities.imageGenUIEnabled)

            Button("Map LoRAs…") {
                Task { @MainActor in LoraMapWindowController.shared.show(appState: appState) }
            }
            .disabled(!BundleCapabilities.imageGenUIEnabled)
        }
    }
}

/// Separate `Commands` type — SwiftUI `CommandsBuilder` supports at most ten top-level entries.
struct ProwserHelpCommands: Commands {
    @Bindable var appState: AppState

    private var allowBrowserMenuCommands: Bool {
        MainActor.assumeIsolated {
            _ = appState.menuCommandsRevision
            return appState.menuRefresh.browserMenuCommandsEnabled
        }
    }

    var body: some Commands {
        CommandGroup(replacing: .help) {
            Group {
                Button("Keyboard Shortcuts") {
                    Task { @MainActor in appState.showKeyboardHelp = true }
                }
                .keyboardShortcut("/", modifiers: [])

                Button("Hidden Gems…") {
                    Task { @MainActor in
                        appState.showHiddenGemsHelp = true
                        appState.syncAuxiliaryDialogs()
                    }
                }

                Button("Downloading AI Models…") {
                    Task { @MainActor in
                        appState.showDownloadingModelsHelp = true
                        appState.syncAuxiliaryDialogs()
                    }
                }

                Button("Image Search (Native)…") {
                    Task { @MainActor in
                        appState.showImageRecognitionCaveats = true
                        appState.syncAuxiliaryDialogs()
                    }
                }
            }
            .disabled(!allowBrowserMenuCommands)
        }
    }
}
