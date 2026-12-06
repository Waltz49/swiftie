import Foundation

/// Resolves which file paths a slideshow mode should display.
@MainActor
enum SlideshowImageSource {
    /// When several thumbnails are selected, optional sort matches classic/panning slideshow order.
    static func images(appState: AppState, sortMultiSelect: Bool) -> [String] {
        let selected = Array(appState.selection.selectedFiles)
        if selected.count > 1 {
            let displayed = Set(appState.fileData.displayedImages)
            let filtered = selected.filter { displayed.contains($0) }
            return sortMultiSelect ? filtered.sorted() : filtered
        }
        return appState.fileData.displayedImages
    }
}