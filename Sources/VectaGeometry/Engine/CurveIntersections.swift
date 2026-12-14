import CoreGraphics
import Foundation

extension CurveEngine {
    typealias ParameterPair = (first: Double, second: Double)

    static func intersections(_ a: CubicSegment, _ b: CubicSegment) -> [ParameterPair] {
        guard a.isFiniteCurve, b.isFiniteCurve, a.controlBox.overlaps(b.controlBox) else { return [] }
        let origin = a.p0.curveVector
        let scale = max(a.controlBox.extent, b.controlBox.extent, (b.p0.curveVector - origin).magnitude)
        guard scale.isFinite else { return [] }
        if scale == 0 { return [(0, 0)] }
        func normalized(_ s: CubicSegment) -> CubicSegment {
            func convert(_ p: CGPoint) -> CGPoint { ((p.curveVector - origin) / scale).curvePoint }
            return CubicSegment(p0: convert(s.p0), c1: convert(s.c1), c2: convert(s.c2), p3: convert(s.p3))
        }
        let a = normalized(a), b = normalized(b)
        if a.isLine && b.isLine { return lineIntersections(a, b) }
        if a.isLine { return lineCurveIntersections(a, b) }
        if b.isLine { return lineCurveIntersections(b, a).map { ($0.second, $0.first) } }
        if let straight = CollinearCurve(a) {
            return straight.intersections(with: b)
        }
        if let straight = CollinearCurve(b) {
            return straight.intersections(with: a).map { ($0.second, $0.first) }
                .sorted { ($0.first, $0.second) < ($1.first, $1.second) }
        }
        if let overlap = overlappingCurves(a, b) { return overlap }

        var result: [ParameterPair] = []
        search(IntersectionSpan(curve: a), IntersectionSpan(curve: b), originals: (a, b), into: &result)
        return result.sorted { ($0.first, $0.second) < ($1.first, $1.second) }
    }

    /// Infinite-line intersection, also used to construct joins.
    static func lineParameters(_ a: CurveVector, _ u: CurveVector, _ b: CurveVector, _ v: CurveVector)
        -> ParameterPair? {
        let cross = u.cross(v)
        guard abs(cross) > 8 * Double.ulpOfOne * u.magnitude * v.magnitude else { return nil }
        let delta = b - a
        return (delta.cross(v) / cross, delta.cross(u) / cross)
    }

    private static func unitParameter(_ t: Double) -> Bool { t >= -2e-12 && t <= 1 + 2e-12 }
    private static func clamped(_ t: Double) -> Double { max(0, min(1, t)) }

    private static func lineIntersections(_ first: CubicSegment, _ second: CubicSegment) -> [ParameterPair] {
        let a = first.p0.curveVector, u = first.velocity(0)
        let b = second.p0.curveVector, v = second.velocity(0)
        if let (t, s) = lineParameters(a, u, b, v) {
            return unitParameter(t) && unitParameter(s) ? [(clamped(t), clamped(s))] : []
        }
        if u == .zero {
            let other = nearest(on: second, to: first.p0)
            return other.distance <= 2e-13 ? [(0, other.t)] : []
        }

        let length = u.magnitude, direction = u / length
        guard abs((b - a).cross(direction)) <= 2e-13, abs(v.cross(direction)) <= 2e-13 else { return [] }
        let start = (b - a).dot(direction) / length
        let span = v.dot(direction) / length
        if span == 0 { return unitParameter(start) ? [(clamped(start), 0)] : [] }
        let low = max(0, min(start, start + span)), high = min(1, max(start, start + span))
        guard high >= low - 2e-12 else { return [] }
        let begin = (clamped(low), clamped((low - start) / span))
        if high - low <= 2e-12 { return [begin] }
        return [begin, (clamped(high), clamped((high - start) / span))]
    }

    private static func lineCurveIntersections(_ line: CubicSegment, _ curve: CubicSegment) -> [ParameterPair] {
        let chord = line.velocity(0)
        let length = chord.magnitude
        guard length > 0 else {
            let hit = nearest(on: curve, to: line.p0)
            return hit.distance <= 2e-13 ? [(0, hit.t)] : []
        }
        let direction = chord / length
        let q = curve.p0.curveVector - line.p0.curveVector
        let (a, b, c) = curve.powerBasis
        let weights = SIMD8(q.cross(direction), a.cross(direction), b.cross(direction), c.cross(direction), 0, 0, 0, 0)
        let parameters: [Double]
        if max(abs(weights[0]), abs(weights[1]), abs(weights[2]), abs(weights[3])) <= 2e-13 {
            // Collinear curves report the endpoints of each overlap, including reversals.
            var projection = SIMD8(q.dot(direction), a.dot(direction), b.dot(direction), c.dot(direction), 0, 0, 0, 0)
            let start = UnitPolynomial.roots(projection, degree: 3)
            projection[0] -= length
            let end = UnitPolynomial.roots(projection, degree: 3)
            let turning = UnitPolynomial.roots(SIMD8(projection[1], 2 * projection[2], 3 * projection[3], 0, 0, 0, 0, 0), degree: 2)
            parameters = ([0, 1] + start.array + end.array + turning.array).sorted()
        } else {
            parameters = UnitPolynomial.roots(weights, degree: 3).array
        }
        var result: [ParameterPair] = []
        for t in parameters {
            let along = (curve.point(at: t).curveVector - line.p0.curveVector).dot(direction) / length
            if unitParameter(along), t - (result.last?.second ?? -.infinity) > 1e-10 {
                result.append((clamped(along), t))
            }
        }
        return result
    }

    // A collinear cubic can double back and can have a non-affine parameter even while
    // moving monotonically. Intersect its straight spans and map each hit back to its original t.
    private struct CollinearCurve {
        let curve: CubicSegment
        let direction: CurveVector
        let coordinates: SIMD8<Double>

        init?(_ s: CubicSegment) {
            let origin = s.p0.curveVector
            let points = [s.c1.curveVector - origin, s.c2.curveVector - origin, s.p3.curveVector - origin]
            guard let farthest = points.max(by: { $0.magnitudeSquared < $1.magnitudeSquared }), farthest != .zero else {
                return nil
            }
            direction = farthest.unit
            guard points.allSatisfy({ abs($0.cross(farthest)) <= 2e-14 * farthest.magnitudeSquared }) else { return nil }
            curve = s
            let (a, b, c) = s.powerBasis
            coordinates = SIMD8(0, a.dot(direction), b.dot(direction), c.dot(direction), 0, 0, 0, 0)
        }

        func intersections(with other: CubicSegment) -> [ParameterPair] {
            var result: [ParameterPair] = []
            for (line, start, end) in spans {
                if let collinear = CollinearCurve(other) {
                    for (second, low, high) in collinear.spans {
                        for (t, u) in lineIntersections(line, second) {
                            let a = parameter(of: line.point(at: t), from: start, to: end)
                            let b = collinear.parameter(of: second.point(at: u), from: low, to: high)
                            if let a, let b { append((a, b), to: &result) }
                        }
                    }
                } else {
                    for (t, u) in lineCurveIntersections(line, other) {
                        if let t = parameter(of: line.point(at: t), from: start, to: end) {
                            append((t, u), to: &result)
                        }
                    }
                }
            }
            return result.sorted { ($0.first, $0.second) < ($1.first, $1.second) }
        }

        private var spans: [(CubicSegment, Double, Double)] {
            let derivative = SIMD8(coordinates[1], 2 * coordinates[2], 3 * coordinates[3], 0, 0, 0, 0, 0)
            let roots = UnitPolynomial.roots(derivative, degree: 2)
            var start = 0.0
            var result: [(CubicSegment, Double, Double)] = []
            for i in 0...roots.count {
                let end = i == roots.count ? 1 : roots[i]
                if end > start {
                    result.append((.straight(curve.point(at: start), curve.point(at: end)), start, end))
                    start = end
                }
            }
            return result
        }

        private func parameter(of point: CGPoint, from start: Double, to end: Double) -> Double? {
            if (point.curveVector - curve.point(at: start).curveVector).magnitude < 2e-13 { return start }
            if (point.curveVector - curve.point(at: end).curveVector).magnitude < 2e-13 { return end }
            var equation = coordinates
            equation[0] = -(point.curveVector - curve.p0.curveVector).dot(direction)
            let roots = UnitPolynomial.roots(equation, degree: 3)
            for i in 0..<roots.count where roots[i] >= start && roots[i] <= end { return roots[i] }
            return nil
        }

        private func append(_ hit: ParameterPair, to result: inout [ParameterPair]) {
            if !result.contains(where: { abs($0.first - hit.first) < 2e-9 && abs($0.second - hit.second) < 2e-9 }) {
                result.append(hit)
            }
        }
    }

    private static func overlappingCurves(_ a: CubicSegment, _ b: CubicSegment) -> [ParameterPair]? {
        if a == b { return [(0, 0), (1, 1)] }
        if a == b.reversedCurve { return [(0, 1), (1, 0)] }
        // A shared cubic span is determined by two endpoint correspondences and equality of
        // the four controls after restricting both curves to those intervals.
        var endpoints: [ParameterPair] = []
        for t in [0.0, 1.0] {
            let pointA = a.point(at: t), pointB = b.point(at: t)
            if b.controlBox.squaredDistance(to: pointA.curveVector) < 4e-24 {
                let onB = nearest(on: b, to: pointA)
                if onB.distance < 2e-12 { endpoints.append((t, onB.t)) }
            }
            if a.controlBox.squaredDistance(to: pointB.curveVector) < 4e-24 {
                let onA = nearest(on: a, to: pointB)
                if onA.distance < 2e-12 { endpoints.append((onA.t, t)) }
            }
        }
        guard endpoints.count >= 2 else { return nil }
        endpoints.sort { $0.first < $1.first }
        for i in 0..<(endpoints.count - 1) {
            let start = endpoints[i]
            for end in endpoints[(i + 1)...] where end.first - start.first > 1e-10
                && abs(end.second - start.second) > 1e-10 {
                let first = a.portion(from: start.first, to: end.first)
                let second = start.second < end.second ? b.portion(from: start.second, to: end.second)
                    : b.portion(from: end.second, to: start.second).reversedCurve
                if (first.c1.curveVector - second.c1.curveVector).magnitude < 2e-11,
                   (first.c2.curveVector - second.c2.curveVector).magnitude < 2e-11 { return [start, end] }
            }
        }
        return nil
    }

    private struct IntersectionSpan {
        var curve: CubicSegment
        var low = 0.0
        var high = 1.0

        var midpoint: Double { (low + high) / 2 }

        func split() -> (Self, Self) {
            let (left, right) = curve.split(at: 0.5)
            return (Self(curve: left, low: low, high: midpoint), Self(curve: right, low: midpoint, high: high))
        }
    }

    private static func search(_ a: IntersectionSpan, _ b: IntersectionSpan, originals: (CubicSegment, CubicSegment),
                               into result: inout [ParameterPair]) {
        let boxA = a.curve.controlBox, boxB = b.curve.controlBox
        guard boxA.overlaps(boxB, margin: 4e-16) else { return }
        let aSmall = a.high - a.low <= 2e-8 || boxA.extent < 1e-10
        let bSmall = b.high - b.low <= 2e-8 || boxB.extent < 1e-10
        if aSmall && bSmall {
            let hit = refine((a.midpoint, b.midpoint), on: originals)
            if let hit, !result.contains(where: { abs($0.first - hit.first) < 2e-7 && abs($0.second - hit.second) < 2e-7 }) {
                result.append(hit)
            }
        } else if !aSmall && (bSmall || boxA.extent >= boxB.extent) {
            let (left, right) = a.split()
            search(left, b, originals: originals, into: &result)
            search(right, b, originals: originals, into: &result)
        } else {
            let (left, right) = b.split()
            search(a, left, originals: originals, into: &result)
            search(a, right, originals: originals, into: &result)
        }
    }

    private static func refine(_ guess: ParameterPair, on curves: (CubicSegment, CubicSegment)) -> ParameterPair? {
        var (t, s) = guess
        for _ in 0..<16 {
            let a = curves.0.point(at: t).curveVector, b = curves.1.point(at: s).curveVector
            let u = curves.0.velocity(t), v = curves.1.velocity(s)
            guard let (dt, ds) = lineParameters(a, u, b, v), max(abs(dt), abs(ds)) < 0.001 else { break }
            t = clamped(t + dt)
            s = clamped(s + ds)
            if max(abs(dt), abs(ds)) < 1e-14 { break }
        }
        return (curves.0.point(at: t).curveVector - curves.1.point(at: s).curveVector).magnitude <= 2e-11 ? (t, s) : nil
    }
}

struct IndexedCurve {
    var segment: CubicSegment
    var box: CurveBox
    var subpathIndex: Int
    var segmentIndex: Int

    init(_ segment: CubicSegment, subpath: Int, index: Int) {
        self.segment = segment
        box = segment.controlBox
        subpathIndex = subpath
        segmentIndex = index
    }

    func location(at t: Double) -> PathLocation {
        PathLocation(subpath: subpathIndex, segment: segmentIndex, t: t, point: segment.point(at: t))
    }
}

struct CurveIndex {
    private struct Node {
        var box: CurveBox
        var leaves: Range<Int>
        var children: (Int, Int)?
    }

    private var curves: [IndexedCurve]
    private var nodes: [Node] = []

    init(_ curves: [IndexedCurve]) {
        self.curves = curves
        if !curves.isEmpty { _ = build(curves.indices) }
    }

    private mutating func build(_ range: Range<Int>) -> Int {
        var box = curves[range.lowerBound].box
        for i in range.dropFirst() {
            let next = curves[i].box
            box.low = CurveVector(min(box.low.x, next.low.x), min(box.low.y, next.low.y))
            box.high = CurveVector(max(box.high.x, next.high.x), max(box.high.y, next.high.y))
        }
        let index = nodes.count
        nodes.append(Node(box: box, leaves: range))
        if range.count > 8 {
            let size = box.high - box.low
            let axis = size.x >= size.y ? 0 : 1
            curves[range].sort { $0.box.low[axis] + $0.box.high[axis] < $1.box.low[axis] + $1.box.high[axis] }
            let middle = range.lowerBound + range.count / 2
            let left = build(range.lowerBound..<middle), right = build(middle..<range.upperBound)
            nodes[index].children = (left, right)
        }
        return index
    }

    func visit(overlapping box: CurveBox, _ visit: (IndexedCurve) -> Void) {
        if !nodes.isEmpty { seek(0, box, visit) }
    }

    private func seek(_ index: Int, _ box: CurveBox, _ visit: (IndexedCurve) -> Void) {
        let node = nodes[index]
        guard node.box.overlaps(box) else { return }
        if let (left, right) = node.children {
            seek(left, box, visit)
            seek(right, box, visit)
        } else {
            for i in node.leaves where curves[i].box.overlaps(box) { visit(curves[i]) }
        }
    }
}
