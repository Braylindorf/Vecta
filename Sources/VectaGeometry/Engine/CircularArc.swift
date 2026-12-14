import CoreGraphics
import Foundation

enum CircularArc {
    /// Cubic approximation using at most quarter-circle pieces. Unequal radii interpolate
    /// smoothly between endpoints, used where a variable-width stroke crosses its closed seam.
    static func append(from start: CurveVector, to end: CurveVector, around center: CurveVector,
                       sweep: Double, into contour: inout CurveContour) {
        let a = start - center, b = end - center
        guard sweep.isFinite, abs(sweep) > 1e-12, a != .zero, b != .zero else {
            contour.appendLine(to: end.curvePoint)
            return
        }
        let count = Int(ceil(abs(sweep) / (.pi / 2)))
        let angle = atan2(a.y, a.x), step = sweep / Double(count)
        let handle = (4.0 / 3) * tan(step / 4)
        let startRadius = a.magnitude, endRadius = b.magnitude
        var last = a
        var lastPoint = start.curvePoint
        for i in 1...count {
            let t = Double(i) / Double(count)
            let radius = startRadius + (endRadius - startRadius) * t * t * (3 - 2 * t)
            let theta = angle + Double(i) * step
            let ray = i == count ? b : radius * CurveVector(cos(theta), sin(theta))
            let point = i == count ? end.curvePoint : (center + ray).curvePoint
            let c1 = (lastPoint.curveVector - handle * last.leftNormal).curvePoint
            let c2 = (point.curveVector + handle * ray.leftNormal).curvePoint
            contour.append(CubicSegment(p0: lastPoint, c1: c1, c2: c2, p3: point))
            last = ray
            lastPoint = point
        }
    }
}
