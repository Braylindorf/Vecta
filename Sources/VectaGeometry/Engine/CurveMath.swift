import CoreGraphics
import Foundation

typealias CurveVector = SIMD2<Double>

extension CGPoint {
    var curveVector: CurveVector { CurveVector(x, y) }
    var isFinitePoint: Bool { x.isFinite && y.isFinite }
}

extension SIMD2<Double> {
    var curvePoint: CGPoint { CGPoint(x: x, y: y) }
    var magnitude: Double { hypot(x, y) }
    var magnitudeSquared: Double { dot(self) }
    var unit: Self {
        let length = magnitude
        return length > 0 && length.isFinite ? self / length : .zero
    }
    // Document space is y down.
    var leftNormal: Self { Self(y, -x) }

    func dot(_ other: Self) -> Double { x * other.x + y * other.y }
    func cross(_ other: Self) -> Double { x * other.y - y * other.x }
}

extension CubicSegment {
    var isFiniteCurve: Bool { p0.isFinitePoint && c1.isFinitePoint && c2.isFinitePoint && p3.isFinitePoint }
    var reversedCurve: Self { Self(p0: p3, c1: c2, c2: c1, p3: p0) }

    static func straight(_ a: CGPoint, _ b: CGPoint) -> Self {
        Self(p0: a, c1: a, c2: b, p3: b)
    }

    // Power basis coefficients relative to the first point, avoiding large absolute-coordinate cancellation.
    var powerBasis: (linear: CurveVector, quadratic: CurveVector, cubic: CurveVector) {
        let a = c1.curveVector - p0.curveVector
        let b = c2.curveVector - c1.curveVector
        let c = p3.curveVector - c2.curveVector
        return (3 * a, 3 * (b - a), (c - b) - (b - a))
    }

    func velocity(_ t: Double) -> CurveVector {
        if isLine { return p3.curveVector - p0.curveVector }
        let a = c1.curveVector - p0.curveVector
        let b = c2.curveVector - c1.curveVector
        let c = p3.curveVector - c2.curveVector
        let u = 1 - t
        return 3 * ((u * u) * a + (2 * u * t) * b + (t * t) * c)
    }

    func acceleration(_ t: Double) -> CurveVector {
        if isLine { return .zero }
        let (_, b, c) = powerBasis
        return 2 * b + (6 * t) * c
    }

    // The first non-zero endpoint derivative, pointing in the direction of travel.
    func direction(atEnd end: Bool) -> CurveVector {
        let s = end ? reversedCurve : self
        let origin = s.p0.curveVector
        let first = s.c1.curveVector - origin, second = s.c2.curveVector - origin, last = s.p3.curveVector - origin
        let scale = max(first.magnitude, second.magnitude, last.magnitude)
        let threshold = scale * 64 * Double.ulpOfOne
        let delta = first.magnitude > threshold ? first : (second.magnitude > threshold ? second : last)
        return end ? -delta.unit : delta.unit
    }

    func portion(from a: Double, to b: Double) -> Self {
        if a == 0 && b == 1 { return self }
        if isLine { return .straight(point(at: a), point(at: b)) }
        if a == b { return .straight(point(at: a), point(at: a)) }
        let prefix = b == 1 ? self : split(at: b).0
        return a == 0 ? prefix : prefix.split(at: a / b).1
    }

    var controlBox: CurveBox {
        let a = p0.curveVector, b = c1.curveVector, c = c2.curveVector, d = p3.curveVector
        return CurveBox(
            low: CurveVector(min(a.x, b.x, c.x, d.x), min(a.y, b.y, c.y, d.y)),
            high: CurveVector(max(a.x, b.x, c.x, d.x), max(a.y, b.y, c.y, d.y))
        )
    }
}

struct CurveBox {
    var low: CurveVector
    var high: CurveVector

    var extent: Double { max(high.x - low.x, high.y - low.y) }

    func overlaps(_ other: Self, margin: Double = 0) -> Bool {
        low.x <= other.high.x + margin && other.low.x <= high.x + margin
            && low.y <= other.high.y + margin && other.low.y <= high.y + margin
    }

    func squaredDistance(to point: CurveVector) -> Double {
        let dx = max(0, low.x - point.x, point.x - high.x)
        let dy = max(0, low.y - point.y, point.y - high.y)
        return dx * dx + dy * dy
    }
}

extension Subpath {
    var hasFiniteGeometry: Bool {
        anchors.allSatisfy { $0.point.isFinitePoint && $0.handleIn.isFinitePoint && $0.handleOut.isFinitePoint }
    }
}

/// Assemble a contiguous run of cubics, sharing consecutive endpoints and folding the closing anchor.
struct CurveContour {
    private(set) var anchors: [Anchor] = []

    mutating func append(_ segment: CubicSegment, corner: Bool = false) {
        if anchors.isEmpty { anchors.append(Anchor(segment.p0)) }
        if let last = anchors.last, last.point != segment.p0 {
            anchors.append(Anchor(segment.p0))
        }
        let index = anchors.count - 1
        anchors[index].handleOut = segment.c1
        if !corner {
            let a = (segment.p0.curveVector - anchors[index].handleIn.curveVector).unit
            let b = (segment.c1.curveVector - segment.p0.curveVector).unit
            if a.dot(b) > 1 - 1e-10 { anchors[index].kind = .smooth }
        }
        anchors.append(Anchor(point: segment.p3, handleIn: segment.c2, handleOut: segment.p3))
    }

    mutating func appendLine(to point: CGPoint) {
        if let last = anchors.last, last.point != point {
            append(.straight(last.point, point), corner: true)
        }
    }

    func subpath(closed: Bool) -> Subpath {
        var result = anchors
        if closed, result.count > 1, let last = result.last, last.point == result[0].point {
            result[0].handleIn = last.handleIn
            result.removeLast()
        }
        return Subpath(anchors: result, isClosed: closed)
    }
}
