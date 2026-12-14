import CoreGraphics
import Foundation

struct CornerFillet {
    var incoming: Double
    var outgoing: Double
    var center: CurveVector
    var sweep: Double

    static func make(incoming a: CubicSegment, outgoing b: CubicSegment, radius: Double) -> Self? {
        let u = a.direction(atEnd: true), v = b.direction(atEnd: false)
        guard u != .zero, v != .zero else { return nil }
        let turn = atan2(u.cross(v), u.dot(v))
        guard abs(turn) > 1e-5, abs(turn) < .pi - 1e-5 else { return nil }
        let tangent = tan(abs(turn) / 2)
        let aLength = a.length, bLength = b.length
        guard aLength > 0, bLength > 0 else { return nil }
        let aLimit = CurveEngine.parameter(on: a, at: aLength / 2, length: aLength)
        let bLimit = CurveEngine.parameter(on: b, at: bLength / 2, length: bLength)
        let sign = turn > 0 ? -1.0 : 1.0
        let limit = min(radius, min(aLength, bLength) / (2 * tangent))
        if a.isLine, b.isLine {
            let cut = limit * tangent
            let t = 1 - cut / aLength, s = cut / bLength
            let center = a.point(at: t).curveVector + sign * limit * u.leftNormal
            return Self(incoming: t, outgoing: s, center: center, sweep: turn)
        }

        func solve(_ radius: Double) -> Self? {
            let cut = radius * tangent
            var t = CurveEngine.parameter(on: a, at: aLength - cut, length: aLength)
            var s = CurveEngine.parameter(on: b, at: cut, length: bLength)
            let epsilon = max(radius * 1e-9, max(a.p3.x.ulp, a.p3.y.ulp) * 8)
            for _ in 0..<20 {
                let da = a.velocity(t), db = b.velocity(s)
                let na = da.unit.leftNormal, nb = db.unit.leftNormal
                guard na != .zero, nb != .zero else { return nil }
                let centerA = a.point(at: t).curveVector + sign * radius * na
                let centerB = b.point(at: s).curveVector + sign * radius * nb
                let residual = (centerB - centerA).magnitude
                if residual <= epsilon {
                    let sweep = atan2(na.cross(nb), na.dot(nb))
                    guard sweep * turn > 0 else { return nil }
                    return Self(incoming: t, outgoing: s, center: (centerA + centerB) / 2, sweep: sweep)
                }
                let ka = a.curvature(at: t) ?? 0, kb = b.curvature(at: s) ?? 0
                guard let (dt, ds) = CurveEngine.lineParameters(centerA, (1 + sign * radius * ka) * da,
                                                               centerB, (1 + sign * radius * kb) * db)
                else { return nil }
                var step = 1.0
                while step > 0.001 {
                    let nextT = t + step * dt, nextS = s + step * ds
                    if nextT >= aLimit - 1e-12, nextT < 1, nextS > 0, nextS <= bLimit + 1e-12 {
                        let pa = a.point(at: nextT).curveVector + sign * radius * a.velocity(nextT).unit.leftNormal
                        let pb = b.point(at: nextS).curveVector + sign * radius * b.velocity(nextS).unit.leftNormal
                        if (pb - pa).magnitude < residual { t = nextT; s = nextS; break }
                    }
                    step /= 2
                }
                if step <= 0.001 { return nil }
            }
            return nil
        }

        if let full = solve(limit) { return full }
        var low = 0.0, high = limit
        var best: Self?
        for _ in 0..<12 {
            let mid = (low + high) / 2
            if let smaller = solve(mid) { best = smaller; low = mid } else { high = mid }
        }
        return best
    }
}
