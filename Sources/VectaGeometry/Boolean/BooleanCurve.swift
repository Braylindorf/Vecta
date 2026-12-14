// Cubic Bézier math for the boolean engine, in SIMD2<Double>.
import CoreGraphics
import Foundation

extension BooleanEngine {
    typealias Vec = SIMD2<Double>

    static func dot(_ a: Vec, _ b: Vec) -> Double { a.x * b.x + a.y * b.y }
    static func cross(_ a: Vec, _ b: Vec) -> Double { a.x * b.y - a.y * b.x }
    static func length(_ a: Vec) -> Double { (a.x * a.x + a.y * a.y).squareRoot() }
    static func distance(_ a: Vec, _ b: Vec) -> Double { length(a - b) }

    /// An axis-aligned box.
    struct Box: Sendable {
        var minX, minY, maxX, maxY: Double

        static let empty = Box(minX: .infinity, minY: .infinity, maxX: -.infinity, maxY: -.infinity)

        var isEmpty: Bool { minX > maxX || minY > maxY }
        var width: Double { maxX - minX }
        var height: Double { maxY - minY }
        var diagonal: Double { isEmpty ? 0 : (width * width + height * height).squareRoot() }

        mutating func add(_ p: Vec) {
            minX = min(minX, p.x); minY = min(minY, p.y); maxX = max(maxX, p.x); maxY = max(maxY, p.y)
        }

        mutating func add(_ b: Box) {
            minX = min(minX, b.minX); minY = min(minY, b.minY); maxX = max(maxX, b.maxX); maxY = max(maxY, b.maxY)
        }

        func overlaps(_ o: Box, slack: Double) -> Bool {
            minX <= o.maxX + slack && o.minX <= maxX + slack && minY <= o.maxY + slack && o.minY <= maxY + slack
        }

        /// Distance from `p` to the box, 0 inside.
        func distance(to p: Vec) -> Double {
            let dx = max(minX - p.x, 0, p.x - maxX), dy = max(minY - p.y, 0, p.y - maxY)
            return (dx * dx + dy * dy).squareRoot()
        }
    }

    /// A cubic Bézier. A line keeps `isLine` and is parameterised linearly from `p0` to `p3`.
    struct Curve: Sendable {
        var p0: Vec, p1: Vec, p2: Vec, p3: Vec
        var isLine: Bool

        init(p0: Vec, p1: Vec, p2: Vec, p3: Vec, isLine: Bool = false) {
            self.p0 = p0; self.p1 = p1; self.p2 = p2; self.p3 = p3; self.isLine = isLine
        }

        init(line a: Vec, _ b: Vec) { self.init(p0: a, p1: a, p2: b, p3: b, isLine: true) }

        init(_ s: CubicSegment) {
            self.init(p0: Vec(s.p0.x, s.p0.y), p1: Vec(s.c1.x, s.c1.y), p2: Vec(s.c2.x, s.c2.y),
                      p3: Vec(s.p3.x, s.p3.y), isLine: s.isLine)
        }

        /// The curve as a path segment. Lines have retracted handles.
        var segment: CubicSegment {
            let a = CGPoint(x: p0.x, y: p0.y), d = CGPoint(x: p3.x, y: p3.y)
            if isLine { return CubicSegment(p0: a, c1: a, c2: d, p3: d) }
            return CubicSegment(p0: a, c1: CGPoint(x: p1.x, y: p1.y), c2: CGPoint(x: p2.x, y: p2.y), p3: d)
        }

        var isFinite: Bool {
            p0.x.isFinite && p0.y.isFinite && p1.x.isFinite && p1.y.isFinite
                && p2.x.isFinite && p2.y.isFinite && p3.x.isFinite && p3.y.isFinite
        }

        /// Whether every control point is the same point.
        var isPoint: Bool { p0 == p3 && (isLine || (p1 == p0 && p2 == p0)) }

        func point(at t: Double) -> Vec {
            if isLine { return p0 + (p3 - p0) * t }
            let u = 1 - t
            let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
            return p0 * a + p1 * b + p2 * c + p3 * d
        }

        func derivative(at t: Double) -> Vec {
            if isLine { return p3 - p0 }
            let u = 1 - t
            return (p1 - p0) * (3 * u * u) + (p2 - p1) * (6 * u * t) + (p3 - p2) * (3 * t * t)
        }

        func secondDerivative(at t: Double) -> Vec {
            if isLine { return .zero }
            return (p2 - p1 * 2 + p0) * (6 * (1 - t)) + (p3 - p2 * 2 + p1) * (6 * t)
        }

        /// Splits at `t` with de Casteljau. Both halves keep the original end points exactly.
        func split(at t: Double) -> (Curve, Curve) {
            if isLine {
                let m = point(at: t)
                return (Curve(line: p0, m), Curve(line: m, p3))
            }
            let ab = p0 + (p1 - p0) * t, bc = p1 + (p2 - p1) * t, cd = p2 + (p3 - p2) * t
            let abc = ab + (bc - ab) * t, bcd = bc + (cd - bc) * t, m = abc + (bcd - abc) * t
            return (Curve(p0: p0, p1: ab, p2: abc, p3: m), Curve(p0: m, p1: bcd, p2: cd, p3: p3))
        }

        /// The part between `t0` and `t1`, reversed when `t0 > t1`. The full range returns the curve unchanged.
        func sub(_ t0: Double, _ t1: Double) -> Curve {
            if t0 > t1 { return sub(t1, t0).reversed }
            if t0 <= 0 && t1 >= 1 { return self }
            if isLine {
                return Curve(line: t0 <= 0 ? p0 : point(at: t0), t1 >= 1 ? p3 : point(at: t1))
            }
            var c = self
            if t1 < 1 { c = c.split(at: t1).0 }
            if t0 > 0 { c = c.split(at: t1 >= 1 ? t0 : t0 / t1).1 }
            return c
        }

        var reversed: Curve { Curve(p0: p3, p1: p2, p2: p1, p3: p0, isLine: isLine) }

        var controlBox: Box {
            var b = Box.empty
            b.add(p0); b.add(p3)
            if !isLine { b.add(p1); b.add(p2) }
            return b
        }

        /// The largest distance of a control point from the chord, or infinity when a handle reaches past an end.
        var flatness: Double {
            if isLine { return 0 }
            let d = p3 - p0
            let len2 = dot(d, d)
            if len2 == 0 { return max(BooleanEngine.distance(p1, p0), BooleanEngine.distance(p2, p0)) }
            let len = len2.squareRoot()
            var worst = 0.0
            for q in [p1, p2] {
                let w = q - p0
                let along = dot(w, d) / len2
                if along < -1e-9 || along > 1 + 1e-9 { return .infinity }
                worst = max(worst, abs(BooleanEngine.cross(d, w)) / len)
            }
            return worst
        }

        /// Parameters in (0, 1) where the x (`axis` 0) or y (`axis` 1) derivative vanishes.
        func extrema(axis: Int) -> [Double] {
            if isLine { return [] }
            let a0 = p0[axis], a1 = p1[axis], a2 = p2[axis], a3 = p3[axis]
            let ca = a1 - a0, cb = a2 - a1, cc = a3 - a2
            return BooleanEngine.quadraticRoots(ca - 2 * cb + cc, 2 * (cb - ca), ca).filter { $0 > 1e-9 && $0 < 1 - 1e-9 }
        }

        /// Contribution to the signed area of a closed contour: half the integral of x dy − y dx.
        /// Three-point Gauss–Legendre is exact for the degree-5 integrand.
        var areaTerm: Double {
            if isLine { return 0.5 * BooleanEngine.cross(p0, p3) }
            let r = 0.5 * (0.6).squareRoot()
            let nodes = [0.5 - r, 0.5, 0.5 + r], weights = [5.0 / 18, 8.0 / 18, 5.0 / 18]
            var sum = 0.0
            for i in 0..<3 {
                sum += weights[i] * BooleanEngine.cross(point(at: nodes[i]), derivative(at: nodes[i]))
            }
            return 0.5 * sum
        }

        /// Length of the control polygon: an upper bound of the arc length.
        var polygonLength: Double {
            isLine ? BooleanEngine.distance(p0, p3)
                : BooleanEngine.distance(p0, p1) + BooleanEngine.distance(p1, p2) + BooleanEngine.distance(p2, p3)
        }

        /// The closest point of the curve to `q`.
        func nearest(to q: Vec) -> (t: Double, distance: Double) {
            if isLine {
                let d = p3 - p0, len2 = dot(d, d)
                let t = len2 == 0 ? 0 : min(1, max(0, dot(q - p0, d) / len2))
                return (t, BooleanEngine.distance(point(at: t), q))
            }
            let steps = 16
            var samples: [(t: Double, d: Double)] = []
            samples.reserveCapacity(steps + 1)
            for i in 0...steps {
                let t = Double(i) / Double(steps)
                let p = point(at: t) - q
                samples.append((t, dot(p, p)))
            }
            // Refine the two best local minima with Newton on (B(t) − q) · B′(t) = 0.
            var candidates: [Int] = []
            for i in 0...steps {
                let left = i > 0 ? samples[i - 1].d : .infinity, right = i < steps ? samples[i + 1].d : .infinity
                if samples[i].d <= left && samples[i].d <= right { candidates.append(i) }
            }
            candidates.sort { samples[$0].d < samples[$1].d }
            var best = (t: 0.0, distance: Double.infinity)
            for index in candidates.prefix(2) {
                let sampled = samples[index]
                if sampled.d.squareRoot() < best.distance { best = (sampled.t, sampled.d.squareRoot()) }
                var t = sampled.t
                for _ in 0..<12 {
                    let p = point(at: t) - q, d1 = derivative(at: t), d2 = secondDerivative(at: t)
                    let f = dot(p, d1), df = dot(d1, d1) + dot(p, d2)
                    if df <= 0 { break }
                    let next = min(1, max(0, t - f / df))
                    if abs(next - t) < 1e-15 { t = next; break }
                    t = next
                }
                let d = BooleanEngine.distance(point(at: t), q)
                if d < best.distance { best = (t, d) }
            }
            return best
        }

        /// The direction the curve leaves `p0` in: the first control point that differs from it.
        func startDirection(minimum: Double) -> Vec {
            if isLine { return p3 - p0 }
            for q in [p1, p2, p3] where BooleanEngine.distance(q, p0) > minimum { return q - p0 }
            return p3 - p0
        }
    }

    /// Real roots of a t² + b t + c, unordered.
    static func quadraticRoots(_ a: Double, _ b: Double, _ c: Double) -> [Double] {
        let scale = max(abs(a), abs(b), abs(c))
        guard scale > 0 else { return [] }
        if abs(a) <= scale * 1e-12 {
            return abs(b) <= scale * 1e-12 ? [] : [-c / b]
        }
        let disc = b * b - 4 * a * c
        if disc < 0 { return [] }
        let q = -0.5 * (b + (b >= 0 ? 1 : -1) * disc.squareRoot())
        var roots = [q / a]
        if q != 0 { roots.append(c / q) }
        return roots
    }
}
