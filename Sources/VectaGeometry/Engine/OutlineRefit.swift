import CoreGraphics
import Foundation

/// Reduces a computed outline (a boolean or offset result) to fewer cubics without moving it by more than a tight
/// bound. Consecutive segments between corners are merged while one cubic with the run's own end tangents still
/// passes within the bound, so the anchors that remain sit where anchors were, smooth anchors keep their tangents
/// and every corner stays a corner. Straight runs merge only with collinear straight runs.
enum OutlineRefit {
    /// The longest run of segments one merge considers.
    static let maximumRun = 48

    static func refit(_ path: VectorPath, tolerance: Double, cornerAngle: Double) -> VectorPath {
        guard tolerance.isFinite, tolerance > 0 else { return path }
        return VectorPath(subpaths: path.subpaths.map { sub in
            guard sub.segmentCount > 1, sub.hasFiniteGeometry else { return sub }
            let merged = refit(sub, tolerance: tolerance, cornerAngle: cornerAngle)
            return merged.anchors.count < sub.anchors.count ? merged : sub
        })
    }

    private static func refit(_ sub: Subpath, tolerance: Double, cornerAngle: Double) -> Subpath {
        var segments = sub.segments.filter { !($0.isLine && $0.p0 == $0.p3) }
        let count = segments.count
        guard count > 1 else { return sub }
        func isCorner(_ i: Int) -> Bool {
            let incoming = segments[(i + count - 1) % count], outgoing = segments[i]
            return incoming.direction(atEnd: true).dot(outgoing.direction(atEnd: false)) < cos(cornerAngle)
        }
        // A closed contour starts at a corner when it has one, so no run wraps past its seam.
        if sub.isClosed, let first = (0..<count).first(where: isCorner), first > 0 {
            segments = Array(segments[first...] + segments[..<first])
        }
        var output: [CubicSegment] = []
        var i = 0
        while i < count {
            var best = segments[i], j = i
            while j + 1 < count, j + 1 - i < maximumRun, !isCornerAt(j + 1, segments, cornerAngle: cornerAngle),
                  let curve = merge(Array(segments[i...(j + 1)]), tolerance: tolerance) {
                best = curve
                j += 1
            }
            output.append(best)
            i = j + 1
        }
        var contour = CurveContour()
        for segment in output { contour.append(segment, corner: true) }
        var result = contour.subpath(closed: sub.isClosed)
        if !sub.isClosed, let first = sub.anchors.first, let last = sub.anchors.last {
            result.anchors[0].handleIn = first.handleIn
            result.anchors[result.anchors.count - 1].handleOut = last.handleOut
        }
        markSmoothAnchors(&result, cornerAngle: cornerAngle)
        return result
    }

    private static func isCornerAt(_ i: Int, _ segments: [CubicSegment], cornerAngle: Double) -> Bool {
        segments[i - 1].direction(atEnd: true).dot(segments[i].direction(atEnd: false)) < cos(cornerAngle)
    }

    /// One cubic standing in for a run of segments, or nil when none passes within `tolerance` of all of them.
    private static func merge(_ run: [CubicSegment], tolerance: Double) -> CubicSegment? {
        guard let head = run.first, let tail = run.last else { return nil }
        let lines = run.filter(\.isLine).count
        if lines == run.count {
            let chord = tail.p3.curveVector - head.p0.curveVector
            let direction = chord.unit
            guard direction != .zero else { return nil }
            for segment in run {
                let offset = segment.p3.curveVector - head.p0.curveVector
                guard abs(offset.cross(direction)) <= tolerance, segment.velocity(0).dot(direction) > 0 else { return nil }
            }
            return .straight(head.p0, tail.p3)
        }
        guard lines == 0 else { return nil }
        let perSegment = 12
        var samples: [CurveVector] = [head.p0.curveVector]
        var checks: [CurveVector] = []
        for segment in run {
            for k in 1...perSegment {
                samples.append(segment.point(at: Double(k) / Double(perSegment)).curveVector)
                checks.append(segment.point(at: (Double(k) - 0.5) / Double(perSegment)).curveVector)
            }
        }
        guard let curve = cubic(through: samples, start: head.direction(atEnd: false), end: -tail.direction(atEnd: true),
                                tolerance: tolerance) else { return nil }
        for point in checks where curve.nearest(to: point.curvePoint).distance > tolerance { return nil }
        return curve
    }

    /// One cubic through `samples` with fixed end tangents (`end` points back from the last sample), reparameterised
    /// a few times; nil when it still misses a sample by more than `tolerance`.
    static func cubic(through samples: [CurveVector], start: CurveVector, end: CurveVector,
                      tolerance: Double) -> CubicSegment? {
        guard samples.count > 2, start != .zero, end != .zero else { return nil }
        var parameters = [0.0]
        for k in 1..<samples.count { parameters.append(parameters[k - 1] + (samples[k] - samples[k - 1]).magnitude) }
        guard let total = parameters.last, total > 0 else { return nil }
        for k in parameters.indices { parameters[k] /= total }
        var best: CubicSegment?
        samples.withUnsafeBufferPointer { points in
            for _ in 0..<6 {
                let curve = parameters.withUnsafeBufferPointer {
                    FitEngine.leastSquares(points, $0, from: 0, to: samples.count - 1, start: start, end: end)
                }
                var error = 0.0
                for k in 1..<(samples.count - 1) {
                    error = max(error, (curve.point(at: parameters[k]).curveVector - samples[k]).magnitude)
                }
                if error <= tolerance { best = curve; return }
                for k in 1..<(samples.count - 1) {
                    let t = parameters[k]
                    let difference = curve.point(at: t).curveVector - samples[k]
                    let v = curve.velocity(t), denominator = v.dot(v) + difference.dot(curve.acceleration(t))
                    guard denominator > 0 else { continue }
                    let next = t - difference.dot(v) / denominator
                    if next > parameters[k - 1], next < parameters[k + 1], next.isFinite { parameters[k] = next }
                }
            }
        }
        return best
    }

    /// Anchors where the outline's tangent continues (a straight side running into an arc included) are smooth;
    /// the rest are corners.
    static func markSmoothAnchors(_ sub: inout Subpath, cornerAngle: Double) {
        let count = sub.anchors.count
        for i in 0..<count where sub.isClosed || (i > 0 && i < count - 1) {
            let incoming = sub.segment(at: (i + count - 1) % count), outgoing = sub.segment(at: i)
            let smooth = incoming.direction(atEnd: true).dot(outgoing.direction(atEnd: false)) >= cos(cornerAngle)
            sub.anchors[i].kind = smooth ? .smooth : .corner
        }
    }
}
