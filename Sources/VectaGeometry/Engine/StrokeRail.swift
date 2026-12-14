import CoreGraphics
import Foundation

/// Samples the swept normal cross-section and builds cubic rails with its exact endpoint
/// derivative wherever the centerline has nonzero speed.
struct StrokeSection {
    var center: CurveVector
    var direction: CurveVector
    var radii: CurveVector
    var leftVelocity: CurveVector = .zero
    var rightVelocity: CurveVector = .zero

    var left: CurveVector { center + radii.x * direction.leftNormal }
    var right: CurveVector { center - radii.y * direction.leftNormal }
}

struct StrokeRail {
    let curve: CubicSegment
    let profile: StrokeProfile
    let pathLength: Double
    let startDistance: Double
    let endDistance: Double

    func section(at t: Double) -> StrokeSection {
        let center = curve.point(at: t).curveVector
        let velocity = curve.velocity(t)
        let speed = velocity.magnitude
        let acceleration = curve.acceleration(t)
        let stationaryEnd = (t == 0 || t == 1) && speed <= acceleration.magnitude * 2e-14
        let direction = speed > 0 && !stationaryEnd ? velocity / speed : curve.direction(atEnd: t > 0.5)
        let distance: Double
        if !profile.varies || t == 0 { distance = startDistance }
        else if t == 1 { distance = endDistance }
        else { distance = startDistance + CurveEngine.arcLength(curve, to: t) }
        let width = profile.sample(at: distance, length: pathLength)
        let normal = direction.leftNormal
        let normalVelocity = speed > 0 && !stationaryEnd
            ? (acceleration.dot(normal) / speed) * normal.leftNormal : .zero
        let radiusVelocity = speed * width.slope
        return StrokeSection(center: center, direction: direction, radii: width.radius,
                             leftVelocity: velocity + width.radius.x * normalVelocity + radiusVelocity.x * normal,
                             rightVelocity: velocity - width.radius.y * normalVelocity - radiusVelocity.y * normal)
    }

    func append(to strip: inout StrokeStrip, output: inout [Subpath]) {
        let a = section(at: 0), b = section(at: 1)
        let width = max(a.radii.x, a.radii.y, b.radii.x, b.radii.y, profile.halfWidth)
        let tolerance = max(min(0.0025, width * 1e-3), width * 2e-6, curve.controlBox.extent * 1e-11,
                            max(curve.p0.x.ulp, curve.p0.y.ulp, curve.p3.x.ulp, curve.p3.y.ulp) * 8)
        subdivide(from: 0, to: 1, a: a, b: b, tolerance: tolerance, depth: 0, strip: &strip, output: &output)
    }

    private func subdivide(from t0: Double, to t1: Double, a: StrokeSection, b: StrokeSection,
                           tolerance: Double, depth: Int, strip: inout StrokeStrip, output: inout [Subpath]) {
        let step = t1 - t0
        let left: CubicSegment, right: CubicSegment
        if curve.isLine && a.radii == b.radii && !profile.varies {
            left = .straight(a.left.curvePoint, b.left.curvePoint)
            right = .straight(a.right.curvePoint, b.right.curvePoint)
        } else {
            left = rail(a.left, b.left, a.leftVelocity, b.leftVelocity, step: step)
            right = rail(a.right, b.right, a.rightVelocity, b.rightVelocity, step: step)
        }

        if !curve.isLine || profile.varies {
            let middle = section(at: (t0 + t1) / 2)
            let first = section(at: t0 + step / 4), last = section(at: t1 - step / 4)
            func error(_ s: StrokeSection, at parameter: Double) -> Double {
                max((left.point(at: parameter).curveVector - s.left).magnitude,
                    (right.point(at: parameter).curveVector - s.right).magnitude)
            }
            let maxError = max(error(first, at: 0.25), error(middle, at: 0.5), error(last, at: 0.75))
            if maxError > tolerance || min(a.direction.dot(middle.direction), middle.direction.dot(b.direction)) < 0.82 {
                if depth < 32 {
                    subdivide(from: t0, to: (t0 + t1) / 2, a: a, b: middle, tolerance: tolerance, depth: depth + 1,
                              strip: &strip, output: &output)
                    subdivide(from: (t0 + t1) / 2, to: t1, a: middle, b: b, tolerance: tolerance, depth: depth + 1,
                              strip: &strip, output: &output)
                } else {
                    // Extremely small cusp neighborhoods can have unbounded offset derivatives.
                    // A last-resort chord uses actual cross-sections and cannot overshoot them.
                    var previous = a
                    for next in [first, middle, last, b] {
                        strip.append(left: .straight(previous.left.curvePoint, next.left.curvePoint),
                                     right: .straight(previous.right.curvePoint, next.right.curvePoint), into: &output)
                        previous = next
                    }
                }
                return
            }
        }
        strip.append(left: left, right: right, into: &output)
    }

    private func rail(_ a: CurveVector, _ b: CurveVector, _ v0: CurveVector, _ v1: CurveVector, step: Double) -> CubicSegment {
        let c1 = a + (step / 3) * v0, c2 = b - (step / 3) * v1
        if !c1.x.isFinite || !c1.y.isFinite || !c2.x.isFinite || !c2.y.isFinite { return .straight(a.curvePoint, b.curvePoint) }
        return CubicSegment(p0: a.curvePoint, c1: c1.curvePoint, c2: c2.curvePoint, p3: b.curvePoint)
    }
}

/// Ordinary sections share the same two rails. When consecutive normals cross within the
/// stroke, the swept strip folds. Emit both lobes with positive winding so neither cancels
/// another part of the stroke.
struct StrokeStrip {
    private var left = CurveContour()
    private var right = CurveContour()

    mutating func append(left a: CubicSegment, right b: CubicSegment, into output: inout [Subpath]) {
        let start = CubicSegment.straight(a.p0, b.p0), end = CubicSegment.straight(a.p3, b.p3)
        if let hit = CurveEngine.lineParameters(start.p0.curveVector, start.velocity(0), end.p0.curveVector, end.velocity(0)),
           hit.first > 1e-10, hit.first < 1 - 1e-10, hit.second > 1e-10, hit.second < 1 - 1e-10 {
            finish(into: &output)
            let cross = start.point(at: hit.first)
            addLobe(a, through: cross, to: &output)
            addLobe(b, through: cross, to: &output)
        } else {
            left.append(a)
            right.append(b)
        }
    }

    mutating func finish(into output: inout [Subpath]) {
        guard !left.anchors.isEmpty, let rightEnd = right.anchors.last else { return }
        left.appendLine(to: rightEnd.point)
        let reversed = right.subpath(closed: false).reversed()
        for i in 0..<reversed.segmentCount { left.append(reversed.segment(at: i)) }
        let loop = left.subpath(closed: true)
        // Left rail forward and right rail backward normally has positive signed area.
        output.append(loop)
        left = CurveContour()
        right = CurveContour()
    }

    private func addLobe(_ rail: CubicSegment, through cross: CGPoint, to output: inout [Subpath]) {
        var contour = CurveContour()
        contour.append(rail)
        contour.appendLine(to: cross)
        appendPositive(contour, to: &output)
    }
}

func appendPositive(_ contour: CurveContour, to output: inout [Subpath]) {
    let sub = contour.subpath(closed: true)
    let area = sub.area
    if area != 0, area.isFinite { output.append(area > 0 ? sub : sub.reversed()) }
}
