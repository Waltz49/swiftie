import AppKit

/// NSMenu builders for status bar sections (Python `status_bar_config.py`).
@MainActor
enum StatusBarMenus {
    static func showSortMenu(appState: AppState, relativeTo view: NSView) {
        let menu = NSMenu()
        let currentMode = SortMode(rawValue: appState.config.string(forKey: "sort_mode", default: "date")) ?? .date
        let reversed = appState.config.bool(forKey: "sort_reversed", default: false)

        addSortItem(menu, title: "Date ↑ (Newest First)", mode: .date, reversed: false, currentMode: currentMode, currentReversed: reversed, appState: appState)
        addSortItem(menu, title: "Date ↓ (Oldest First)", mode: .date, reversed: true, currentMode: currentMode, currentReversed: reversed, appState: appState)
        addSortItem(menu, title: "EXIF Month ↑ (Newest First)", mode: .exifDate, reversed: false, currentMode: currentMode, currentReversed: reversed, appState: appState)
        addSortItem(menu, title: "EXIF Month ↓ (Oldest First)", mode: .exifDate, reversed: true, currentMode: currentMode, currentReversed: reversed, appState: appState)
        addSortItem(menu, title: "EXIF Year ↑ (Newest First)", mode: .exifYear, reversed: false, currentMode: currentMode, currentReversed: reversed, appState: appState)
        addSortItem(menu, title: "EXIF Year ↓ (Oldest First)", mode: .exifYear, reversed: true, currentMode: currentMode, currentReversed: reversed, appState: appState)
        addSortItem(menu, title: "Name ↑ (A-Z)", mode: .name, reversed: false, currentMode: currentMode, currentReversed: reversed, appState: appState)
        addSortItem(menu, title: "Name ↓ (Z-A)", mode: .name, reversed: true, currentMode: currentMode, currentReversed: reversed, appState: appState)
        addSortItem(menu, title: "Size ↑ (Largest First)", mode: .size, reversed: false, currentMode: currentMode, currentReversed: reversed, appState: appState)
        addSortItem(menu, title: "Size ↓ (Smallest First)", mode: .size, reversed: true, currentMode: currentMode, currentReversed: reversed, appState: appState)
        addSortItem(menu, title: "Random", mode: .random, reversed: false, currentMode: currentMode, currentReversed: reversed, appState: appState)
        addSortItem(menu, title: "Custom", mode: .custom, reversed: false, currentMode: currentMode, currentReversed: reversed, appState: appState)

        popUp(menu, relativeTo: view)
    }

    static func showFilterMenu(appState: AppState, relativeTo view: NSView) {
        let menu = NSMenu()
        FilterPresetMenu.appendItems(to: menu, appState: appState) { title, handler in
            makeAction(title: title, handler: handler)
        }
        popUp(menu, relativeTo: view)
    }

    static func showFileCountMenu(appState: AppState, relativeTo view: NSView) {
        let bg = appState.backgroundImageRecognition
        let indexingModels = BackgroundImageRecognitionController.indexingAvailable(appState: appState)
        let clipOn = appState.config.bool(forKey: "background_clip_enabled", default: false) && indexingModels
        let thumbsOn = appState.config.bool(forKey: "background_clip_gather_thumbnails", default: true)
        let facesOn = appState.config.bool(forKey: "background_clip_extract_faces", default: false)
            && FaceRecognitionCapabilities.faceFeaturesAvailable(profile: appState.config.profilePaths)
            && FaceRecognitionCapabilities.facesUIEnabled(launchOptions: appState.launchOptions)
        guard indexingModels || thumbsOn || facesOn else { return }
        let menu = NSMenu()
        if indexingModels {
            let title = clipOn ? "Turn off Background CLIP/CNN Extracts" : "Turn on Background CLIP/CNN Extracts"
            menu.addItem(makeAction(title: title, handler: {
                bg.setEnabled(!clipOn)
            }))
        }
        if thumbsOn {
            menu.addItem(makeAction(title: "Turn off Idle Thumbnail Gather", handler: {
                bg.setGatherThumbnails(false)
            }))
        } else {
            menu.addItem(makeAction(title: "Turn on Idle Thumbnail Gather", handler: {
                bg.setGatherThumbnails(true)
            }))
        }
        if FaceRecognitionCapabilities.facesUIEnabled(launchOptions: appState.launchOptions),
           FaceRecognitionCapabilities.faceFeaturesAvailable(profile: appState.config.profilePaths) {
            if facesOn {
                menu.addItem(makeAction(title: "Turn off Idle Face Gather", handler: {
                    bg.setExtractFaces(false)
                }))
            } else {
                menu.addItem(makeAction(title: "Turn on Idle Face Gather", handler: {
                    bg.setExtractFaces(true)
                }))
            }
        }
        guard !menu.items.isEmpty else { return }
        popUp(menu, relativeTo: view)
    }

    static func showDateMenu(appState: AppState, relativeTo view: NSView) {
        let menu = NSMenu()
        let useExif = appState.config.useExifDate

        let fileDate = makeAction(title: "Always Use File Date", handler: {
            appState.setUseExifDate(false)
        })
        fileDate.state = useExif ? .off : .on
        menu.addItem(fileDate)

        let exifDate = makeAction(title: "Use EXIF Date if Available", handler: {
            appState.setUseExifDate(true)
        })
        exifDate.state = useExif ? .on : .off
        menu.addItem(exifDate)

        popUp(menu, relativeTo: view)
    }

    private static func addSortItem(
        _ menu: NSMenu,
        title: String,
        mode: SortMode,
        reversed: Bool,
        currentMode: SortMode,
        currentReversed: Bool,
        appState: AppState
    ) {
        let item = makeAction(title: title, handler: {
            appState.applySortMode(mode, reversed: reversed)
        })
        if mode == currentMode && reversed == currentReversed {
            item.state = .on
        }
        menu.addItem(item)
    }

    private static func makeAction(title: String, handler: @escaping () -> Void) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(StatusBarMenuHandler.invoke(_:)), keyEquivalent: "")
        item.target = StatusBarMenuHandler.shared
        item.tag = StatusBarMenuHandler.shared.register(handler)
        return item
    }

    private static func popUp(_ menu: NSMenu, relativeTo view: NSView) {
        let point = NSPoint(x: view.bounds.minX, y: view.bounds.maxY + 4)
        menu.popUp(positioning: nil, at: point, in: view)
    }

}

@MainActor
private final class StatusBarMenuHandler: NSObject {
    static let shared = StatusBarMenuHandler()
    private var handlers: [Int: () -> Void] = [:]
    private var nextID = 1

    func register(_ handler: @escaping () -> Void) -> Int {
        let id = nextID
        nextID += 1
        handlers[id] = handler
        return id
    }

    @objc func invoke(_ sender: NSMenuItem) {
        handlers[sender.tag]?()
        handlers.removeValue(forKey: sender.tag)
    }
}
