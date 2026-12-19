import SwiftUI

enum SettingsWindowDismissOutcome {
    case committed
    case cancelled
}

@MainActor
struct SettingsWindowView: View {
    @Environment(AppState.self) private var appState
    private let onClose: (SettingsWindowDismissOutcome) -> Void
    @State private var selectedTab: SettingsTab = .general
    @State private var dismissAction: SettingsDismissAction?
    @State private var tabSearchQuery = ""
    @State private var sidebarTabList: [SettingsTab] = []
    @FocusState private var isTabSelectorFocused: Bool

    init(onClose: @escaping (SettingsWindowDismissOutcome) -> Void = { _ in }) {
        self.onClose = onClose
    }

    var body: some View {
        VStack(spacing: 0) {
            NavigationSplitView {
                VStack(spacing: 0) {
                    List(sidebarTabList, selection: $selectedTab) { tab in
                        Label(tab.title, systemImage: tab.systemImage)
                            .tag(tab)
                    }
                    .animation(.none, value: sidebarTabList)
                    .focused($isTabSelectorFocused)
                    Divider()
                    ClearableFilterField(
                        placeholder: "Filter tabs…",
                        text: $tabSearchQuery,
                        minFieldWidth: 100,
                        clearHelp: "Clear filter"
                    )
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                }
                .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 240)
            } detail: {
                settingsDetail(for: selectedTab)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(SettingsDetailKeyboardFocusView())
            }
            Divider()
            settingsFooter
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(SettingsDialogChrome.background)
        }
        .frame(minWidth: 760, minHeight: 520)
        .background(SettingsDialogChrome.background)
        .background {
            SettingsWindowCloseMonitor(
                dismissAction: $dismissAction,
                onWindowAttached: { startSettingsSessionIfNeeded() },
                onCloseWithoutOK: {
                    ThemeColorPanelController.shared.cancelIfOpen()
                    rememberSettingsTab()
                    revertSettingsUnlessCommitted()
                }
            )
        }
        .persistedDialogGeometry(
            DialogGeometryKey.settings,
            defaultWidth: 920,
            defaultHeight: 680,
            minWidth: 760,
            minHeight: 520,
            sizeFallbackKey: DialogGeometryKey.settingsSizeFallback,
            windowIdentifier: "prowser.settings",
            windowTitle: "Prowser Preferences"
        )
        .onAppear {
            selectedTab = appState.requestedSettingsTab
            startSettingsSessionIfNeeded()
            PreferencesStringIndex.shared.ensureLoaded(appState: appState)
            applySidebarTabFilter()
            focusTabSelector()
        }
        .onChange(of: tabSearchQuery) { _, _ in
            PreferencesStringIndex.shared.ensureLoaded(appState: appState)
            applySidebarTabFilter()
        }
        .onReceive(NotificationCenter.default.publisher(for: .prowserPreferencesStringIndexDidUpdate)) { _ in
            applySidebarTabFilter()
        }
        .onChange(of: appState.settingsOpenRequestToken) { _, _ in
            selectedTab = appState.requestedSettingsTab
            startSettingsSessionIfNeeded()
            focusTabSelector()
        }
        .onChange(of: appState.menuCommandsRevision) { _, _ in
            applySidebarTabFilter()
        }
        .onDisappear {
            ThemeColorPanelController.shared.closeIfOpen()
        }
        .onReceive(NotificationCenter.default.publisher(for: .prowserOpenSettingsTab)) { notification in
            if notification.userInfo?["clearTabFilter"] as? Bool == true {
                tabSearchQuery = ""
                applySidebarTabFilter()
            }
            if let raw = notification.userInfo?["tab"] as? String,
               let tab = SettingsTab(rawValue: raw) {
                selectedTab = tab
            }
        }
    }

    private var settingsFooter: some View {
        DialogButtonRow(
            [
                DialogButton("Cancel", isCancel: true) { settingsCancel() },
                DialogButton("OK", isDefault: true) { settingsOK() },
            ],
            focusDefaultOnAppear: false,
            allowReturnActivatesDefault: false,
            useSwiftUIDefaultActionShortcut: false
        )
    }

    private func startSettingsSessionIfNeeded() {
        guard !appState.config.isSettingsSessionActive else { return }
        dismissAction = nil
        appState.config.beginSettingsSession()
        appState.theme.beginSettingsSession()
    }

    private func tabsMatchingSearchQuery(_ query: String) -> [SettingsTab] {
        let base = SettingsTab.visibleTabs(minBundle: BundleCapabilities.isMinBundle)
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return base }
        return base.filter { PreferencesStringIndex.shared.tabMatches(tab: $0, query: trimmed) }
    }

    /// Keep list selection valid before row count changes (avoids NSTableView reentrant delegate updates).
    private func applySidebarTabFilter() {
        let visible = tabsMatchingSearchQuery(tabSearchQuery)
        if !visible.isEmpty, !visible.contains(selectedTab) {
            selectedTab = visible[0]
        }
        sidebarTabList = visible
    }

    private func focusTabSelector() {
        DispatchQueue.main.async {
            isTabSelectorFocused = true
        }
    }

    private func rememberSettingsTab() {
        SettingsTab.rememberSessionTab(selectedTab)
    }

    private func closeDialog(_ outcome: SettingsWindowDismissOutcome) {
        onClose(outcome)
    }

    private func dismissOpenThemeColorPanel(commit: Bool) {
        if commit {
            ThemeColorPanelController.shared.dismissWithoutApplying()
        } else {
            ThemeColorPanelController.shared.cancelIfOpen()
        }
    }

    private func settingsOK() {
        SettingsPathValidation.commitPendingPathFieldEdits()
        SettingsPathValidation.normalizePathRelatedSettings(config: appState.config)
        rememberSettingsTab()
        let refreshFileTree = appState.config.treeRelatedSettingsChangedInCurrentSession()
        appState.theme.commitSettingsOK()
        if refreshFileTree {
            appState.refreshFileTreeAfterSettingsCommit()
        }
        appState.refreshImageRecognitionForCurrentSettings()
        NotificationCenter.default.post(name: .prowserSettingsWillCommit, object: nil)
        let listingChanged = appState.config.directoryListingSettingsChangedInCurrentSession()
        appState.eventBus.emit(
            .settingsChanged,
            payload: .settingsCommit(affectsDirectoryListing: listingChanged)
        )
        dismissAction = .committed
        dismissOpenThemeColorPanel(commit: true)
        closeDialog(.committed)
    }

    private func settingsCancel() {
        rememberSettingsTab()
        dismissOpenThemeColorPanel(commit: false)
        revertSettingsUnlessCommitted()
        dismissAction = .cancelled
        closeDialog(.cancelled)
    }

    private func revertSettingsUnlessCommitted() {
        guard dismissAction != .committed else { return }
        appState.theme.cancelSettingsSession()
        appState.refreshImageRecognitionForCurrentSettings()
        appState.eventBus.emit(
            .settingsChanged,
            payload: .settingsCommit(affectsDirectoryListing: false)
        )
    }

    @ViewBuilder
    private func settingsDetail(for tab: SettingsTab) -> some View {
        SettingsTabContent.detail(for: tab)
    }
}

private enum SettingsDismissAction {
    case committed
    case cancelled
}

/// Click in the detail column moves key focus out of the sidebar outline list.
private struct SettingsDetailKeyboardFocusView: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = SettingsDetailMouseFocusView()
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

private final class SettingsDetailMouseFocusView: NSView {
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(nil)
        super.mouseDown(with: event)
    }
}

/// Settings window lifecycle: start draft session when shown; revert on close without OK.
private struct SettingsWindowCloseMonitor: NSViewRepresentable {
    @Binding var dismissAction: SettingsDismissAction?
    let onWindowAttached: () -> Void
    let onCloseWithoutOK: () -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        DispatchQueue.main.async {
            context.coordinator.attach(to: view)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.dismissAction = dismissAction
        context.coordinator.onWindowAttached = onWindowAttached
        context.coordinator.onCloseWithoutOK = onCloseWithoutOK
        DispatchQueue.main.async {
            context.coordinator.attach(to: nsView)
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(dismissAction: dismissAction)
    }

    @MainActor
    final class Coordinator {
        var dismissAction: SettingsDismissAction?
        var onWindowAttached: (() -> Void)?
        var onCloseWithoutOK: (() -> Void)?
        private var observer: NSObjectProtocol?
        private weak var observedWindow: NSWindow?

        init(dismissAction: SettingsDismissAction?) {
            self.dismissAction = dismissAction
        }

        func attach(to view: NSView) {
            guard let window = view.window else { return }
            if window !== observedWindow {
                if let observer {
                    NotificationCenter.default.removeObserver(observer)
                }
                observedWindow = window
                observer = NotificationCenter.default.addObserver(
                    forName: NSWindow.willCloseNotification,
                    object: window,
                    queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        if self.dismissAction == .committed { return }
                        if self.dismissAction == .cancelled { return }
                        self.onCloseWithoutOK?()
                    }
                }
                onWindowAttached?()
            }
        }

        deinit {
            if let observer {
                NotificationCenter.default.removeObserver(observer)
            }
        }
    }
}
