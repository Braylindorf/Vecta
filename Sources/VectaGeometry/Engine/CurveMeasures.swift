import CoreGraphics
import Foundation

extension CurveEngine {
    static func contains(_ point: CGPoint, in path: VectorPath, rule: FillRule) -> Bool {
        guard point.isFinitePoint else { return false }
        let q = point.curveVector
        var winding = 0
        for sub in path.subpaths where sub.segmentCount > 0 && sub.hasFiniteGeometry {
            for i in 0..<sub.segmentCount {
                guard let count = crossings(of: sub.segment(at: i), from: q) else { return true }
                winding += count
            }
            if !sub.isClosed, let a = sub.anchors.last, let b = sub.anchors.first {
                guard let count = crossings(of: .straight(a.point, b.point), from: q) else { return true }
                winding += count
            }
        }
        return rule == .evenOdd ? !winding.isMultiple(of: 2) : winding != 0
    }

    /// Nil identifies a point on the outline. Both fill rules include their boundary.
    private static func crossings(of s: CubicSegment, from q: CurveVector) -> Int? {
        let box = s.controlBox
        guard box.extent.isFinite else { return 0 }
        let epsilon = max(box.extent * 4e-14, max(q.x.ulp, q.y.ulp) * 4)
        guard q.y >= box.low.y - epsilon, q.y <= box.high.y + epsilon, q.x <= box.high.x + epsilon else { return 0 }
        if s.isLine {
            let a = s.p0.curveVector, b = s.p3.curveVector
            let direction = (b - a).unit
            if direction != .zero, q.x >= box.low.x - epsilon,
               abs((q - a).cross(direction)) <= epsilon { return nil }
            guard q.y >= box.low.y, q.y < box.high.y else { return 0 }
            let t = (q.y - a.y) / (b.y - a.y)
            return q.x < a.x + t * (b.x - a.x) ? (b.y > a.y ? 1 : -1) : 0
        }
        if box.low.y == box.high.y {
            let roots = extrema(s, axis: 0)
            var low = min(s.p0.x, s.p3.x), high = max(s.p0.x, s.p3.x)
            for i in 0..<roots.count {
                let x = s.point(at: roots[i]).x
                low = min(low, x)
                high = max(high, x)
            }
            return q.x >= low - epsilon && q.x <= high + epsilon ? nil : 0
        }
        if abs(s.p0.x - q.x) <= epsilon, abs(s.p0.y - q.y) <= epsilon { return nil }
        let roots = extrema(s, axis: 1)
        var start = 0.0, yStart = s.p0.y, winding = 0
        for i in 0...roots.count {
            let end = i == roots.count ? 1 : roots[i]
            guard end > start else { continue }
            let endPoint = s.point(at: end)
            let yEnd = endPoint.y
            if abs(endPoint.x - q.x) <= epsilon, abs(yEnd - q.y) <= epsilon { return nil }
            let minimum = min(yStart, yEnd), maximum = max(yStart, yEnd)
            let rising = yEnd > yStart
            // Half-open intervals count a shared vertex once and cancel at a tangency.
            let crossesY = q.y >= minimum && q.y < maximum
            if q.y >= minimum - epsilon, q.y <= maximum + epsilon {
                if q.x < box.low.x - epsilon {
                    if crossesY { winding += rising ? 1 : -1 }
                } else {
                    var lo = start, hi = end
                    for _ in 0..<46 {
                        let mid = (lo + hi) / 2
                        if (s.point(at: mid).y < q.y) == rising { lo = mid } else { hi = mid }
                    }
                    let x = s.point(at: (lo + hi) / 2).x
                    if abs(x - q.x) <= epsilon { return nil }
                    if crossesY, x > q.x { winding += rising ? 1 : -1 }
                }
            }
            start = end
            yStart = yEnd
        }
        return winding
    }

    static func signedArea(of sub: Subpath) -> Double {
        guard sub.hasFiniteGeometry, let first = sub.anchors.first else { return 0 }
        let origin = first.point.curveVector
        var sum = 0.0
        for i in 0..<sub.segmentCount {
            let s = sub.segment(at: i)
            if s.isLine {
                sum += (s.p0.curveVector - origin).cross(s.p3.curveVector - origin) / 2
            } else {
                // Green's theorem. Three-point Gauss–Legendre integrates the degree-five integrand exactly.
                func integrand(_ t: Double) -> Double {
                    (s.point(at: t).curveVector - origin).cross(s.velocity(t))
                }
                sum += (5 * (integrand(0.1127016653792583) + integrand(0.8872983346207417))
                        + 8 * integrand(0.5)) / 36
            }
        }
        return sum
    }

    static func arcLength(_ s: CubicSegment, from a: Double = 0, to b: Double = 1) -> Double {
        guard s.isFiniteCurve, b > a else { return 0 }
        if s.isLine { return (b - a) * s.velocity(0).magnitude }
        let whole = integrateSpeed(s, a, b)
        guard whole.isFinite else { return 0 }
        return adaptiveLength(s, a, b, whole, max(whole * 2e-10, .leastNormalMagnitude), 0)
    }

    private static func integrateSpeed(_ s: CubicSegment, _ a: Double, _ b: Double) -> Double {
        let center = (a + b) / 2, half = (b - a) / 2
        let near = half * 0.5384693101056831, far = half * 0.9061798459386640
        return half * (
            0.5688888888888889 * s.velocity(center).magnitude
            + 0.4786286704993665 * (s.velocity(center - near).magnitude + s.velocity(center + near).magnitude)
            + 0.2369268850561891 * (s.velocity(center - far).magnitude + s.velocity(center + far).magnitude)
        )
    }

    private static func adaptiveLength(_ s: CubicSegment, _ a: Double, _ b: Double, _ whole: Double,
                                       _ tolerance: Double, _ depth: Int) -> Double {
        let mid = (a + b) / 2
        let left = integrateSpeed(s, a, mid), right = integrateSpeed(s, mid, b)
        if depth == 16 || abs(left + right - whole) <= tolerance { return left + right }
        return adaptiveLength(s, a, mid, left, tolerance / 2, depth + 1)
             + adaptiveLength(s, mid, b, right, tolerance / 2, depth + 1)
    }

    static func parameter(on s: CubicSegment, at distance: Double, length: Double) -> Double {
        guard distance > 0, length > 0 else { return 0 }
        if distance >= length { return 1 }
        if s.isLine { return distance / length }

        var low = 0.0, high = 1.0
        var t = distance / length
        for _ in 0..<36 {
            let error = arcLength(s, to: t) - distance
            if abs(error) <= length * 5e-11 { break }
            if error < 0 { low = t } else { high = t }
            let next = t - error / s.velocity(t).magnitude
            t = next > low && next < high ? next : (low + high) / 2
        }
        return t
    }
}

struct SubpathMeasure {
    let subpath: Subpath
    let distances: [Double]

    init(_ subpath: Subpath) {
        self.subpath = subpath
        var distances = [0.0]
        distances.reserveCapacity(subpath.segmentCount + 1)
        var total = 0.0
        for i in 0..<subpath.segmentCount {
            total += CurveEngine.arcLength(subpath.segment(at: i))
            distances.append(total)
        }
        self.distances = distances
    }

    var length: Double { distances[distances.count - 1] }

    func segmentIndex(at distance: Double) -> Int {
        var first = 0, end = subpath.segmentCount
        while first < end {
            let mid = (first + end) / 2
            if distances[mid + 1] <= distance { first = mid + 1 } else { end = mid }
        }
        return min(first, subpath.segmentCount - 1)
    }

    func parameter(at distance: Double, on index: Int) -> Double {
        CurveEngine.parameter(on: subpath.segment(at: index), at: distance - distances[index],
                              length: distances[index + 1] - distances[index])
    }

    func location(at distance: Double, index: Int) -> PathLocation? {
        guard let first = subpath.anchors.first else { return nil }
        guard length > 0 else { return PathLocation(subpath: index, segment: 0, t: 0, point: first.point) }
        if distance <= 0 { return PathLocation(subpath: index, segment: 0, t: 0, point: first.point) }
        if distance >= length {
            let segment = subpath.segmentCount - 1
            return PathLocation(subpath: index, segment: segment, t: 1, point: subpath.segment(at: segment).p3)
        }
        let segment = segmentIndex(at: distance)
        let t = parameter(at: distance, on: segment)
        return PathLocation(subpath: index, segment: segment, t: t, point: subpath.segment(at: segment).point(at: t))
    }

    func trimmed(from start: Double, to end: Double) -> Subpath {
        if start <= 0 && end >= length { return subpath }
        guard length > 0, end > start else { return Subpath() }
        var contour = CurveContour()
        for i in segmentIndex(at: start)...segmentIndex(at: end) where distances[i] < end && distances[i + 1] > start {
            let t0 = parameter(at: start, on: i)
            let t1 = parameter(at: end, on: i)
            contour.append(subpath.segment(at: i).portion(from: t0, to: t1), corner: t0 == 0 && subpath.anchors[i].kind == .corner)
        }
        return contour.subpath(closed: false)
    }
}
