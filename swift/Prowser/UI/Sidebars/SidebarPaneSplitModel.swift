import AppKit
import CoreGraphics
import Foundation

enum SidebarSplitSide {
    case left
    case right
}

/// Manages persisted vertical pane heights for a combined sidebar.
@Observable
@MainActor
final class SidebarPaneSplitModel {
    let side: SidebarSplitSide
    private unowned let config: AppConfig

    private(set) var sizes: [CGFloat]
    private(set) var userPaneResizeInProgress = false
    private var fitTargets: [Int: CGFloat] = [:]
    private var dragStartSizes: [CGFloat]?
    private var dragPressWindowY: CGFloat?
    private var jobsGeometryHeldDuringUserDrag = false
    /// Flipped column view for stable window-space resize deltas (set by ``StackedSidebarPanesView``).
    weak var resizeCoordinateReferenceView: NSView?

    init(side: SidebarSplitSide, config: AppConfig) {
        self.side = side
        self.config = config
        sizes = config.splitterSizes(forKey: Self.persistenceKey(for: side), default: Self.defaultSizes(for: side))
    }

    var persistenceKey: String { Self.persistenceKey(for: side) }

    private static func persistenceKey(for side: SidebarSplitSide) -> String {
        switch side {
        case .left: return "left_splitter_sizes"
        case .right: return "shortcuts_splitter_sizes"
        }
    }

    private static func defaultSizes(for side: SidebarSplitSide) -> [CGFloat] {
        switch side {
        case .left: return [200, 200, 200]
        case .right: return [150, 250, 120]
        }
    }

    func paneExpanded(configKey: String, default defaultValue: Bool) -> Bool {
        config.bool(forKey: configKey, default: defaultValue)
    }

    func setPaneExpanded(_ expanded: Bool, configKey: String) {
        config.updateSetting(configKey, value: expanded)
    }

    func headerHeight(for paneIndex: Int, appState: AppState) -> CGFloat {
        if side == .right, paneIndex == 2, appState.jobsPaneMiniChromeActive {
            return 0
        }
        return SidebarPaneLayout.headerHeight
    }

    func minHeight(for paneIndex: Int, headerOnly: Bool, appState: AppState) -> CGFloat {
        let header = headerHeight(for: paneIndex, appState: appState)
        switch side {
        case .left:
            if !paneExpanded(configKey: leftExpandedKey(paneIndex), default: leftDefaultExpanded(paneIndex)) {
                return headerOnly ? header : header
            }
            if paneIndex == 1, !headerOnly {
                return header + SidebarPaneLayout.minPreviewContentHeight
            }
        case .right:
            if !paneExpanded(configKey: rightExpandedKey(paneIndex), default: rightDefaultExpanded(paneIndex)) {
                return header
            }
            if paneIndex == 1, !headerOnly {
                return header + SidebarPaneLayout.minInformationContentHeight
            }
            if paneIndex == 2, !headerOnly {
                return jobsPaneMinHeight(appState: appState)
            }
        }
        return SidebarPaneLayout.paneMinHeight(headerHeight: header, headerOnly: headerOnly)
    }

    /// Which left panes receive splitter height (matches Python `_display_pane_visibility`).
    static func leftDisplayPaneVisibility(appState: AppState) -> [Bool] {
        leftLayoutPaneVisibility(appState: appState)
    }

    /// Splitter layout: pane open in settings (T / preview toggle).
    static func leftLayoutPaneVisibility(appState: AppState) -> [Bool] {
        let chatEnabled = BundleCapabilities.chatUIEnabled
        let chatVisible = chatEnabled
            && appState.config.bool(forKey: "chat_visible", default: false)
        if chatVisible {
            return [false, false, true]
        }
        if appState.fileData.currentViewMode == .browse {
            return [false, false, false]
        }
        return [
            appState.config.bool(forKey: "file_tree_visible", default: true),
            appState.config.bool(forKey: "preview_visible", default: true),
            false,
        ]
    }

    /// SwiftUI mount: file tree stays in the hierarchy when toggled off (zero-height slot).
    static func leftMountedPaneVisibility(appState: AppState) -> [Bool] {
        let chatEnabled = BundleCapabilities.chatUIEnabled
        let chatVisible = chatEnabled
            && appState.config.bool(forKey: "chat_visible", default: false)
        if chatVisible {
            return [false, false, true]
        }
        if appState.fileData.currentViewMode == .browse {
            return [false, false, false]
        }
        return [
            true,
            appState.config.bool(forKey: "preview_visible", default: true),
            false,
        ]
    }

    func visibility(appState: AppState) -> [Bool] {
        switch side {
        case .left:
            return Self.leftDisplayPaneVisibility(appState: appState)
        case .right:
            // Python `_pane_visibility`: [shortcuts_visible, information_visible, jobs_visible].
            // A hidden pane gets 0 splitter height (not a header slot), so it must be
            // excluded here or `scaledSizes` leaves an empty gap at the bottom of the column.
            return [
                paneExpanded(configKey: "shortcuts_sidebar_visible", default: true),
                paneExpanded(configKey: "information_sidebar_visible", default: true),
                BundleCapabilities.imageGenUIEnabled
                    && appState.jobsDisplayMode == .pane
                    && paneExpanded(configKey: "jobs_visible", default: true),
            ]
        }
    }

    func expanded(appState: AppState) -> [Bool] {
        switch side {
        case .left:
            return [
                paneExpanded(configKey: "file_tree_visible", default: true),
                paneExpanded(configKey: "preview_visible", default: true),
                paneExpanded(configKey: "chat_visible", default: false),
            ]
        case .right:
            return [
                paneExpanded(configKey: "shortcuts_sidebar_visible", default: true),
                paneExpanded(configKey: "information_sidebar_visible", default: true),
                paneExpanded(configKey: "jobs_visible", default: true)
                    && appState.jobsDisplayMode == .pane,
            ]
        }
    }

    /// Last user-set pane heights (Python `saved_splitter_sizes`); only drag/fit update these.
    var savedSizes: [CGFloat] {
        config.splitterSizes(forKey: persistenceKey, default: Self.defaultSizes(for: side))
    }

    /// Port of Python `_update_splitter_sizes`: scale the *saved* sizes to the current height.
    func layoutSizes(totalHeight: CGFloat, appState: AppState) -> [CGFloat] {
        let vis = visibility(appState: appState)
        let exp = expanded(appState: appState)
        let headerHeights = (0..<3).map { headerHeight(for: $0, appState: appState) }
        var scaled = SidebarPaneLayout.scaledSizes(
            saved: savedSizes,
            visibility: vis,
            expanded: zip(vis, exp).map { shown, expanded in shown && expanded },
            totalHeight: max(totalHeight, 1),
            headerHeights: headerHeights
        )
        let jobsPaneInLayout = vis.indices.contains(2) && vis[2] && exp.indices.contains(2) && exp[2]
        if side == .right, jobsPaneInLayout, appState.jobsPaneSavedHeightPinActive(),
           let pinned = appState.jobsPaneAllMultijobSavedHeight() {
            let jobsFloor = headerHeights[2]
            let jobsPinned = max(pinned, jobsFloor)
            let jobsBeforeScale = scaled[2]
            let delta = jobsPinned - jobsBeforeScale
            scaled[2] = jobsPinned
            if abs(delta) > 0.5, vis.indices.contains(1), vis[1], exp[1] {
                let infoFloor = headerHeights[1]
                scaled[1] = max(infoFloor, scaled[1] - delta)
            } else if abs(delta) > 0.5, vis.indices.contains(0), vis[0], exp[0] {
                let shortcutsFloor = headerHeights[0]
                scaled[0] = max(shortcutsFloor, scaled[0] - delta)
            }
            let sum = scaled.reduce(0, +)
            let drift = totalHeight - sum
            if abs(drift) > 0.5, vis.indices.contains(1), vis[1], exp[1] {
                let infoFloor = headerHeights[1]
                scaled[1] = max(infoFloor, scaled[1] + drift)
            }
            // #region agent log
            DebugAgentLog.write(
                hypothesisId: "F",
                location: "SidebarPaneSplitModel.layoutSizes",
                message: "pinned_jobs_height_in_relayout",
                data: [
                    "pinned": jobsPinned,
                    "scaledJobsBeforeDelta": jobsBeforeScale,
                    "scaledJobsAfter": scaled[2],
                    "totalHeight": totalHeight,
                    "sumAfter": scaled.reduce(0, +),
                ]
            )
            // #endregion
        } else if side == .right,
                  JobsQueueSizePersistence.loadAllMultijobHeightEstablished(config: appState.config),
                  let pinned = appState.jobsPaneAllMultijobSavedHeight(),
                  abs(scaled[2] - pinned) > 1 {
            // #region agent log
            DebugAgentLog.write(
                hypothesisId: "G",
                location: "SidebarPaneSplitModel.layoutSizes",
                message: "pin_skipped_relayout_drift",
                data: [
                    "scaledJobs2": scaled[2],
                    "dedicatedPinned": pinned,
                    "pinActive": appState.jobsPaneSavedHeightPinActive(),
                    "splitterSized": appState.jobsPaneUserSplitterSized,
                    "locked": JobsQueueSizePersistence.loadUserAllMultijobHeightLocked(config: appState.config),
                    "mode": appState.jobsQueueSizeMode.rawValue,
                ]
            )
            // #endregion
        }
        return scaled
    }

    func applySizes(_ newSizes: [CGFloat], appState: AppState, persist: Bool) {
        guard newSizes.count == 3 else { return }
        sizes = newSizes
        if persist {
            mergePersistedSizes(appState: appState)
        }
    }

    /// Port of Python `_persist_splitter_sizes`: merge live sizes of displayed panes into the
    /// saved values. Called only after a user drag or a fit resize, never on show/hide.
    func mergePersistedSizes(appState: AppState) {
        let vis = visibility(appState: appState)
        let exp = expanded(appState: appState)
        var saved = savedSizes
        for index in 0..<3 where vis[index] && exp[index] && sizes[index] > 0 {
            if side == .right, index == 2, skipPersistingJobsPaneHeight(appState: appState) {
                continue
            }
            saved[index] = sizes[index]
        }
        config.saveSplitterSizes(persistenceKey, sizes: saved)
    }

    /// Port of Python `_jobs_is_sole_visible_pane`.
    func jobsIsSoleVisiblePane(appState: AppState) -> Bool {
        guard side == .right else { return false }
        let vis = visibility(appState: appState)
        guard vis.count > 2, vis[2] else { return false }
        return !vis[0] && !vis[1]
    }

    func resizeCoordinateY(for event: NSEvent, fallbackView: NSView? = nil) -> CGFloat? {
        let reference = resizeCoordinateReferenceView ?? fallbackView
        guard let reference, reference.window != nil else { return nil }
        let point = reference.convert(event.locationInWindow, from: nil)
        return point.y
    }

    func beginPaneResizeDrag(paneIndex: Int, pressWindowY: CGFloat, appState: AppState) {
        dragStartSizes = sizes
        dragPressWindowY = pressWindowY
        userPaneResizeInProgress = true
        fitTargets.removeAll()
        if side == .right, paneIndex == 2, appState.jobsDisplayMode == .pane {
            jobsGeometryHeldDuringUserDrag = true
            appState.beginJobsPaneGeometryAdjustment()
        }
    }

    func applyPaneResizeDrag(paneIndex: Int, currentWindowY: CGFloat, appState: AppState) {
        let vis = visibility(appState: appState)
        let start = dragStartSizes ?? sizes
        let pressY = dragPressWindowY ?? currentWindowY
        var totalDy = currentWindowY - pressY
        if totalDy == 0 { return }

        if side == .right, paneIndex == 2 {
            if jobsPaneDragBefore(totalDy: totalDy, startSizes: start, appState: appState) {
                dragStartSizes = sizes
                dragPressWindowY = currentWindowY
                totalDy = 0
            }
        }

        if totalDy != 0 {
            guard let updated = SidebarPaneLayout.applyPaneTitlebarDragDelta(
                paneIdx: paneIndex,
                dy: totalDy,
                visibility: vis,
                startSizes: start,
                minHeightForPane: { idx, headerOnly in
                    minHeight(for: idx, headerOnly: headerOnly, appState: appState)
                }
            ) else {
                return
            }
            sizes = updated
        }

        if side == .right, paneIndex == 2 {
            jobsPaneDragAfter(totalDy: totalDy, appState: appState)
        }
    }

    /// Port of ``right_sidebar_combined._jobs_pane_drag_before``.
    private func jobsPaneDragBefore(
        totalDy: CGFloat,
        startSizes: [CGFloat],
        appState: AppState
    ) -> Bool {
        guard !jobsIsSoleVisiblePane(appState: appState) else { return false }
        let compact = appState.jobsCompactPaneHeight()
        let stripMode = appState.jobsQueueSizeMode == .strip

        if totalDy < 0, stripMode {
            // Mini ⌥[ mode keeps strip + chromeless; do not auto-switch to ALL on titlebar drag.
            guard !appState.jobsPaneMiniChromeActive else { return false }
            appState.applyJobsQueueSizeMode(.all, forceRefit: false)
            return true
        }

        if totalDy > 0,
           !stripMode,
           appState.jobsStripCompactAvailable(),
           startSizes.count > 2 {
            let projectedJobs = startSizes[2] - totalDy
            if projectedJobs <= compact + 1 {
                appState.applyJobsQueueSizeMode(.strip, forceRefit: false)
                enforceJobsCompactSplitterSize(appState: appState)
                return true
            }
        }
        return false
    }

    /// Port of ``right_sidebar_combined._jobs_pane_drag_after`` / ``_sync_jobs_compact_from_splitter_size``.
    private func jobsPaneDragAfter(totalDy: CGFloat, appState: AppState) {
        guard totalDy > 0 else { return }
        syncJobsCompactFromSplitterSize(appState: appState)
    }

    private func syncJobsCompactFromSplitterSize(appState: AppState) {
        guard !jobsIsSoleVisiblePane(appState: appState) else { return }
        guard appState.jobsStripCompactAvailable() else { return }
        let compact = appState.jobsCompactPaneHeight()
        let jobsHeight = sizes[2]
        if jobsHeight <= compact + 1 {
            if appState.jobsQueueSizeMode != .strip {
                appState.applyJobsQueueSizeMode(.strip, forceRefit: false)
            }
            enforceJobsCompactSplitterSize(appState: appState)
        } else if appState.jobsQueueSizeMode == .strip, jobsHeight > compact + 1 {
            if appState.jobsPaneMiniChromeActive {
                enforceJobsCompactSplitterSize(appState: appState)
            } else {
                appState.applyJobsQueueSizeMode(.all, forceRefit: false)
            }
        }
    }

    /// Port of ``right_sidebar_combined._enforce_jobs_compact_splitter_size``.
    private func enforceJobsCompactSplitterSize(appState: AppState) {
        guard appState.jobsQueueSizeMode == .strip else { return }
        guard visibility(appState: appState)[2], !jobsIsSoleVisiblePane(appState: appState) else { return }
        let compact = appState.jobsCompactPaneHeight()
        guard abs(sizes[2] - compact) > 1 else { return }
        resizePaneToHeight(
            paneIndex: 2,
            targetHeight: compact,
            appState: appState,
            applyJobsAutoHeightCap: false
        )
    }

    func endPaneResizeDrag(appState: AppState, paneIndex: Int) {
        defer {
            dragStartSizes = nil
            dragPressWindowY = nil
            userPaneResizeInProgress = false
            if jobsGeometryHeldDuringUserDrag {
                jobsGeometryHeldDuringUserDrag = false
                appState.endJobsPaneGeometryAdjustment()
            }
        }
        mergePersistedSizes(appState: appState)
        fitTargets.removeAll()
        if side == .right, paneIndex == 2, !jobsIsSoleVisiblePane(appState: appState) {
            appState.jobsPaneUserSplitterSized = true
            switch appState.jobsQueueSizeMode {
            case .all:
                appState.commitJobsPaneAllMultijobSavedHeight(sizes[2])
                appState.setJobsPaneUserAllMultijobHeightLocked(true)
                // #region agent log
                DebugAgentLog.write(
                    hypothesisId: "A-B",
                    location: "SidebarPaneSplitModel.endPaneResizeDrag",
                    message: "drag_commit_all_height",
                    data: [
                        "splitterSizes2": sizes[2],
                        "savedSizes2": savedSizes[2],
                        "dedicatedSaved": appState.jobsPaneAllMultijobSavedHeight() ?? -1,
                        "layoutHeaderJobs": headerHeight(for: 2, appState: appState),
                        "jobsToolbarVisible": appState.jobsToolbarVisible,
                        "jobsMiniChrome": appState.jobsPaneMiniChromeActive,
                        "jobsTargetPaneHeight": appState.jobsPaneTargetPaneHeight(),
                        "jobsLiveContentHeight": appState.jobsPaneLiveContentHeight(),
                        "mode": appState.jobsQueueSizeMode.rawValue,
                    ]
                )
                // #endregion
            case .strip:
                appState.commitJobsPaneStripSavedHeight(sizes[2])
            case .one:
                appState.commitJobsPaneOneSavedHeight(sizes[2])
            }
        }
        if side == .right, paneIndex == 2,
           appState.jobsQueueSizeMode == .all,
           appState.visibleJobsQueueRowCount() > 1,
           !appState.shouldShrinkWrapJobsClient() {
            appState.jobsPaneRefitDeferred = false
        }
    }

    func applySplitterResizeDrag(upperIndex: Int, currentWindowY: CGFloat, appState: AppState) {
        applyPaneResizeDrag(paneIndex: upperIndex + 1, currentWindowY: currentWindowY, appState: appState)
    }

    func neededPaneHeight(
        paneIndex: Int,
        appState: AppState,
        contentHeight: CGFloat
    ) -> CGFloat {
        headerHeight(for: paneIndex, appState: appState) + contentHeight
    }

    func togglePaneFit(
        paneIndex: Int,
        appState: AppState,
        contentHeight: CGFloat
    ) {
        if paneIndex == 2, side == .right {
            cycleJobsPaneSize(appState: appState)
            return
        }

        let expandedFlags = expanded(appState: appState)
        if !expandedFlags[paneIndex] {
            setPaneExpanded(true, configKey: side == .left
                ? leftExpandedKey(paneIndex)
                : rightExpandedKey(paneIndex))
        }

        let needed = neededPaneHeight(paneIndex: paneIndex, appState: appState, contentHeight: contentHeight)
        let current = sizes[paneIndex]
        let stored = fitTargets[paneIndex]
        if SidebarPaneLayout.paneHeightAtTarget(current: current, needed: needed, storedTarget: stored) {
            collapsePaneFromFit(paneIndex: paneIndex, appState: appState)
            fitTargets.removeValue(forKey: paneIndex)
            return
        }

        expandPaneToFit(paneIndex: paneIndex, needed: needed, appState: appState)
        fitTargets[paneIndex] = sizes[paneIndex]
    }

    func cycleJobsPaneSize(appState: AppState) {
        guard side == .right, appState.jobsDisplayMode == .pane else { return }
        appState.setJobsPaneUserAllMultijobHeightLocked(false)
        if !paneExpanded(configKey: "jobs_visible", default: true) {
            setPaneExpanded(true, configKey: "jobs_visible")
        }
        if jobsIsSoleVisiblePane(appState: appState) {
            appState.enforceJobsAllModeForSolePane()
            return
        }

        let startHeight = sizes[2]
        let startMode = appState.jobsQueueSizeMode
        appState.applyJobsQueueSizeMode(startMode, forceRefit: true)
        if abs(sizes[2] - startHeight) > SidebarPaneLayout.jobsPaneSizeChangeTolerance {
            mergePersistedSizes(appState: appState)
            return
        }

        var mode = startMode.next()
        while mode != startMode {
            appState.applyJobsQueueSizeMode(mode, forceRefit: false)
            if abs(sizes[2] - startHeight) > SidebarPaneLayout.jobsPaneSizeChangeTolerance {
                mergePersistedSizes(appState: appState)
                return
            }
            mode = mode.next()
        }
        mergePersistedSizes(appState: appState)
    }

    func growJobsPaneForActionBar(extraContentHeight: CGFloat, appState: AppState) {
        guard side == .right, extraContentHeight > 0 else { return }
        guard appState.jobsDisplayMode == .pane else { return }
        guard paneExpanded(configKey: "jobs_visible", default: true) else { return }
        guard !jobsIsSoleVisiblePane(appState: appState) else { return }

        appState.beginJobsPaneGeometryAdjustment()
        defer { appState.endJobsPaneGeometryAdjustment() }

        resizePaneToHeight(
            paneIndex: 2,
            targetHeight: sizes[2] + extraContentHeight,
            appState: appState,
            applyJobsAutoHeightCap: false
        )
        if appState.jobsQueueSizeMode == .one {
            appState.jobsQueuePanelSync?()
        }
    }

    /// Restore jobs pane splitter slice to a user-saved height (⌘\\ for ALL / STRIP / ONE).
    func restoreJobsPaneToSavedSplitterHeight(appState: AppState, height: CGFloat) {
        guard side == .right, appState.jobsDisplayMode == .pane else { return }
        guard paneExpanded(configKey: "jobs_visible", default: true) else { return }
        guard height > SidebarPaneLayout.headerHeight else { return }
        let before = sizes[2]
        // #region agent log
        DebugAgentLog.write(
            hypothesisId: "A-C-E",
            location: "SidebarPaneSplitModel.restoreJobsPaneToSavedSplitterHeight",
            message: "restore_before_resize",
            data: [
                "targetHeight": height,
                "splitterSizes2Before": before,
                "savedSizes2": savedSizes[2],
                "dedicatedConfig": appState.jobsPaneAllMultijobSavedHeight() ?? -1,
                "layoutHeaderJobs": headerHeight(for: 2, appState: appState),
                "jobsToolbarVisible": appState.jobsToolbarVisible,
                "jobsMiniChrome": appState.jobsPaneMiniChromeActive,
                "jobsTargetPaneHeight": appState.jobsPaneTargetPaneHeight(),
                "jobsLiveContentHeight": appState.jobsPaneLiveContentHeight(),
                "mode": appState.jobsQueueSizeMode.rawValue,
            ]
        )
        // #endregion
        appState.beginJobsPaneGeometryAdjustment()
        defer { appState.endJobsPaneGeometryAdjustment() }
        resizePaneToHeight(
            paneIndex: 2,
            targetHeight: height,
            appState: appState,
            applyJobsAutoHeightCap: false
        )
        // #region agent log
        DebugAgentLog.write(
            hypothesisId: "D",
            location: "SidebarPaneSplitModel.restoreJobsPaneToSavedSplitterHeight",
            message: "restore_after_resize",
            data: [
                "targetHeight": height,
                "splitterSizes2After": sizes[2],
                "deltaFromTarget": sizes[2] - height,
            ]
        )
        // #endregion
    }

    /// ONE/STRIP refits must not overwrite the ALL-multijob height in ``shortcuts_splitter_sizes``.
    private func skipPersistingJobsPaneHeight(appState: AppState) -> Bool {
        guard side == .right, appState.jobsDisplayMode == .pane else { return false }
        switch appState.jobsQueueSizeMode {
        case .one, .strip:
            return true
        case .all:
            return false
        }
    }

    /// Shortcut snap to the measured target. Does not change the grow-only refit path.
    func snapJobsPaneToMeasuredHeight(appState: AppState) {
        guard side == .right else { return }
        guard appState.jobsDisplayMode == .pane else { return }
        guard paneExpanded(configKey: "jobs_visible", default: true) else { return }
        if jobsIsSoleVisiblePane(appState: appState) {
            ensureJobsSolePaneFill(appState: appState)
            return
        }
        appState.beginJobsPaneGeometryAdjustment()
        defer { appState.endJobsPaneGeometryAdjustment() }
        appState.refreshJobsPaneLiveMeasurements()
        let target = appState.jobsPaneTargetPaneHeight()
        resizePaneToHeight(
            paneIndex: 2,
            targetHeight: target,
            appState: appState,
            applyJobsAutoHeightCap: true
        )
    }

    /// Port of ``right_sidebar_combined._ensure_jobs_sole_pane_fill``.
    func ensureJobsSolePaneFill(appState: AppState) {
        guard jobsIsSoleVisiblePane(appState: appState) else { return }
        guard appState.jobsDisplayMode == .pane else { return }
        guard paneExpanded(configKey: "jobs_visible", default: true) else { return }
        if appState.isAdjustingJobsPaneGeometry { return }

        appState.beginJobsPaneGeometryAdjustment()
        defer { appState.endJobsPaneGeometryAdjustment() }

        let total = sizes.reduce(0, +)
        guard total > SidebarPaneLayout.headerHeight else { return }
        let newSizes: [CGFloat] = [0, 0, total]
        applySizes(newSizes, appState: appState, persist: true)
    }

    /// Port of ``right_sidebar_combined.ensure_jobs_pane_fits_content``.
    func ensureJobsPaneFitsContent(appState: AppState, forceRefit: Bool) {
        guard side == .right else { return }
        if jobsIsSoleVisiblePane(appState: appState) {
            appState.enforceJobsAllModeForSolePane()
            return
        }
        appState.beginJobsPaneGeometryAdjustment()
        defer { appState.endJobsPaneGeometryAdjustment() }

        appState.refreshJobsPaneLiveMeasurements()

        if !forceRefit, !appState.jobsPaneFitMeasurementsReady() {
            jobsPaneDebug("ensureFits deferred (measurements not ready)")
            let earlyTarget = appState.jobsPaneTargetPaneHeight()
            let current = sizes[2]
            let earlyTolerance = SidebarPaneLayout.paneFitHeightTolerance(needed: earlyTarget)
            if earlyTarget > current + earlyTolerance,
               !appState.jobsPaneUserHeldAllMultijobHeight() {
                resizePaneToHeight(
                    paneIndex: 2,
                    targetHeight: earlyTarget,
                    appState: appState,
                    applyJobsAutoHeightCap: true
                )
            }
            // Do not reschedule refit here — that looped on the main queue while measurements
            // were pending. Status-ready and layout callbacks call syncJobsPaneGeometry instead.
            return
        }

        // Remeasure after prepare_size_measure-style reflow (Python may iterate up to 4 passes).
        appState.refreshJobsPaneLiveMeasurements()

        let mode = appState.jobsQueueSizeMode
        let jobCount = appState.visibleJobsQueueRowCount()
        let shrinkWrap = appState.shouldShrinkWrapJobsClient()
        let target = appState.jobsPaneTargetPaneHeight()
        let current = sizes[2]
        let tolerance = SidebarPaneLayout.paneFitHeightTolerance(needed: target)

        jobsPaneDebug(
            "ensureFits \(mode) force=\(forceRefit) target=\(target) current=\(current) "
            + "liveContent=\(appState.jobsPaneLiveContentHeight()) "
            + "panel=\(appState.jobsQueuePanelIntrinsicHeight) "
            + "cards=\(appState.measuredJobsCardStackHeight) strip=\(appState.measuredActiveJobStripHeight)"
        )

        switch mode {
        case .strip:
            if shrinkWrap || abs(current - target) > tolerance || forceRefit {
                resizePaneToHeight(
                    paneIndex: 2,
                    targetHeight: target,
                    appState: appState,
                    applyJobsAutoHeightCap: true
                )
            }
        case .one:
            if shrinkWrap || abs(current - target) > tolerance || forceRefit {
                resizePaneToHeight(
                    paneIndex: 2,
                    targetHeight: target,
                    appState: appState,
                    applyJobsAutoHeightCap: true
                )
            }
        case .all:
            if shrinkWrap {
                if abs(current - target) > tolerance || forceRefit {
                    resizePaneToHeight(
                        paneIndex: 2,
                        targetHeight: target,
                        appState: appState,
                        applyJobsAutoHeightCap: true
                    )
                }
            } else if jobCount > 1 {
                // Python multijob ALL: grow when splitter slice is shorter than content; never shrink (⌥\ uses snap).
                if target > current + tolerance,
                   !appState.jobsPaneUserHeldAllMultijobHeight() {
                    resizePaneToHeight(
                        paneIndex: 2,
                        targetHeight: target,
                        appState: appState,
                        applyJobsAutoHeightCap: true
                    )
                }
            } else if abs(current - target) > tolerance || forceRefit {
                resizePaneToHeight(
                    paneIndex: 2,
                    targetHeight: target,
                    appState: appState,
                    applyJobsAutoHeightCap: true
                )
            }
        }
    }

    private func jobsPaneMinHeight(appState: AppState) -> CGFloat {
        let header = headerHeight(for: 2, appState: appState)
        // Splitter/titlebar drag floor only (see ``applyPaneTitlebarDragDelta``). Auto-fit uses
        // ``jobsPaneTargetPaneHeight`` via ``ensureJobsPaneFitsContent`` — not this minimum.
        // Using fitted content height here (2c8b436+) made adjustedDY zero whenever the pane
        // matched auto-fit, so Job Control titlebar drag appeared broken in ONE/STRIP.
        return header + SidebarPaneLayout.minJobsQueueContentHeight
    }

    private func expandPaneToFit(paneIndex: Int, needed: CGFloat, appState: AppState) {
        resizePaneToHeight(
            paneIndex: paneIndex,
            targetHeight: needed,
            appState: appState,
            applyJobsAutoHeightCap: paneIndex == 2 && side == .right
        )
    }

    private func collapsePaneFromFit(paneIndex: Int, appState: AppState) {
        let minH = minHeight(for: paneIndex, headerOnly: false, appState: appState)
        resizePaneToHeight(
            paneIndex: paneIndex,
            targetHeight: minH,
            appState: appState,
            applyJobsAutoHeightCap: false
        )
    }

    private func resizePaneToHeight(
        paneIndex: Int,
        targetHeight: CGFloat,
        appState: AppState,
        applyJobsAutoHeightCap: Bool = false
    ) {
        let vis = visibility(appState: appState)
        let total = sizes.reduce(0, +)
        guard total > 0 else { return }
        var cappedTarget = targetHeight
        if applyJobsAutoHeightCap, side == .right, paneIndex == 2, !jobsIsSoleVisiblePane(appState: appState) {
            let maxJobs = total * SidebarPaneLayout.jobsPaneAutoResizeMaxFraction
            cappedTarget = min(cappedTarget, maxJobs)
        }
        if side == .right, paneIndex == 2, jobsIsSoleVisiblePane(appState: appState) {
            cappedTarget = max(cappedTarget, total)
        }
        let collapseFlags = SidebarPaneLayout.collapseFlagsForTarget(
            targetIdx: paneIndex,
            neededTarget: cappedTarget,
            total: total,
            visibility: vis,
            minHeightForPane: { idx, headerOnly in
                minHeight(for: idx, headerOnly: headerOnly, appState: appState)
            }
        )
        let updated = SidebarPaneLayout.redistributeForTargetPane(
            paneCount: 3,
            currentSizes: sizes,
            targetIdx: paneIndex,
            neededTarget: cappedTarget,
            visibility: vis,
            headerHeightForPane: { [self] idx in headerHeight(for: idx, appState: appState) },
            minHeightForPane: { idx, headerOnly in
                minHeight(for: idx, headerOnly: headerOnly, appState: appState)
            },
            totalHeight: total,
            collapseHeaderOnly: collapseFlags
        )
        applySizes(updated, appState: appState, persist: true)
    }

    private func leftExpandedKey(_ paneIndex: Int) -> String {
        switch paneIndex {
        case 0: return "file_tree_visible"
        case 1: return "preview_visible"
        default: return "chat_visible"
        }
    }

    private func rightExpandedKey(_ paneIndex: Int) -> String {
        switch paneIndex {
        case 0: return "shortcuts_sidebar_visible"
        case 1: return "information_sidebar_visible"
        default: return "jobs_visible"
        }
    }

    private func leftDefaultExpanded(_ paneIndex: Int) -> Bool {
        switch paneIndex {
        case 0, 1: return true
        default: return false
        }
    }

    private func rightDefaultExpanded(_ paneIndex: Int) -> Bool {
        true
    }
}
