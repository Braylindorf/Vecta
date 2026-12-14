import CoreGraphics
import Foundation

enum CurveEngine {
    static func flatten(_ path: VectorPath, tolerance: Double) -> [Polyline] {
        guard tolerance.isFinite, tolerance > 0 else { return [] }
        return path.subpaths.compactMap { sub in
            guard let first = sub.anchors.first, sub.hasFiniteGeometry else { return nil }
            var points: [CGPoint] = []
            points.reserveCapacity(sub.anchors.count)
            points.append(first.point)
            for i in 0..<sub.segmentCount {
                flatten(sub.segment(at: i), tolerance: tolerance, into: &points)
            }
            if sub.isClosed, points.count > 1, points.first == points.last { points.removeLast() }
            return Polyline(points: points, isClosed: sub.isClosed)
        }
    }

    /// The convex hull property bounds the curve's distance to the finite chord by the largest
    /// control-point distance. Using the finite chord catches collinear reversals and loops.
    static func flatten(_ s: CubicSegment, tolerance: Double, into points: inout [CGPoint]) {
        if s.isLine { points.append(s.p3); return }
        let box = s.controlBox
        guard s.isFiniteCurve, box.extent.isFinite else { return }
        let resolution = max(box.low.x.ulp, box.low.y.ulp, box.high.x.ulp, box.high.y.ulp)
        let limit = max(tolerance, resolution * 4)
        flattenFinite(s, tolerance: limit, depth: 0, into: &points)
    }

    private static func flattenFinite(_ s: CubicSegment, tolerance: Double, depth: Int, into points: inout [CGPoint]) {
        let a = s.p0.curveVector
        let chord = s.p3.curveVector - a
        let length = chord.magnitude
        let direction = length > 0 ? chord / length : .zero
        func distance(_ p: CGPoint) -> Double {
            let d = p.curveVector - a
            let along = d.dot(direction)
            if along < 0 { return d.magnitude }
            if along > length { return (p.curveVector - s.p3.curveVector).magnitude }
            return length > 0 ? abs(d.cross(direction)) : d.magnitude
        }
        if depth == 24 || max(distance(s.c1), distance(s.c2)) <= tolerance {
            points.append(s.p3)
        } else {
            let (left, right) = s.split(at: 0.5)
            flattenFinite(left, tolerance: tolerance, depth: depth + 1, into: &points)
            flattenFinite(right, tolerance: tolerance, depth: depth + 1, into: &points)
        }
    }

    static func extrema(_ s: CubicSegment, axis: Int) -> UnitRoots {
        guard s.isFiniteCurve, !s.isLine else { return UnitRoots() }
        let (a, b, c) = s.powerBasis
        return UnitPolynomial.roots(SIMD8(a[axis], 2 * b[axis], 3 * c[axis], 0, 0, 0, 0, 0), degree: 2)
    }

    static func bounds(of path: VectorPath) -> CGRect {
        var low = CurveVector(repeating: .infinity), high = CurveVector(repeating: -.infinity)
        func include(_ point: CGPoint) {
            low = CurveVector(min(low.x, point.x), min(low.y, point.y))
            high = CurveVector(max(high.x, point.x), max(high.y, point.y))
        }
        for sub in path.subpaths where sub.hasFiniteGeometry {
            if let first = sub.anchors.first { include(first.point) }
            for i in 0..<sub.segmentCount {
                let s = sub.segment(at: i)
                include(s.p3)
                for axis in 0..<2 {
                    let roots = extrema(s, axis: axis)
                    for j in 0..<roots.count where roots[j] > 0 && roots[j] < 1 { include(s.point(at: roots[j])) }
                }
            }
        }
        guard low.x.isFinite, (high - low).x.isFinite, (high - low).y.isFinite else { return .null }
        return CGRect(origin: low.curvePoint, size: CGSize(width: high.x - low.x, height: high.y - low.y))
    }

    static func nearestLocation(on path: VectorPath, to query: CGPoint) -> PathLocation? {
        guard query.isFinitePoint else { return nil }
        var best: PathLocation?
        let q = query.curveVector
        for (si, sub) in path.subpaths.enumerated() where sub.hasFiniteGeometry {
            for i in 0..<sub.segmentCount {
                let segment = sub.segment(at: i)
                let bound = best?.distance ?? .infinity
                if segment.controlBox.squaredDistance(to: q) > bound * bound { continue }
                let (t, point, distance) = nearest(on: segment, to: query)
                if distance < bound { best = PathLocation(subpath: si, segment: i, t: t, point: point, distance: distance) }
            }
            if sub.segmentCount == 0, let a = sub.anchors.first {
                let distance = (a.point.curveVector - q).magnitude
                if distance < (best?.distance ?? .infinity) {
                    best = PathLocation(subpath: si, segment: 0, t: 0, point: a.point, distance: distance)
                }
            }
        }
        return best
    }

    static func nearest(on s: CubicSegment, to query: CGPoint) -> (t: Double, point: CGPoint, distance: Double) {
        guard s.isFiniteCurve, query.isFinitePoint else { return (0, s.p0, .infinity) }
        let delta = s.p0.curveVector - query.curveVector
        if s.isLine {
            let chord = s.p3.curveVector - s.p0.curveVector
            let length = chord.magnitude
            let t = length > 0 ? max(0, min(1, -delta.dot(chord / length) / length)) : 0
            let point = s.point(at: t)
            return (t, point, (point.curveVector - query.curveVector).magnitude)
        }

        // Stationary squared distances satisfy (B(t) - q) · B′(t) = 0.
        let (a, b, c) = s.powerBasis
        let scale = max(delta.magnitude, a.magnitude, b.magnitude, c.magnitude)
        guard scale.isFinite, scale > 0 else { return (0, s.p0, delta.magnitude) }
        let q = delta / scale, u = a / scale, v = b / scale, w = c / scale
        let coefficients = SIMD8(
            q.dot(u), u.dot(u) + 2 * q.dot(v), 3 * (u.dot(v) + q.dot(w)),
            4 * u.dot(w) + 2 * v.dot(v), 5 * v.dot(w), 3 * w.dot(w), 0, 0
        )
        let roots = UnitPolynomial.roots(coefficients, degree: 5)
        var bestT = 0.0, bestPoint = s.p0, bestDistance = delta.magnitude
        for i in 0...roots.count {
            let t = i == roots.count ? 1 : roots[i]
            let point = s.point(at: t)
            let distance = (point.curveVector - query.curveVector).magnitude
            if distance < bestDistance {
                bestT = t
                bestPoint = point
                bestDistance = distance
            }
        }
        return (bestT, bestPoint, bestDistance)
    }
}
