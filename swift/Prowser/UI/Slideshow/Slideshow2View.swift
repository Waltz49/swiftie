import AppKit
import SwiftUI

/// Panning slideshow (mode 2). Port of `slideshow2_manager.py` spline panning.
struct Slideshow2View: View {
    @Environment(AppState.self) private var appState

    @State private var slideIndex = 0
    @State private var loadedImage: NSImage?
    @State private var layoutMetrics: Slideshow2LayoutMetrics?
    @State private var labelPosition = CGPoint.zero
    @State private var splinePath: Slideshow2SplinePath?
    @State private var pathDistance: CGFloat = 0
    @State private var animationTimer: Timer?
    @State private var lastPanTickTime: CFAbsoluteTime?

    var body: some View {
        let images = slideshowImages()
        let enlargement = max(1.0, appState.config.double(forKey: "slideshow2_enlargement", default: 1.2))
        let highQuality = appState.config.bool(forKey: "slideshow2_high_quality_scaling", default: false)

        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                Color.black.ignoresSafeArea()

                if let loadedImage, let metrics = layoutMetrics {
                    Image(nsImage: loadedImage)
                        .resizable()
                        .interpolation(highQuality ? .high : .medium)
                        .frame(width: metrics.enlargedWidth, height: metrics.enlargedHeight, alignment: .topLeading)
                        .offset(x: labelPosition.x, y: labelPosition.y)
                } else {
                    Text("No images to show")
                        .foregroundStyle(.white.opacity(0.7))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .clipped()
            .onAppear {
                slideIndex = FileDataModel.resolvedIndex(
                    currentPath: appState.fileData.currentImagePath,
                    storedIndex: appState.fileData.currentIndex,
                    in: images
                )
                if appState.slideshow2ViewportSize != geometry.size {
                    appState.slideshow2ViewportSize = geometry.size
                }
                loadSlide(images: images, viewport: geometry.size, enlargement: enlargement)
                startPanAnimation()
            }
            .onChange(of: geometry.size) { _, newSize in
                if appState.slideshow2ViewportSize != newSize {
                    appState.slideshow2ViewportSize = newSize
                }
                rebuildSplinePath(viewport: newSize, enlargement: enlargement)
            }
            .onDisappear { stopPanAnimation() }
        }
        .onChange(of: appState.fileData.currentIndex) { _, newIndex in
            reloadSlideshow2Slide(fallbackIndex: newIndex)
        }
        .onChange(of: appState.fileData.currentImagePath) { _, _ in
            reloadSlideshow2Slide(fallbackIndex: slideIndex)
        }
        .onChange(of: enlargement) { _, newEnlargement in
            rebuildSplinePath(viewport: appState.slideshow2ViewportSize, enlargement: newEnlargement)
        }
        .onExitCommand { exitSlideshow() }
        .focusable()
    }

    @MainActor
    private func reloadSlideshow2Slide(fallbackIndex: Int) {
        let images = slideshowImages()
        slideIndex = FileDataModel.resolvedIndex(
            currentPath: appState.fileData.currentImagePath,
            storedIndex: fallbackIndex,
            in: images
        )
        let enl = max(1.0, appState.config.double(forKey: "slideshow2_enlargement", default: 1.2))
        loadSlide(images: images, viewport: appState.slideshow2ViewportSize, enlargement: enl)
    }

    @MainActor
    private func slideshowImages() -> [String] {
        SlideshowImageSource.images(appState: appState, sortMultiSelect: true)
    }

    @MainActor
    private func panSpeedPixelsPerSecond() -> CGFloat {
        CGFloat(appState.config.int(forKey: "slideshow2_speed", default: 8))
    }

    @MainActor
    private func loadSlide(images: [String], viewport: CGSize, enlargement: CGFloat) {
        guard !images.isEmpty else {
            loadedImage = nil
            layoutMetrics = nil
            splinePath = nil
            return
        }
        let clamped = max(0, min(slideIndex, images.count - 1))
        slideIndex = clamped
        let path = images[clamped]
        if loadedImage != nil,
           let currentPath = appState.fileData.currentImagePath,
           FileDataModel.pathsReferToSameFile(currentPath, path) {
            return
        }
        loadedImage = NSImage(contentsOf: URL(fileURLWithPath: path))
        appState.fileData.setCurrentImagePath(path)

        rebuildSplinePath(viewport: viewport, enlargement: enlargement)
    }

    @MainActor
    private func rebuildSplinePath(viewport: CGSize, enlargement: CGFloat, continuationScroll: CGPoint? = nil) {
        guard let loadedImage else {
            layoutMetrics = nil
            splinePath = nil
            return
        }
        let path = Slideshow2SplinePath.make(
            imageSize: loadedImage.size,
            viewport: viewport,
            enlargement: enlargement,
            continuationScroll: continuationScroll
        )
        splinePath = path
        layoutMetrics = path?.layoutMetrics
        pathDistance = 0
        applyLabelPositionForCurrentDistance()
    }

    @MainActor
    private func appendNextSplineSegment() {
        guard let loadedImage, let currentPath = splinePath else { return }
        let enlargement = max(1.0, appState.config.double(forKey: "slideshow2_enlargement", default: 1.2))
        let path = Slideshow2SplinePath.make(
            imageSize: loadedImage.size,
            viewport: appState.slideshow2ViewportSize,
            enlargement: enlargement,
            continuationScroll: currentPath.scrollAtEnd
        )
        splinePath = path
        layoutMetrics = path?.layoutMetrics
    }

    @MainActor
    private func applyLabelPositionForCurrentDistance() {
        guard let splinePath, layoutMetrics != nil else {
            labelPosition = .zero
            return
        }
        labelPosition = splinePath.labelOrigin(atDistance: pathDistance)
    }

    @MainActor
    private func startPanAnimation() {
        stopPanAnimation()
        lastPanTickTime = CFAbsoluteTimeGetCurrent()
        let timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { _ in
            MainActor.assumeIsolated {
                tickPanAnimation()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        animationTimer = timer
    }

    @MainActor
    private func stopPanAnimation() {
        animationTimer?.invalidate()
        animationTimer = nil
        lastPanTickTime = nil
    }

    @MainActor
    private func tickPanAnimation() {
        guard let initial = splinePath, initial.totalLength > 0 else { return }

        let now = CFAbsoluteTimeGetCurrent()
        let last = lastPanTickTime ?? now
        lastPanTickTime = now
        // Cap catch-up so a stalled main thread does not jump the image forward.
        let delta = CGFloat(min(max(0, now - last), 0.25))
        pathDistance += panSpeedPixelsPerSecond() * delta

        var active = initial
        while pathDistance >= active.totalLength {
            pathDistance -= active.totalLength
            appendNextSplineSegment()
            guard let next = splinePath, next.totalLength > 0 else {
                pathDistance = 0
                return
            }
            active = next
        }

        labelPosition = active.labelOrigin(atDistance: pathDistance)
    }

    @MainActor
    private func exitSlideshow() {
        stopPanAnimation()
        appState.fileData.setViewMode(.thumbnail)
    }
}