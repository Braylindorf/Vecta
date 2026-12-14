import CoreGraphics
import Foundation

/// Offset Path. Each segment's exact offset curve is fitted with as few cubics as a tight bound allows (one per
/// segment on circles and rounded rectangles), corners get the requested join, and the result is checked before it
/// is used: contours must not cross themselves or each other and every point must sit at the offset distance from
/// the original. When that fails (an inset that pinches a shape apart, a hole that closes), the area is built with
/// booleans instead and its outline refitted to the same bound, keeping every real corner.
enum OffsetEngine {
    static func offset(_ path: VectorPath, by distance: Double, join: LineJoin, miterLimit: Double) -> VectorPath {
        let tolerance = Self.tolerance(for: distance)
        if let direct = direct(path, by: distance, join: join, miterLimit: miterLimit, tolerance: tolerance) {
            return direct
        }
        let fill = path.normalized()
        let band = StrokeEngine.outline(of: fill, stroke: StrokeGeometry(width: abs(distance) * 2, join: join,
                                                                         miterLimit: miterLimit))
        let area = fill.combined(with: band, distance > 0 ? .union : .difference)
        return OutlineRefit.refit(area, tolerance: tolerance, cornerAngle: cornerAngle)
    }

    /// The fitting bound: a fraction of the offset, never coarser than 0.005 pt nor finer than 0.0005 pt.
    static func tolerance(for distance: Double) -> Double { min(0.005, max(0.0005, abs(distance) * 5e-4)) }

    /// Tangent turns at an anchor smaller than this are smooth joins, larger ones corners.
    static let cornerAngle = 0.5 * Double.pi / 180

    // MARK: Direct offset

    private static func direct(_ path: VectorPath, by distance: Double, join: LineJoin, miterLimit: Double,
                               tolerance: Double) -> VectorPath? {
        let contours = path.subpaths.filter { $0.segmentCount > 0 }
        guard !contours.isEmpty, contours.allSatisfy({ $0.isClosed && $0.hasFiniteGeometry }),
              isSimple(contours) else { return nil }
        var output: [Subpath] = []
        for contour in contours {
            guard let side = outwardSide(of: contour, in: path),
                  let offset = offsetContour(contour, by: distance * side, join: join, miterLimit: miterLimit,
                                             tolerance: tolerance) else { return nil }
            output.append(offset)
        }
        guard isSimple(output) else { return nil }
        let result = VectorPath(subpaths: output)
        guard staysAtDistance(result, from: path, distance: abs(distance), tolerance: tolerance) else { return nil }
        return result
    }

    /// +1 when the filled side is to the right of travel (so the offset grows along the left normal), -1 when it is
    /// to the left, nil when both or neither side is filled.
    private static func outwardSide(of contour: Subpath, in path: VectorPath) -> Double? {
        guard let segment = contour.segments.max(by: { $0.length < $1.length }) else { return nil }
        let t = segment.parameter(atDistance: segment.length / 2)
        let direction = segment.velocity(t).unit
        guard direction != .zero else { return nil }
        let probe = max(segment.controlBox.extent, 1) * 1e-6
        let point = segment.point(at: t).curveVector
        let left = path.contains((point + probe * direction.leftNormal).curvePoint)
        let right = path.contains((point - probe * direction.leftNormal).curvePoint)
        guard left != right else { return nil }
        return right ? 1 : -1
    }

    /// The offset of one contour along its left normal by `distance` (negative offsets to the right).
    private static func offsetContour(_ contour: Subpath, by distance: Double, join: LineJoin, miterLimit: Double,
                                      tolerance: Double) -> Subpath? {
        let segments = contour.segments.filter { $0.p0 != $0.p3 || !$0.isLine }
        guard segments.count > 1 else { return nil }
        var pieces: [[CubicSegment]] = []
        for segment in segments {
            var fitted: [CubicSegment] = []
            guard offsetCurve(segment, by: distance, tolerance: tolerance, depth: 0, into: &fitted) else { return nil }
            pieces.append(fitted)
        }
        var joins = [[CubicSegment]](repeating: [], count: segments.count)
        for i in segments.indices {
            let j = (i + 1) % segments.count
            var end = pieces[i], start = pieces[j]
            guard let joint = joinPieces(after: segments[i], before: segments[j], end: &end, start: &start,
                                         distance: distance, join: join, miterLimit: miterLimit) else { return nil }
            pieces[i] = end
            pieces[j] = start
            joins[i] = joint
        }
        var curves: [CubicSegment] = []
        for i in segments.indices { curves += pieces[i] + joins[i] }
        return assemble(mergingCollinear(curves))
    }

    /// Fits the exact offset of `segment` with cubics that keep its end tangents, splitting until each is within
    /// `tolerance`. Fails where the offset reverses direction (a cusp: the curvature radius is below the offset).
    private static func offsetCurve(_ segment: CubicSegment, by distance: Double, tolerance: Double, depth: Int,
                                    into output: inout [CubicSegment]) -> Bool {
        let start = segment.direction(atEnd: false), end = segment.direction(atEnd: true)
        guard start != .zero, end != .zero else { return false }
        if segment.isLine {
            let shift = distance * start.leftNormal
            output.append(.straight((segment.p0.curveVector + shift).curvePoint, (segment.p3.curveVector + shift).curvePoint))
            return true
        }
        let count = 32
        var samples: [CurveVector] = []
        var middles: [CurveVector] = []
        samples.reserveCapacity(count + 1)
        func offsetPoint(_ t: Double) -> CurveVector? {
            var direction = segment.velocity(t).unit
            if direction == .zero { direction = t < 0.5 ? start : end }
            guard direction != .zero else { return nil }
            return segment.point(at: t).curveVector + distance * direction.leftNormal
        }
        for k in 0...count {
            guard let q = offsetPoint(Double(k) / Double(count)) else { return false }
            if k > 0 {
                let a = segment.point(at: Double(k - 1) / Double(count)).curveVector, b = segment.point(at: Double(k) / Double(count)).curveVector
                guard (q - samples[k - 1]).dot(b - a) > 0 else { return false }
                guard let m = offsetPoint((Double(k) - 0.5) / Double(count)) else { return false }
                middles.append(m)
            }
            samples.append(q)
        }
        if let curve = OutlineRefit.cubic(through: samples, start: start, end: -end, tolerance: tolerance),
           middles.allSatisfy({ curve.nearest(to: $0.curvePoint).distance <= tolerance }) {
            output.append(curve)
            return true
        }
        guard depth < 8 else { return false }
        let (left, right) = segment.split(at: 0.5)
        return offsetCurve(left, by: distance, tolerance: tolerance, depth: depth + 1, into: &output)
            && offsetCurve(right, by: distance, tolerance: tolerance, depth: depth + 1, into: &output)
    }

    /// The join between the offsets of two consecutive segments meeting at an anchor. Smooth anchors meet exactly;
    /// a corner on the offset's outer side gets the join; one on its inner side trims both offsets where they cross.
    /// Nil when the inner offsets do not cross nearby.
    private static func joinPieces(after incoming: CubicSegment, before outgoing: CubicSegment,
                                   end: inout [CubicSegment], start: inout [CubicSegment], distance: Double,
                                   join: LineJoin, miterLimit: Double) -> [CubicSegment]? {
        guard var last = end.last, var first = start.first else { return nil }
        let u = incoming.direction(atEnd: true), v = outgoing.direction(atEnd: false)
        let corner = incoming.p3.curveVector
        if u.dot(v) >= cos(cornerAngle) {
            let meet = ((last.p3.curveVector + first.p0.curveVector) / 2).curvePoint
            last.p3 = meet; first.p0 = meet
            if last.isLine { last.c2 = meet }
            if first.isLine { first.c1 = meet }
            end[end.count - 1] = last; start[0] = first
            return []
        }
        // The offset side is the left normal for a positive distance; turning toward it closes the offsets up.
        let turnsTowardOffset = v.dot(u.leftNormal) * distance > 0
        if turnsTowardOffset {
            for (i, a) in end.enumerated().reversed() {
                for (j, b) in start.enumerated() {
                    guard let hit = a.intersections(with: b).max(by: { $0.first - $0.second < $1.first - $1.second })
                    else { continue }
                    end = Array(end[..<i]) + [a.portion(from: 0, to: hit.first)]
                    start = [b.portion(from: hit.second, to: 1)] + Array(start[(j + 1)...])
                    let meet = end[end.count - 1].p3
                    start[0].p0 = meet
                    if start[0].isLine { start[0].c1 = meet }
                    return []
                }
            }
            return nil
        }
        let a = last.p3.curveVector, b = first.p0.curveVector
        let radius = abs(distance)
        switch join {
        case .round:
            var contour = CurveContour()
            CircularArc.append(from: a, to: b, around: corner, sweep: atan2(u.cross(v), u.dot(v)), into: &contour)
            return contour.subpath(closed: false).segments
        case .miter:
            if let hit = CurveEngine.lineParameters(a, u, b, v), hit.first >= 0, hit.second <= 0 {
                let point = a + hit.first * u
                if (point - corner).magnitude <= max(1, miterLimit) * radius {
                    return [.straight(a.curvePoint, point.curvePoint), .straight(point.curvePoint, b.curvePoint)]
                }
            }
            return [.straight(a.curvePoint, b.curvePoint)]
        case .bevel:
            return [.straight(a.curvePoint, b.curvePoint)]
        }
    }

    /// Consecutive straight pieces running the same way become one.
    private static func mergingCollinear(_ curves: [CubicSegment]) -> [CubicSegment] {
        var out: [CubicSegment] = []
        for curve in curves where !(curve.isLine && curve.p0 == curve.p3) {
            if let previous = out.last, previous.isLine, curve.isLine {
                let u = previous.p3.curveVector - previous.p0.curveVector, w = curve.p3.curveVector - curve.p0.curveVector
                if u.dot(w) > 0, abs(u.unit.cross(w.unit)) < 1e-9 {
                    out[out.count - 1] = .straight(previous.p0, curve.p3)
                    continue
                }
            }
            out.append(curve)
        }
        if out.count > 2, let head = out.first, let tail = out.last, head.isLine, tail.isLine {
            let u = tail.p3.curveVector - tail.p0.curveVector, w = head.p3.curveVector - head.p0.curveVector
            if u.dot(w) > 0, abs(u.unit.cross(w.unit)) < 1e-9 {
                out[0] = .straight(tail.p0, head.p3)
                out.removeLast()
            }
        }
        return out
    }

    private static func assemble(_ curves: [CubicSegment]) -> Subpath? {
        guard curves.count > 1 else { return nil }
        var contour = CurveContour()
        for (i, curve) in curves.enumerated() {
            let previous = curves[(i + curves.count - 1) % curves.count]
            let smooth = previous.direction(atEnd: true).dot(curve.direction(atEnd: false)) >= cos(cornerAngle)
            contour.append(curve, corner: !smooth)
        }
        var sub = contour.subpath(closed: true)
        OutlineRefit.markSmoothAnchors(&sub, cornerAngle: cornerAngle)
        return sub
    }

    // MARK: Checks

    /// No contour crosses itself or another; consecutive segments may share their common anchor.
    static func isSimple(_ contours: [Subpath]) -> Bool {
        var curves: [IndexedCurve] = []
        for (s, sub) in contours.enumerated() {
            for i in 0..<sub.segmentCount { curves.append(IndexedCurve(sub.segment(at: i), subpath: s, index: i)) }
        }
        let index = CurveIndex(curves)
        let edge = 1e-7
        for first in curves {
            var crossing = false
            index.visit(overlapping: first.box) { second in
                guard !crossing else { return }
                guard (second.subpathIndex, second.segmentIndex) > (first.subpathIndex, first.segmentIndex) else { return }
                let hits = first.segment.intersections(with: second.segment)
                guard !hits.isEmpty else { return }
                if first.subpathIndex == second.subpathIndex {
                    let count = contours[first.subpathIndex].segmentCount
                    let next = (first.segmentIndex + 1) % count == second.segmentIndex
                    let previous = (second.segmentIndex + 1) % count == first.segmentIndex
                    let shared = hits.allSatisfy { hit in
                        (next && hit.first > 1 - edge && hit.second < edge)
                            || (previous && hit.first < edge && hit.second > 1 - edge)
                    }
                    if shared { return }
                }
                crossing = true
            }
            if crossing { return false }
        }
        return true
    }

    /// Every anchor and segment midpoint of `result` is `distance` from the original outline (never nearer), so no
    /// part of it belongs to a swallowtail or to a hole that closed.
    private static func staysAtDistance(_ result: VectorPath, from original: VectorPath, distance: Double,
                                        tolerance: Double) -> Bool {
        let slack = tolerance * 4 + distance * 1e-6
        for sub in result.subpaths {
            for segment in sub.segments {
                for t in [0, 0.25, 0.5, 0.75] {
                    guard let near = original.nearestLocation(to: segment.point(at: t)),
                          near.distance >= distance - slack else { return false }
                }
            }
        }
        return true
    }
}
