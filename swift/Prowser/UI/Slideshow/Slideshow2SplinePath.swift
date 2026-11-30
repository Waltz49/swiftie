import CoreGraphics
import Foundation

/// Scaling matching `slideshow2_manager.show_slideshow2_image`.
struct Slideshow2LayoutMetrics: Sendable {
    let viewport: CGSize
    let enlargedWidth: CGFloat
    let enlargedHeight: CGFloat

    var maxPanX: CGFloat { max(0, enlargedWidth - viewport.width) }
    var maxPanY: CGFloat { max(0, enlargedHeight - viewport.height) }

    func labelOrigin(scroll: CGPoint) -> CGPoint {
        if maxPanX <= 0, maxPanY <= 0 {
            return CGPoint(
                x: (viewport.width - enlargedWidth) / 2,
                y: (viewport.height - enlargedHeight) / 2
            )
        }
        return CGPoint(x: -scroll.x, y: -scroll.y)
    }

    func centerScroll() -> CGPoint {
        CGPoint(x: maxPanX * 0.5, y: maxPanY * 0.5)
    }

    static func make(imageSize: CGSize, viewport: CGSize, enlargement: CGFloat) -> Slideshow2LayoutMetrics? {
        guard imageSize.width > 0, imageSize.height > 0,
              viewport.width > 0, viewport.height > 0 else { return nil }

        let widthScale = (viewport.width * 1.5) / imageSize.width
        let heightScale = (viewport.height * 1.5) / imageSize.height
        let baseScale = max(widthScale, heightScale)
        let minScale = max(1.5 * viewport.width / imageSize.width, 1.5 * viewport.height / imageSize.height)
        let targetScale = max(baseScale * enlargement, minScale)
        let enlargedWidth = imageSize.width * targetScale
        let enlargedHeight = imageSize.height * targetScale

        return Slideshow2LayoutMetrics(
            viewport: viewport,
            enlargedWidth: enlargedWidth,
            enlargedHeight: enlargedHeight
        )
    }
}

private struct Slideshow2PanBounds: Sendable {
    let maxPanX: CGFloat
    let maxPanY: CGFloat
    let edgeMargin: CGFloat

    init(metrics: Slideshow2LayoutMetrics) {
        maxPanX = metrics.maxPanX
        maxPanY = metrics.maxPanY
        let span = max(maxPanX, maxPanY)
        edgeMargin = span > 1 ? min(6, span * 0.01) : 0
    }

    var hasPan: Bool { maxPanX > 0 || maxPanY > 0 }

    func controlXRange() -> ClosedRange<CGFloat> {
        if maxPanX <= 0 { return 0...0 }
        if maxPanX <= edgeMargin * 2 { return 0...maxPanX }
        return edgeMargin...(maxPanX - edgeMargin)
    }

    func controlYRange() -> ClosedRange<CGFloat> {
        if maxPanY <= 0 { return 0...0 }
        if maxPanY <= edgeMargin * 2 { return 0...maxPanY }
        return edgeMargin...(maxPanY - edgeMargin)
    }

    func isLegalScroll(_ point: CGPoint, slack: CGFloat = 0.25) -> Bool {
        let xOK = maxPanX <= 0
            ? abs(point.x) <= slack
            : point.x >= -slack && point.x <= maxPanX + slack
        let yOK = maxPanY <= 0
            ? abs(point.y) <= slack
            : point.y >= -slack && point.y <= maxPanY + slack
        return xOK && yOK
    }
}

struct Slideshow2SplinePath: Sendable {
    let bakedScrollPoints: [CGPoint]
    let arcLengths: [CGFloat]
    let totalLength: CGFloat
    let layoutMetrics: Slideshow2LayoutMetrics

    static func make(
        imageSize: CGSize,
        viewport: CGSize,
        enlargement: CGFloat,
        continuationScroll: CGPoint? = nil
    ) -> Slideshow2SplinePath? {
        guard let metrics = Slideshow2LayoutMetrics.make(
            imageSize: imageSize,
            viewport: viewport,
            enlargement: enlargement
        ) else { return nil }

        let panBounds = Slideshow2PanBounds(metrics: metrics)
        guard panBounds.hasPan else {
            let center = metrics.centerScroll()
            return Slideshow2SplinePath(
                bakedScrollPoints: [center],
                arcLengths: [0],
                totalLength: 0,
                layoutMetrics: metrics
            )
        }

        let continuation = continuationScroll.map { scroll in
            CGPoint(
                x: scroll.x.clamped(to: panBounds.maxPanX > 0 ? 0...panBounds.maxPanX : 0...0),
                y: scroll.y.clamped(to: panBounds.maxPanY > 0 ? 0...panBounds.maxPanY : 0...0)
            )
        }

        for attempt in 0..<48 {
            let useShortSteps = attempt > 20
            let controlPoints = cinematicControlPoints(
                bounds: panBounds,
                shortSteps: useShortSteps,
                continueFrom: continuation
            )
            let evaluator: ([CGPoint], CGFloat) -> CGPoint = attempt.isMultiple(of: 2)
                ? catmullRomUniform
                : catmullRomCentripetal
            if let baked = bakeSplinePath(
                controlPoints: controlPoints,
                panBounds: panBounds,
                samples: 1_200,
                evaluate: evaluator,
                anchorStart: continuation
            ) {
                return Slideshow2SplinePath(
                    bakedScrollPoints: baked.points,
                    arcLengths: baked.lengths,
                    totalLength: baked.total,
                    layoutMetrics: metrics
                )
            }
        }

        if let continuation {
            let xRange = panBounds.controlXRange()
            let yRange = panBounds.controlYRange()
            let end = CGPoint(x: CGFloat.random(in: xRange), y: CGFloat.random(in: yRange))
            if let baked = arcLengths(for: [continuation, end], minLength: 1) {
                return Slideshow2SplinePath(
                    bakedScrollPoints: baked.points,
                    arcLengths: baked.lengths,
                    totalLength: baked.total,
                    layoutMetrics: metrics
                )
            }
        }

        let baked = fullRangeLissajousPath(metrics: metrics, samples: 600)
        return Slideshow2SplinePath(
            bakedScrollPoints: baked.points,
            arcLengths: baked.lengths,
            totalLength: baked.total,
            layoutMetrics: metrics
        )
    }

    var scrollAtEnd: CGPoint {
        bakedScrollPoints.last ?? layoutMetrics.centerScroll()
    }

    func labelOrigin(atDistance distance: CGFloat) -> CGPoint {
        layoutMetrics.labelOrigin(scroll: scrollPosition(atDistance: distance))
    }

    // MARK: - Control points (Python-style, full pan interior)

    private static func cinematicControlPoints(
        bounds: Slideshow2PanBounds,
        shortSteps: Bool,
        continueFrom: CGPoint?
    ) -> [CGPoint] {
        let xRange = bounds.controlXRange()
        let yRange = bounds.controlYRange()
        let span = max(bounds.maxPanX, bounds.maxPanY, 1)
        let minDist: CGFloat = shortSteps ? min(28, span * 0.07) : min(40, span * 0.05)
        let numPoints = shortSteps ? 17 : 11
        let maxStep = max(28, max(xRange.upperBound - xRange.lowerBound, yRange.upperBound - yRange.lowerBound) * (shortSteps ? 0.12 : 0.16))

        if let continueFrom {
            var points: [CGPoint] = [continueFrom]
            var current = continueFrom
            for _ in 1..<numPoints {
                var placed = false
                for _ in 0..<20 {
                    let angle = CGFloat.random(in: 0...(2 * .pi))
                    let dist = CGFloat.random(in: maxStep * 0.45...maxStep)
                    let candidate = CGPoint(
                        x: (current.x + cos(angle) * dist).clamped(to: xRange),
                        y: (current.y + sin(angle) * dist).clamped(to: yRange)
                    )
                    guard hypot(candidate.x - current.x, candidate.y - current.y) >= maxStep * 0.15 else { continue }
                    points.append(candidate)
                    current = candidate
                    placed = true
                    break
                }
                if !placed {
                    let candidate = CGPoint(x: CGFloat.random(in: xRange), y: CGFloat.random(in: yRange))
                    points.append(candidate)
                    current = candidate
                }
            }
            while points.count < 4, let first = points.first {
                points.append(first)
            }
            return points
        }

        var seeds: [CGPoint] = [
            CGPoint(x: xRange.lowerBound, y: yRange.lowerBound),
            CGPoint(x: xRange.upperBound, y: yRange.lowerBound),
            CGPoint(x: xRange.upperBound, y: yRange.upperBound),
            CGPoint(x: xRange.lowerBound, y: yRange.upperBound),
            CGPoint(x: (xRange.lowerBound + xRange.upperBound) * 0.5, y: yRange.lowerBound),
            CGPoint(x: (xRange.lowerBound + xRange.upperBound) * 0.5, y: yRange.upperBound),
            CGPoint(x: xRange.lowerBound, y: (yRange.lowerBound + yRange.upperBound) * 0.5),
            CGPoint(x: xRange.upperBound, y: (yRange.lowerBound + yRange.upperBound) * 0.5),
        ]

        for _ in 0..<(numPoints - seeds.count) {
            var placed = false
            for _ in 0..<24 {
                let candidate = CGPoint(
                    x: CGFloat.random(in: xRange),
                    y: CGFloat.random(in: yRange)
                )
                if seeds.allSatisfy({ hypot($0.x - candidate.x, $0.y - candidate.y) >= minDist }) {
                    seeds.append(candidate)
                    placed = true
                    break
                }
            }
            if !placed {
                seeds.append(CGPoint(x: CGFloat.random(in: xRange), y: CGFloat.random(in: yRange)))
            }
        }

        seeds.shuffle()
        var points = Array(seeds.prefix(numPoints))
        while points.count < 4, let first = points.first {
            points.append(first)
        }
        return points
    }

    // MARK: - Bake

    private static func bakeSplinePath(
        controlPoints: [CGPoint],
        panBounds: Slideshow2PanBounds,
        samples: Int,
        evaluate: ([CGPoint], CGFloat) -> CGPoint,
        anchorStart: CGPoint? = nil
    ) -> (points: [CGPoint], lengths: [CGFloat], total: CGFloat)? {
        guard samples >= 4, controlPoints.count >= 4 else { return nil }
        var points: [CGPoint] = []
        points.reserveCapacity(samples)
        for i in 0..<samples {
            let t = CGFloat(i) / CGFloat(samples - 1)
            let raw = evaluate(controlPoints, t)
            guard panBounds.isLegalScroll(raw) else { return nil }
            points.append(raw)
        }
        if let anchorStart {
            if hypot(points[0].x - anchorStart.x, points[0].y - anchorStart.y) > 1.5 {
                points.insert(anchorStart, at: 0)
            } else {
                points[0] = anchorStart
            }
        }
        return arcLengths(for: points, minLength: 20)
    }

    /// Analytic loop covering nearly all of `[0, maxPan]` on both axes — no clamping.
    private static func fullRangeLissajousPath(
        metrics: Slideshow2LayoutMetrics,
        samples: Int
    ) -> (points: [CGPoint], lengths: [CGFloat], total: CGFloat) {
        var points: [CGPoint] = []
        points.reserveCapacity(samples)
        for i in 0..<samples {
            let phase = CGFloat(i) / CGFloat(samples - 1) * 2 * .pi
            let x: CGFloat = metrics.maxPanX > 0
                ? metrics.maxPanX * (0.5 + 0.5 * sin(phase))
                : 0
            let y: CGFloat = metrics.maxPanY > 0
                ? metrics.maxPanY * (0.5 + 0.5 * sin(phase * 1.17 + 0.6))
                : 0
            points.append(CGPoint(x: x, y: y))
        }
        return arcLengths(for: points, minLength: 1) ?? (
            points: [metrics.centerScroll()],
            lengths: [0],
            total: 0
        )
    }

    private static func arcLengths(
        for points: [CGPoint],
        minLength: CGFloat
    ) -> (points: [CGPoint], lengths: [CGFloat], total: CGFloat)? {
        guard points.count >= 2 else { return nil }
        var lengths: [CGFloat] = [0]
        var total: CGFloat = 0
        for i in 1..<points.count {
            total += hypot(points[i].x - points[i - 1].x, points[i].y - points[i - 1].y)
            lengths.append(total)
        }
        guard total >= minLength else { return nil }
        return (points: points, lengths: lengths, total: total)
    }

    private func scrollPosition(atDistance distance: CGFloat) -> CGPoint {
        let points = bakedScrollPoints
        guard totalLength > 0, points.count >= 2, arcLengths.count == points.count else {
            return layoutMetrics.centerScroll()
        }

        let clampedDistance = distance.clamped(to: 0...totalLength)
        if clampedDistance <= 0 { return points[0] }
        if clampedDistance >= totalLength { return points[points.count - 1] }

        var lo = 0
        var hi = arcLengths.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if arcLengths[mid] < clampedDistance {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        let idx = min(max(1, lo), points.count - 1)
        let d0 = arcLengths[idx - 1]
        let d1 = arcLengths[idx]
        let t: CGFloat = d1 == d0 ? 0 : (clampedDistance - d0) / (d1 - d0)
        let a = points[idx - 1]
        let b = points[idx]
        return CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
    }

    /// Python `slideshow2_manager._catmull_rom_eval`.
    private static func catmullRomUniform(_ points: [CGPoint], t: CGFloat) -> CGPoint {
        let n = points.count - 1
        guard n > 0 else { return points.first ?? .zero }
        let segment = t * CGFloat(n)
        let idx = min(max(0, Int(segment)), n - 1)
        let localT = segment - CGFloat(idx)
        let i0 = max(0, idx - 1)
        let i1 = idx
        let i2 = min(n, idx + 1)
        let i3 = min(n, idx + 2)
        let p0 = points[i0], p1 = points[i1], p2 = points[i2], p3 = points[i3]
        let t2 = localT * localT
        let t3 = t2 * localT
        let x =
            (-0.5 * t3 + t2 - 0.5 * localT) * p0.x
            + (1.5 * t3 - 2.5 * t2 + 1) * p1.x
            + (-1.5 * t3 + 2 * t2 + 0.5 * localT) * p2.x
            + (0.5 * t3 - 0.5 * t2) * p3.x
        let y =
            (-0.5 * t3 + t2 - 0.5 * localT) * p0.y
            + (1.5 * t3 - 2.5 * t2 + 1) * p1.y
            + (-1.5 * t3 + 2 * t2 + 0.5 * localT) * p2.y
            + (0.5 * t3 - 0.5 * t2) * p3.y
        return CGPoint(x: x, y: y)
    }

    private static func catmullRomCentripetal(_ points: [CGPoint], t: CGFloat) -> CGPoint {
        let n = points.count - 1
        guard n > 0 else { return points.first ?? .zero }
        let scaled = t * CGFloat(n)
        let seg = min(max(0, Int(scaled)), n - 1)
        let localT = scaled - CGFloat(seg)
        let i0 = max(0, seg - 1)
        let i1 = seg
        let i2 = min(n, seg + 1)
        let i3 = min(n, seg + 2)
        return centripetalSegment(points[i0], points[i1], points[i2], points[i3], localT: localT, alpha: 0.5)
    }

    private static func centripetalSegment(
        _ p0: CGPoint, _ p1: CGPoint, _ p2: CGPoint, _ p3: CGPoint,
        localT: CGFloat, alpha: CGFloat
    ) -> CGPoint {
        func chord(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
            pow(hypot(b.x - a.x, b.y - a.y), alpha)
        }
        let d01 = max(chord(p0, p1), 0.0001)
        let d12 = max(chord(p1, p2), 0.0001)
        let d23 = max(chord(p2, p3), 0.0001)
        let t0: CGFloat = 0
        let t1 = t0 + d01
        let t2 = t1 + d12
        let t3 = t2 + d23
        let t = t1 + localT * (t2 - t1)
        let a1 = CGPoint(
            x: (t1 - t) / (t1 - t0) * p0.x + (t - t0) / (t1 - t0) * p1.x,
            y: (t1 - t) / (t1 - t0) * p0.y + (t - t0) / (t1 - t0) * p1.y
        )
        let a2 = CGPoint(
            x: (t2 - t) / (t2 - t1) * p1.x + (t - t1) / (t2 - t1) * p2.x,
            y: (t2 - t) / (t2 - t1) * p1.y + (t - t1) / (t2 - t1) * p2.y
        )
        let a3 = CGPoint(
            x: (t3 - t) / (t3 - t2) * p2.x + (t - t2) / (t3 - t2) * p3.x,
            y: (t3 - t) / (t3 - t2) * p2.y + (t - t2) / (t3 - t2) * p3.y
        )
        let b1 = CGPoint(
            x: (t2 - t) / (t2 - t0) * a1.x + (t - t0) / (t2 - t0) * a2.x,
            y: (t2 - t) / (t2 - t0) * a1.y + (t - t0) / (t2 - t0) * a2.y
        )
        let b2 = CGPoint(
            x: (t3 - t) / (t3 - t1) * a2.x + (t - t1) / (t3 - t1) * a3.x,
            y: (t3 - t) / (t3 - t1) * a2.y + (t - t1) / (t3 - t1) * a3.y
        )
        return CGPoint(
            x: (t2 - t) / (t2 - t1) * b1.x + (t - t1) / (t2 - t1) * b2.x,
            y: (t2 - t) / (t2 - t1) * b1.y + (t - t1) / (t2 - t1) * b2.y
        )
    }
}

private extension CGFloat {
    func clamped(to range: ClosedRange<CGFloat>) -> CGFloat {
        Swift.min(range.upperBound, Swift.max(range.lowerBound, self))
    }
}