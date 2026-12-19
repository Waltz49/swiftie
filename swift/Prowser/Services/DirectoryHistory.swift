import Foundation

/// Back/forward directory navigation. Port of `directory_history_handler.py` (simplified).
@MainActor
final class DirectoryHistory {
    struct Entry: Equatable {
        let directory: String?
        let currentPath: String?
        let index: Int
        let displayedImages: [String]
        let selectedFiles: [String]
        let viewMode: ViewMode
        let sortMode: String
        let sortReversed: Bool
        /// Python `state['presentation'] == 'reference_graph'`.
        var referenceGraphActive: Bool = false
        var referenceGraphFocusPath: String? = nil
        var specificFilesActive: Bool = false
        var duplicateSections: [DuplicateGroupPresentation.DuplicateSection] = []
    }

    /// Supplies the reference-graph presentation flags (owned by `AppState`) when capturing state.
    var referenceGraphStateProvider: (() -> (active: Bool, focusPath: String?))?
    var duplicateStateProvider: (() -> (specificFilesActive: Bool, duplicateSections: [DuplicateGroupPresentation.DuplicateSection]))?

    private var backward: [Entry] = []
    private var forward: [Entry] = []
    private let maxSize = 20

    var canGoBack: Bool { !backward.isEmpty }
    var canGoForward: Bool { !forward.isEmpty }

    func saveCurrent(fileData: FileDataModel, config: AppConfig, selection: SelectionModel) {
        guard fileData.currentDirectory != nil || !fileData.displayedImages.isEmpty else { return }
        let entry = entry(from: fileData, config: config, selection: selection)
        if backward.last == entry { return }
        backward.append(entry)
        if backward.count > maxSize {
            backward.removeFirst()
        }
        forward.removeAll()
    }

    func goBack(current: Entry) -> Entry? {
        guard let previous = backward.popLast() else { return nil }
        forward.append(current)
        return previous
    }

    func goForward(current: Entry) -> Entry? {
        guard let next = forward.popLast() else { return nil }
        backward.append(current)
        return next
    }

    func entry(from fileData: FileDataModel, config: AppConfig, selection: SelectionModel) -> Entry {
        let graphState = referenceGraphStateProvider?() ?? (active: false, focusPath: nil)
        let duplicateState = duplicateStateProvider?() ?? (specificFilesActive: false, duplicateSections: [])
        return Entry(
            directory: fileData.currentDirectory,
            currentPath: fileData.currentImagePath,
            index: fileData.currentIndex,
            displayedImages: fileData.displayedImages,
            selectedFiles: Array(selection.selectedFiles),
            viewMode: fileData.currentViewMode,
            sortMode: config.string(forKey: "sort_mode", default: SortMode.date.rawValue),
            sortReversed: config.bool(forKey: "sort_reversed", default: false),
            referenceGraphActive: graphState.active,
            referenceGraphFocusPath: graphState.focusPath,
            specificFilesActive: duplicateState.specificFilesActive,
            duplicateSections: duplicateState.duplicateSections
        )
    }

    struct DirectorySortSnapshot: Equatable {
        let sortMode: String
        let sortReversed: Bool
    }

    /// Newest pure-directory level on the back stack (skips specific-files / reference-graph entries).
    func sortFromNearestPureDirectoryLevel() -> DirectorySortSnapshot? {
        for entry in backward.reversed() {
            if entry.specificFilesActive || entry.referenceGraphActive { continue }
            guard entry.directory != nil else { continue }
            return DirectorySortSnapshot(sortMode: entry.sortMode, sortReversed: entry.sortReversed)
        }
        return nil
    }

    func applyEntry(_ entry: Entry, to fileData: FileDataModel) {
        if let path = entry.currentPath,
           FileDataModel.indexInDisplayedList(path: path, in: fileData.displayedImages) != nil {
            fileData.setCurrentImagePath(path)
            fileData.reconcileCurrentIndexWithPath()
            return
        }
        guard !fileData.displayedImages.isEmpty else { return }
        let fallback = FileDataModel.resolvedIndex(
            currentPath: nil,
            storedIndex: entry.index,
            in: fileData.displayedImages
        )
        fileData.setCurrentIndex(fallback)
    }

    /// Clears back/forward stacks. Returns number of entries removed.
    func clearAll() -> Int {
        let count = backward.count + forward.count
        backward.removeAll()
        forward.removeAll()
        return count
    }
}
