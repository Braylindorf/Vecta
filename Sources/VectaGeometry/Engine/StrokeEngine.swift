import CoreGraphics
import Foundation

enum StrokeEngine {
    static func outline(of path: VectorPath, stroke: StrokeGeometry) -> VectorPath {
        guard stroke.width.isFinite, stroke.width > 0 else { return VectorPath() }
        let profile = StrokeProfile(stroke)
        guard profile.hasWidth else { return VectorPath() }
        var contours: [Subpath] = []
        for sub in path.subpaths where sub.hasFiniteGeometry {
            guard let first = sub.anchors.first else { continue }
            if stroke.dashes.isEmpty && !profile.varies {
                var run = Run(stroke: stroke)
                for i in 0..<sub.segmentCount {
                    append(sub.segment(at: i), from: 0, to: 0, length: 0, profile: profile,
                           run: &run, output: &contours)
                }
                if run.first == nil {
                    let point = first.point.curveVector
                    let section = StrokeSection(center: point, direction: CurveVector(1, 0), radii: profile.sample(at: 0, length: 0).radius)
                    dot(section, cap: stroke.cap, output: &contours)
                } else {
                    run.finish(closed: sub.isClosed, output: &contours)
                }
                continue
            }

            let measure = SubpathMeasure(sub)
            let length = measure.length
            guard length.isFinite else { continue }
            var dashes = StrokeDashes.runs(length: length, pattern: stroke.dashes, phase: stroke.dashPhase)
            let stops = profile.breakpoints(length: length)
            // A dash crossing the closed seam is one run, with a join at the seam and caps
            // only at the two gap boundaries.
            if sub.isClosed, length > 0, dashes.count > 1,
               dashes.first?.start == 0, dashes.last?.end == length {
                let tail = dashes.removeLast()
                let head = dashes.removeFirst()
                if tail.end > tail.start && head.end > head.start {
                    var run = Run(stroke: stroke)
                    append(tail, on: measure, stops: stops, profile: profile, run: &run, output: &contours)
                    append(head, on: measure, stops: stops, profile: profile, run: &run, output: &contours)
                    run.finish(closed: false, output: &contours)
                } else {
                    // Zero-length dashes at the seam are covered by the positive-length run.
                    dashes.insert(tail.end > tail.start ? tail : head, at: 0)
                }
            }
            for dash in dashes {
                guard dash.end > dash.start else {
                    if let hit = measure.location(at: dash.start, index: 0) {
                        var direction = CurveVector(1, 0)
                        if sub.segmentCount > 0 {
                            let curve = sub.segment(at: hit.segment)
                            let v = curve.velocity(hit.t).unit
                            if v != .zero { direction = v }
                            else {
                                let tangent = curve.direction(atEnd: hit.t == 1)
                                if tangent != .zero { direction = tangent }
                            }
                        }
                        let section = StrokeSection(center: hit.point.curveVector, direction: direction,
                                                    radii: profile.sample(at: dash.start, length: length).radius)
                        dot(section, cap: stroke.cap, output: &contours)
                    }
                    continue
                }
                var run = Run(stroke: stroke)
                append(dash, on: measure, stops: stops, profile: profile, run: &run, output: &contours)
                run.finish(closed: sub.isClosed && dash.start == 0 && dash.end == length, output: &contours)
            }
        }
        return VectorPath(subpaths: contours)
    }

    static func offset(_ path: VectorPath, by distance: Double, join: LineJoin, miterLimit: Double) -> VectorPath {
        guard distance.isFinite else { return path }
        return OffsetEngine.offset(path, by: distance, join: join, miterLimit: miterLimit)
    }

    private static func append(_ dash: StrokeDash, on measure: SubpathMeasure, stops: [Double], profile: StrokeProfile,
                               run: inout Run, output: inout [Subpath]) {
        let length = measure.length
        var stop = stops.partitioningIndex { $0 > dash.start }
        for i in measure.segmentIndex(at: dash.start)...measure.segmentIndex(at: dash.end) {
            let a = max(dash.start, measure.distances[i]), b = min(dash.end, measure.distances[i + 1])
            guard b > a else { continue }
            let segment = measure.subpath.segment(at: i)
            var start = a, t0 = measure.parameter(at: a, on: i)
            while stop < stops.count, stops[stop] < b {
                let next = stops[stop]
                let t1 = measure.parameter(at: next, on: i)
                append(segment.portion(from: t0, to: t1), from: start, to: next, length: length,
                       profile: profile, run: &run, output: &output)
                t0 = t1
                start = next
                stop += 1
            }
            if stop < stops.count, stops[stop] == b { stop += 1 }
            let t1 = measure.parameter(at: b, on: i)
            append(segment.portion(from: t0, to: t1), from: start, to: b, length: length,
                   profile: profile, run: &run, output: &output)
        }
    }

    private static func append(_ segment: CubicSegment, from start: Double, to end: Double, length: Double,
                               profile: StrokeProfile, run: inout Run, output: inout [Subpath]) {
        let scale = segment.controlBox.extent
        guard scale > 0, scale.isFinite else { return }
        let (a, b, c) = segment.powerBasis
        let axis = abs(a.x) + abs(b.x) + abs(c.x) >= abs(a.y) + abs(b.y) + abs(c.y) ? 0 : 1
        let roots = CurveEngine.extrema(segment, axis: axis)
        var low = 0.0, distance = start
        for i in 0...roots.count {
            let high = i == roots.count ? 1 : roots[i]
            guard high > low + 1e-12,
                  high == 1 || segment.velocity(high).magnitude < scale * 1e-5 else { continue }
            let curve = segment.portion(from: low, to: high)
            let next = high == 1 ? end : (profile.varies ? start + CurveEngine.arcLength(segment, to: high) : start)
            let rail = StrokeRail(curve: curve, profile: profile, pathLength: length, startDistance: distance, endDistance: next)
            run.append(rail, output: &output)
            low = high
            distance = next
        }
    }

    private struct Run {
        var stroke: StrokeGeometry
        var first: StrokeSection?
        var last: StrokeSection?
        var strip = StrokeStrip()

        mutating func append(_ rail: StrokeRail, output: inout [Subpath]) {
            let start = rail.section(at: 0)
            guard start.direction != .zero, start.radii.x.isFinite, start.radii.y.isFinite else { return }
            if let previous = last {
                if previous.direction.dot(start.direction) < 1 - 1e-12
                    || previous.left != start.left || previous.right != start.right {
                    strip.finish(into: &output)
                    join(previous, start, stroke: stroke, output: &output)
                }
            } else {
                first = start
            }
            rail.append(to: &strip, output: &output)
            last = rail.section(at: 1)
        }

        mutating func finish(closed: Bool, output: inout [Subpath]) {
            strip.finish(into: &output)
            guard let first, let last else { return }
            if closed {
                join(last, first, stroke: stroke, output: &output)
            } else if stroke.cap != .butt {
                cap(first, atStart: true, style: stroke.cap, output: &output)
                cap(last, atStart: false, style: stroke.cap, output: &output)
            }
        }
    }

    private static func join(_ a: StrokeSection, _ b: StrokeSection, stroke: StrokeGeometry, output: inout [Subpath]) {
        let cross = a.direction.cross(b.direction)
        let dot = a.direction.dot(b.direction)
        guard abs(cross) > 1e-12 || dot < 0 else { return }
        let positive = cross >= -1e-12
        let start = positive ? a.left : a.right, end = positive ? b.left : b.right
        let center = a.center
        var contour = CurveContour()
        contour.append(.straight(center.curvePoint, start.curvePoint))
        switch stroke.join {
        case .round:
            let turn = dot < 0 && abs(cross) <= 1e-12 ? .pi : atan2(cross, dot)
            CircularArc.append(from: start, to: end, around: center, sweep: turn, into: &contour)
        case .miter:
            let width = max((start - center).magnitude, (end - center).magnitude)
            if let hit = CurveEngine.lineParameters(start, a.direction, end, b.direction),
               hit.first >= 0, hit.second <= 0 {
                let point = start + hit.first * a.direction
                if (point - center).magnitude <= max(1, stroke.miterLimit) * width {
                    contour.appendLine(to: point.curvePoint)
                }
            }
            contour.appendLine(to: end.curvePoint)
        case .bevel:
            contour.appendLine(to: end.curvePoint)
        }
        appendPositive(contour, to: &output)
    }

    private static func cap(_ section: StrokeSection, atStart: Bool, style: LineCap, output: inout [Subpath]) {
        let a = atStart ? section.right : section.left, b = atStart ? section.left : section.right
        let radius = (section.radii.x + section.radii.y) / 2
        guard radius > 0 else { return }
        let center = a + (b - a) / 2
        var contour = CurveContour()
        switch style {
        case .butt:
            return
        case .round:
            CircularArc.append(from: a, to: b, around: center, sweep: .pi, into: &contour)
        case .square:
            let advance = (atStart ? -radius : radius) * section.direction
            contour.append(.straight(a.curvePoint, (a + advance).curvePoint))
            contour.appendLine(to: (b + advance).curvePoint)
            contour.appendLine(to: b.curvePoint)
        }
        appendPositive(contour, to: &output)
    }

    private static func dot(_ section: StrokeSection, cap style: LineCap, output: inout [Subpath]) {
        guard style != .butt else { return }
        cap(section, atStart: true, style: style, output: &output)
        cap(section, atStart: false, style: style, output: &output)
    }
}

private extension Array where Element == Double {
    func partitioningIndex(where predicate: (Double) -> Bool) -> Int {
        var low = 0, high = count
        while low < high {
            let mid = (low + high) / 2
            if predicate(self[mid]) { high = mid } else { low = mid + 1 }
        }
        return low
    }
}
