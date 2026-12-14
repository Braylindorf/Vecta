import CoreGraphics
import Foundation

public extension CubicSegment {
    /// The segment's arc length in document points.
    var length: Double { CurveEngine.arcLength(self) }

    /// The segment parameter at a distance from its start, clamped to the segment.
    func parameter(atDistance distance: Double) -> Double {
        guard !distance.isNaN else { return 0 }
        return CurveEngine.parameter(on: self, at: distance, length: length)
    }

    /// Interior parameters at which either coordinate reaches an extremum.
    var extrema: [Double] {
        let roots = (CurveEngine.extrema(self, axis: 0).array + CurveEngine.extrema(self, axis: 1).array).sorted()
        var result: [Double] = []
        for t in roots where t > 0 && t < 1 && t - (result.last ?? -.infinity) > 1e-12 { result.append(t) }
        return result
    }

    /// Interior parameters at which the signed curvature changes sign.
    var inflections: [Double] {
        guard isFiniteCurve, !isLine else { return [] }
        let (a, b, c) = powerBasis
        let constant = 2 * a.cross(b), linear = 6 * a.cross(c), quadratic = 6 * b.cross(c)
        let coefficients = SIMD8(constant, linear, quadratic, 0, 0, 0, 0, 0)
        return UnitPolynomial.roots(coefficients, degree: 2).array.filter {
            $0 > 0 && $0 < 1 && abs(linear + 2 * quadratic * $0) > max(abs(linear), abs(quadratic)) * 1e-12
        }
    }

    /// Signed curvature in inverse document points. Positive turns clockwise in y-down space.
    /// Returns nil at a stationary point or when the input is invalid.
    func curvature(at t: Double) -> Double? {
        guard isFiniteCurve, t.isFinite else { return nil }
        let v = velocity(t), speed = v.magnitude
        guard speed > 0, speed.isFinite else { return nil }
        return (v / speed).cross(acceleration(t) / speed) / speed
    }
}

public extension Subpath {
    /// Signed algebraic area in square document points, closing open contours with a straight edge.
    /// Positive area means clockwise orientation in document space.
    var area: Double { CurveEngine.signedArea(of: self) }

    /// Whether this contour has positive signed area in document space.
    var isClockwise: Bool { area > 0 }
}

public extension VectorPath {
    /// Signed algebraic area in square document points. Oppositely wound contours subtract their area.
    var area: Double { subpaths.reduce(0) { $0 + $1.area } }

    /// Whether the sum of signed contour areas is positive in document space.
    var isClockwise: Bool { area > 0 }

    /// Location at a distance from the start, traversing contours in order without measuring the gaps.
    /// Distances outside the path clamp to its endpoints.
    func location(atDistance distance: Double) -> PathLocation? {
        guard !distance.isNaN else { return nil }
        var remaining = max(0, distance)
        var last: PathLocation?
        for (index, sub) in subpaths.enumerated() where sub.hasFiniteGeometry && !sub.anchors.isEmpty {
            let measure = SubpathMeasure(sub)
            if remaining <= measure.length { return measure.location(at: remaining, index: index) }
            last = measure.location(at: measure.length, index: index)
            remaining -= measure.length
        }
        return last
    }

    /// Unit tangent at a distance along the path, or nil if the location has no direction.
    func tangent(atDistance distance: Double) -> CGVector? {
        guard let location = location(atDistance: distance) else { return nil }
        let sub = subpaths[location.subpath]
        guard sub.segmentCount > 0 else { return nil }
        let segment = sub.segment(at: location.segment)
        var direction = segment.velocity(location.t).unit
        if direction == .zero {
            direction = location.t == 1 ? segment.direction(atEnd: true)
                : segment.portion(from: location.t, to: 1).direction(atEnd: false)
        }
        return direction == .zero ? nil : CGVector(dx: direction.x, dy: direction.y)
    }

    /// Extracts an ascending distance interval, clamped to the path. Fully included contours keep their closure.
    func trimmed(from start: Double, to end: Double) -> VectorPath {
        guard !start.isNaN, !end.isNaN, end > max(0, start) else { return VectorPath() }
        var base = 0.0
        var result: [Subpath] = []
        for sub in subpaths where sub.hasFiniteGeometry && !sub.anchors.isEmpty {
            if base >= end { break }
            let measure = SubpathMeasure(sub)
            if measure.length > 0, base + measure.length > start {
                result.append(measure.trimmed(from: max(0, start - base), to: min(measure.length, end - base)))
            }
            base += measure.length
        }
        return VectorPath(subpaths: result)
    }
}
