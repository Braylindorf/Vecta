import CoreGraphics
import Foundation

enum AnchorRefit {
    static func join(_ a: CubicSegment, _ b: CubicSegment) -> CubicSegment {
        if a.isLine && b.isLine && a.direction(atEnd: true).dot(b.direction(atEnd: false)) > 1 - 1e-13 {
            return .straight(a.p0, b.p3)
        }

        // When this anchor came from subdivision, undo de Casteljau exactly to working precision.
        let left = (a.p3.curveVector - a.c2.curveVector).magnitude
        let right = (b.c1.curveVector - b.p0.curveVector).magnitude
        let t = (left + right) > 0 ? left / (left + right) : 0
        if t > 1e-7, t < 1 - 1e-7, !a.isLine, !b.isLine {
            let start = a.p0.curveVector, end = b.p3.curveVector
            let first = start + (a.c1.curveVector - start) / t
            let last = end + (b.c2.curveVector - end) / (1 - t)
            let candidate = CubicSegment(p0: a.p0, c1: first.curvePoint, c2: last.curvePoint, p3: b.p3)
            let (x, y) = candidate.split(at: t)
            let scale = max(a.controlBox.extent, b.controlBox.extent)
            let error = max(controlError(a, x), controlError(b, y))
            let resolution = max(a.p0.x.ulp, a.p0.y.ulp, b.p3.x.ulp, b.p3.y.ulp) * 8
            if error <= max(scale * 2e-12, resolution) { return candidate }
        }

        let u = a.direction(atEnd: false), v = -b.direction(atEnd: true)
        let aLength = a.length, bLength = b.length, total = aLength + bLength
        guard total > 0, total.isFinite else { return .straight(a.p0, b.p3) }
        let count = 33
        return withUnsafeTemporaryAllocation(of: CurveVector.self, capacity: count) { points in
            withUnsafeTemporaryAllocation(of: Double.self, capacity: count) { parameters in
                for i in 0..<count {
                    let distance = total * Double(i) / Double(count - 1)
                    let curve = distance <= aLength ? a : b
                    let t = distance <= aLength
                        ? CurveEngine.parameter(on: a, at: distance, length: aLength)
                        : CurveEngine.parameter(on: b, at: distance - aLength, length: bLength)
                    points[i] = curve.point(at: t).curveVector
                    parameters[i] = Double(i) / Double(count - 1)
                }
                return FitEngine.leastSquares(UnsafeBufferPointer(points), UnsafeBufferPointer(parameters),
                                              from: 0, to: count - 1, start: u, end: v)
            }
        }
    }

    private static func controlError(_ a: CubicSegment, _ b: CubicSegment) -> Double {
        max((a.p0.curveVector - b.p0.curveVector).magnitude, (a.c1.curveVector - b.c1.curveVector).magnitude,
            (a.c2.curveVector - b.c2.curveVector).magnitude, (a.p3.curveVector - b.p3.curveVector).magnitude)
    }
}
