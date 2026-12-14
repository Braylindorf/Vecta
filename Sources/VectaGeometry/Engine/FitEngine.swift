import CoreGraphics
import Foundation

enum FitEngine {
    /// Arc length, in tolerances, over which sampled input measures corners and tangents.
    static let sampleWindow = 4.0

    static func simplify(_ path: VectorPath, tolerance: Double, cornerAngle: Double) -> VectorPath {
        guard tolerance.isFinite, tolerance > 0 else { return path }
        return VectorPath(subpaths: path.subpaths.map { sub in
            guard sub.segmentCount > 1, sub.hasFiniteGeometry else { return sub }
            var points: [CGPoint] = [sub.anchors[0].point]
            var corners: Set<Int> = []
            for i in 0..<sub.segmentCount {
                let current = sub.segment(at: i)
                if i > 0 || sub.isClosed {
                    let previous = sub.segment(at: (i + sub.segmentCount - 1) % sub.segmentCount)
                    if isCorner(previous.direction(atEnd: true), current.direction(atEnd: false), angle: cornerAngle) {
                        corners.insert(points.count - 1)
                    }
                }
                CurveEngine.flatten(current, tolerance: tolerance / 4, into: &points)
            }
            let fitted = fit(points: points, isClosed: sub.isClosed, tolerance: tolerance * 0.75,
                             cornerAngle: cornerAngle, requiredCorners: corners, boundChords: true)
            return fitted.anchors.count < sub.anchors.count ? fitted : sub
        })
    }

    /// Fits cubics through `input`. A positive `window` (document points) treats the samples as noisy hand input:
    /// corners and tangents are measured over that arc length instead of between neighbouring samples, so jitter
    /// does not turn into kinks while a drawn corner (a turn concentrated at one point) stays sharp.
    static func fit(points input: [CGPoint], isClosed: Bool, tolerance: Double, cornerAngle: Double,
                    requiredCorners: Set<Int> = [], boundChords: Bool = false, window: Double = 0) -> Subpath {
        guard tolerance.isFinite, tolerance >= 0, input.allSatisfy(\.isFinitePoint) else { return Subpath() }
        var points: [CurveVector] = []
        var corners: Set<Int> = []
        points.reserveCapacity(input.count + (isClosed ? 1 : 0))
        for (i, point) in input.enumerated() {
            let p = point.curveVector
            if points.last != p { points.append(p) }
            if requiredCorners.contains(i) { corners.insert(points.count - 1) }
        }
        if isClosed, points.count > 1, points.first == points.last {
            if corners.remove(points.count - 1) != nil { corners.insert(0) }
            points.removeLast()
        }
        let count = points.count
        guard count > 2 else { return Subpath(anchors: points.map { Anchor($0.curvePoint) }, isClosed: isClosed) }

        if window > 0 {
            corners.formUnion(windowedCorners(points, closed: isClosed, window: window, angle: cornerAngle))
        } else {
            let interior = isClosed ? 0..<count : 1..<(count - 1)
            for i in interior {
                let previous = points[(i + count - 1) % count], next = points[(i + 1) % count]
                if isCorner((points[i] - previous).unit, (next - points[i]).unit, angle: cornerAngle) { corners.insert(i) }
            }
        }

        if isClosed {
            if let seam = corners.min(), seam > 0 {
                points = Array(points[seam...]) + points[..<seam]
                corners = Set(corners.map { ($0 + count - seam) % count })
            }
            points.append(points[0])
        }

        let last = points.count - 1
        var boundaries = corners.union([0, last]).sorted()
        if isClosed, boundaries.count == 2 { boundaries.insert(last / 2, at: 1) }
        var contour = CurveContour()
        // Without corners a closed contour is one smooth loop, so tangents at its seam look across it.
        let wraps = isClosed && corners.isEmpty
        points.withUnsafeBufferPointer { samples in
            let tangents = SampleTangents(samples: samples, window: window, wraps: wraps)
            withUnsafeTemporaryAllocation(of: Double.self, capacity: points.count) { parameters in
                for i in 0..<(boundaries.count - 1) {
                    let a = boundaries[i], b = boundaries[i + 1]
                    let startCorner = corners.contains(a) || (!isClosed && a == 0)
                    let endCorner = corners.contains(b % count) || (!isClosed && b == last)
                    let start = startCorner ? tangents.leaving(a, step: 1, limit: b)
                        : tangents.smooth(a, low: wraps ? 0 : a, high: wraps ? last : b)
                    let end = endCorner ? tangents.leaving(b, step: -1, limit: a)
                        : -tangents.smooth(b, low: wraps ? 0 : a, high: wraps ? last : b)
                    // Hand-drawn corners and open ends need no tangent continuity, so their handles fit freely.
                    let span = Span(first: a, last: b, start: start, end: end, corner: startCorner,
                                    freeStart: window > 0 && startCorner, freeEnd: window > 0 && endCorner)
                    appendFit(samples, parameters, span, tolerance: tolerance, boundChords: boundChords,
                              tangents: tangents, into: &contour)
                }
            }
        }
        var result = contour.subpath(closed: isClosed)
        if isClosed, !corners.contains(0), !result.anchors.isEmpty, let first = result.anchors.first {
            let incoming = (first.point.curveVector - first.handleIn.curveVector).unit
            let outgoing = (first.handleOut.curveVector - first.point.curveVector).unit
            if incoming.dot(outgoing) > 1 - 1e-10 { result.anchors[0].kind = .smooth }
        }
        return result
    }

    private struct Span {
        var first: Int
        var last: Int
        var start: CurveVector
        var end: CurveVector
        var corner: Bool
        /// The handle at this end is solved for rather than kept on the estimated tangent.
        var freeStart = false
        var freeEnd = false
    }

    private static func appendFit(_ points: UnsafeBufferPointer<CurveVector>,
                                  _ parameters: UnsafeMutableBufferPointer<Double>, _ initial: Span,
                                  tolerance: Double, boundChords: Bool, tangents: SampleTangents,
                                  into contour: inout CurveContour) {
        var pending = [initial]
        while let span = pending.popLast() {
            let a = span.first, b = span.last
            let p = points[a], q = points[b], chord = q - p
            if b == a + 1 {
                let distance = chord.magnitude / 3
                let segment = span.start.dot(chord.unit) > 1 - 1e-12 && span.end.dot(-chord.unit) > 1 - 1e-12
                    ? CubicSegment.straight(p.curvePoint, q.curvePoint)
                    : cubic(p, q, span.start * distance, span.end * distance)
                // A two-sample span has an exact straight fit when the stricter chord guarantee is requested.
                if boundChords, !segment.isLine, max((segment.c1.curveVector - p - chord / 3).magnitude,
                                    (segment.c2.curveVector - q + chord / 3).magnitude) > tolerance {
                    contour.append(.straight(p.curvePoint, q.curvePoint), corner: span.corner)
                } else {
                    contour.append(segment, corner: span.corner)
                }
                continue
            }

            parameters[a] = 0
            var length = 0.0
            for i in (a + 1)...b {
                length += (points[i] - points[i - 1]).magnitude
                parameters[i] = length
            }
            for i in (a + 1)...b { parameters[i] /= length }

            var worst = (error: Double.infinity, index: (a + b) / 2)
            var accepted: CubicSegment?
            for attempt in 0..<5 {
                let segment = (span.freeStart || span.freeEnd ? freeLeastSquares(points, parameters, span) : nil)
                    ?? leastSquares(points, parameters, from: a, to: b, start: span.start, end: span.end)
                worst = maxError(segment, points, parameters, from: a, to: b, boundChords: boundChords)
                if worst.error <= tolerance {
                    accepted = segment
                    break
                }
                if attempt == 4 || worst.error > max(tolerance * 4, length * 0.02) { break }
                reparameterize(segment, points, parameters, from: a, to: b)
            }
            if let accepted {
                contour.append(accepted, corner: span.corner)
            } else {
                // Near-end splits repeatedly rescan a long span on adversarial samples. Keep the work balanced.
                let margin = (b - a) / 8
                let split = worst.index <= a + margin || worst.index >= b - margin ? (a + b) / 2 : worst.index
                let center = tangents.smooth(split, low: a, high: b)
                pending.append(Span(first: split, last: b, start: center, end: span.end, corner: false,
                                    freeEnd: span.freeEnd))
                pending.append(Span(first: a, last: split, start: span.start, end: -center, corner: span.corner,
                                    freeStart: span.freeStart))
            }
        }
    }

    /// Least squares with a free control point at each free end (both coordinates unknown) and a handle length
    /// along the fixed tangent at the other. Nil when the system is singular or the handles fold back or overreach,
    /// which leaves the fixed-tangent solve to handle the span.
    private static func freeLeastSquares(_ points: UnsafeBufferPointer<CurveVector>,
                                         _ parameters: UnsafeMutableBufferPointer<Double>, _ span: Span) -> CubicSegment? {
        let a = span.first, b = span.last
        guard b - a >= 3 else { return nil }
        let p = points[a], q = points[b], chord = q - p
        let length = chord.magnitude
        guard length > 0 else { return nil }
        // Unknowns, in order: c1 (x, y) or the start handle length; then c2 (x, y) or the end handle length.
        let size = (span.freeStart ? 2 : 1) + (span.freeEnd ? 2 : 1)
        var matrix = [Double](repeating: 0, count: size * size), rhs = [Double](repeating: 0, count: size)
        var columns = [CurveVector](repeating: .zero, count: size)
        for i in (a + 1)..<b {
            let t = parameters[i], u = 1 - t
            let b0 = u * u * u, b1 = 3 * t * u * u, b2 = 3 * t * t * u, b3 = t * t * t
            var residual = points[i] - b0 * p - b3 * q
            var k = 0
            if span.freeStart {
                columns[0] = CurveVector(b1, 0); columns[1] = CurveVector(0, b1); k = 2
            } else {
                residual -= b1 * p
                columns[0] = b1 * span.start; k = 1
            }
            if span.freeEnd {
                columns[k] = CurveVector(b2, 0); columns[k + 1] = CurveVector(0, b2)
            } else {
                residual -= b2 * q
                columns[k] = b2 * span.end
            }
            for r in 0..<size {
                rhs[r] += columns[r].dot(residual)
                for c in 0..<size { matrix[r * size + c] += columns[r].dot(columns[c]) }
            }
        }
        guard let solution = solve(matrix, rhs, size: size) else { return nil }
        let c1 = span.freeStart ? CurveVector(solution[0], solution[1]) : p + solution[0] * span.start
        let k = span.freeStart ? 2 : 1
        let c2 = span.freeEnd ? CurveVector(solution[k], solution[k + 1]) : q + solution[k] * span.end
        let out = c1 - p, back = c2 - q
        guard out.dot(chord) > 0, back.dot(chord) < 0, out.magnitude < length * 1.5, back.magnitude < length * 1.5,
              c1.x.isFinite, c1.y.isFinite, c2.x.isFinite, c2.y.isFinite else { return nil }
        return CubicSegment(p0: p.curvePoint, c1: c1.curvePoint, c2: c2.curvePoint, p3: q.curvePoint)
    }

    /// Gaussian elimination with partial pivoting for the small normal-equation systems above.
    private static func solve(_ matrix: [Double], _ rhs: [Double], size: Int) -> [Double]? {
        var m = matrix, x = rhs
        let scale = m.map(abs).max() ?? 0
        guard scale > 0, scale.isFinite else { return nil }
        for column in 0..<size {
            guard let pivot = (column..<size).max(by: { abs(m[$0 * size + column]) < abs(m[$1 * size + column]) }),
                  abs(m[pivot * size + column]) > scale * 1e-12 else { return nil }
            if pivot != column {
                for c in 0..<size { m.swapAt(pivot * size + c, column * size + c) }
                x.swapAt(pivot, column)
            }
            for row in (column + 1)..<size {
                let factor = m[row * size + column] / m[column * size + column]
                for c in column..<size { m[row * size + c] -= factor * m[column * size + c] }
                x[row] -= factor * x[column]
            }
        }
        for row in stride(from: size - 1, through: 0, by: -1) {
            var sum = x[row]
            for c in (row + 1)..<size { sum -= m[row * size + c] * x[c] }
            x[row] = sum / m[row * size + row]
        }
        return x
    }

    /// Schneider's least-squares solve for handle lengths along fixed endpoint tangents.
    static func leastSquares(_ points: UnsafeBufferPointer<CurveVector>, _ parameters: UnsafeBufferPointer<Double>,
                             from a: Int, to b: Int, start: CurveVector, end: CurveVector) -> CubicSegment {
        let p = points[a], q = points[b], chord = q - p
        var c00 = 0.0, c01 = 0.0, c11 = 0.0, x0 = 0.0, x1 = 0.0
        for i in (a + 1)..<b {
            let t = parameters[i], u = 1 - t
            let b1 = 3 * t * u * u, b2 = 3 * t * t * u
            let left = b1 * start, right = b2 * end
            let residual = points[i] - p - (b2 + t * t * t) * chord
            c00 += left.dot(left)
            c01 += left.dot(right)
            c11 += right.dot(right)
            x0 += left.dot(residual)
            x1 += right.dot(residual)
        }
        let determinant = c00 * c11 - c01 * c01
        let length = chord.magnitude
        let alpha = determinant > 0 ? (x0 * c11 - x1 * c01) / determinant : 0
        let beta = determinant > 0 ? (c00 * x1 - c01 * x0) / determinant : 0
        if alpha > length * 1e-8, beta > length * 1e-8, alpha.isFinite, beta.isFinite {
            return cubic(p, q, start * alpha, end * beta)
        }
        return cubic(p, q, start * (length / 3), end * (length / 3))
    }

    private static func leastSquares(_ points: UnsafeBufferPointer<CurveVector>, _ parameters: UnsafeMutableBufferPointer<Double>,
                                     from a: Int, to b: Int, start: CurveVector, end: CurveVector) -> CubicSegment {
        leastSquares(points, UnsafeBufferPointer(parameters), from: a, to: b, start: start, end: end)
    }

    private static func maxError(_ segment: CubicSegment, _ points: UnsafeBufferPointer<CurveVector>,
                                 _ parameters: UnsafeMutableBufferPointer<Double>, from a: Int, to b: Int,
                                 boundChords: Bool) -> (error: Double, index: Int) {
        var maximum = 0.0, index = (a + b) / 2
        for i in (a + 1)...b {
            var error = i == b ? 0 : (segment.point(at: parameters[i]).curveVector - points[i]).magnitude
            if boundChords {
                // Subtract the paired straight chord as a cubic. Its convex hull bounds the
                // entire continuous error, including points between the two input samples.
                let piece = segment.portion(from: parameters[i - 1], to: parameters[i])
                let p = points[i - 1], q = points[i], d = (q - p) / 3
                let h1 = piece.isLine ? piece.p0.curveVector + piece.velocity(0) / 3 : piece.c1.curveVector
                let h2 = piece.isLine ? piece.p3.curveVector - piece.velocity(0) / 3 : piece.c2.curveVector
                error = max(error, (h1 - p - d).magnitude, (h2 - q + d).magnitude)
            }
            if error > maximum { maximum = error; index = min(b - 1, i) }
        }
        return (maximum, index)
    }

    private static func reparameterize(_ s: CubicSegment, _ points: UnsafeBufferPointer<CurveVector>,
                                       _ parameters: UnsafeMutableBufferPointer<Double>, from a: Int, to b: Int) {
        for i in (a + 1)..<b {
            let t = parameters[i]
            let difference = s.point(at: t).curveVector - points[i]
            let v = s.velocity(t), acceleration = s.acceleration(t)
            let denominator = v.dot(v) + difference.dot(acceleration)
            if denominator <= 0 { continue }
            let next = t - difference.dot(v) / denominator
            if next > parameters[i - 1], next < parameters[i + 1], next.isFinite { parameters[i] = next }
        }
    }

    static func isCorner(_ incoming: CurveVector, _ outgoing: CurveVector, angle: Double) -> Bool {
        guard incoming != .zero, outgoing != .zero else { return false }
        return incoming.dot(outgoing) < cos(max(0, min(.pi, angle)))
    }

    /// Corners of hand-drawn samples: where the direction turns by more than `angle` across `window` of arc length
    /// on each side, the turn is concentrated (most of it already happens within half the window, which a rounded
    /// bend does not do), and no stronger turn lies within the window.
    static func windowedCorners(_ points: [CurveVector], closed: Bool, window: Double, angle: Double) -> Set<Int> {
        let count = points.count
        guard count > 2, window.isFinite, window > 0 else { return [] }
        let limit = cos(max(0, min(.pi, angle)))
        func reach(_ i: Int, _ step: Int, _ length: Double) -> (index: Int, distance: Double) {
            var j = i, distance = 0.0
            for _ in 0..<(count - 1) {
                var next = j + step
                if closed { next = (next + count) % count } else if next < 0 || next >= count { break }
                distance += (points[next] - points[j]).magnitude
                j = next
                if distance >= length { break }
            }
            return (j, distance)
        }
        func turn(_ i: Int, _ length: Double) -> (cosine: Double, complete: Bool) {
            let (a, da) = reach(i, -1, length), (b, db) = reach(i, 1, length)
            let u = (points[i] - points[a]).unit, v = (points[b] - points[i]).unit
            guard u != .zero, v != .zero else { return (1, false) }
            return (u.dot(v), da >= length / 2 && db >= length / 2)
        }
        var strength = [Double](repeating: 0, count: count)
        for i in (closed ? 0..<count : 1..<(count - 1)) {
            let full = turn(i, window)
            guard full.complete, full.cosine < limit else { continue }
            let fullAngle = acos(max(-1, min(1, full.cosine)))
            let half = turn(i, window / 2)
            let halfAngle = acos(max(-1, min(1, half.cosine)))
            guard halfAngle >= 0.75 * fullAngle else { continue }
            strength[i] = fullAngle
        }
        var corners: Set<Int> = []
        for i in 0..<count where strength[i] > 0 {
            var isPeak = true
            for step in [-1, 1] {
                var j = i, distance = 0.0
                for _ in 0..<(count - 1) {
                    var next = j + step
                    if closed { next = (next + count) % count } else if next < 0 || next >= count { break }
                    distance += (points[next] - points[j]).magnitude
                    j = next
                    if distance > window || j == i { break }
                    // Ties go to the earlier sample so a plateau yields one corner.
                    if strength[j] > strength[i] || (strength[j] == strength[i] && step < 0) { isPeak = false; break }
                }
                if !isPeak { break }
            }
            if isPeak { corners.insert(tip(of: i)) }
        }
        return corners

        /// The sample farthest from the chord across the window: where a drawn corner's point actually is, which
        /// the window's turn measure only finds to within a sample or two.
        func tip(of i: Int) -> Int {
            let (a, _) = reach(i, -1, window), (b, _) = reach(i, 1, window)
            let base = points[b] - points[a]
            let direction = base.unit
            guard direction != .zero else { return i }
            func offset(_ j: Int) -> Double { abs((points[j] - points[a]).cross(direction)) }
            var best = i, bestOffset = offset(i)
            for step in [-1, 1] {
                var j = i, distance = 0.0
                for _ in 0..<(count - 1) {
                    var next = j + step
                    if closed { next = (next + count) % count } else if next < 0 || next >= count { break }
                    distance += (points[next] - points[j]).magnitude
                    j = next
                    if distance > window / 2 || j == a || j == b { break }
                    if offset(j) > bestOffset { best = j; bestOffset = offset(j) }
                }
            }
            return best
        }
    }

    static func middleTangent(_ previous: CurveVector, _ point: CurveVector, _ next: CurveVector) -> CurveVector {
        let left = (point - previous).unit, right = (next - point).unit
        let bisector = (left + right).unit
        return bisector == .zero ? right : bisector
    }

    private static func cubic(_ p: CurveVector, _ q: CurveVector, _ h0: CurveVector, _ h1: CurveVector) -> CubicSegment {
        CubicSegment(p0: p.curvePoint, c1: (p + h0).curvePoint, c2: (q + h1).curvePoint, p3: q.curvePoint)
    }
}

/// Tangent estimates at samples. With a zero window they use the neighbouring samples (exact input); with a positive
/// window they compare the centroids of the samples within half the window on either side, which averages out
/// hand jitter while staying second-order accurate on a smooth curve.
struct SampleTangents {
    let samples: UnsafeBufferPointer<CurveVector>
    let window: Double
    /// The samples form a closed loop whose last sample repeats the first; windows may run across the seam.
    let wraps: Bool

    private var last: Int { samples.count - 1 }

    private func sample(_ k: Int) -> CurveVector {
        guard wraps, last > 0 else { return samples[k] }
        return samples[((k % last) + last) % last]
    }

    /// The tangent through a smooth sample, using samples between `low` and `high`.
    func smooth(_ i: Int, low: Int, high: Int) -> CurveVector {
        if window <= 0 || last < 2 {
            let before = i > low ? i - 1 : (wraps ? last - 1 : i)
            let after = i < high ? i + 1 : (wraps ? 1 : i)
            return FitEngine.middleTangent(sample(before), samples[i], sample(after))
        }
        let left = centroid(i, step: -1, limit: wraps ? i - last + 1 : low)
        let right = centroid(i, step: 1, limit: wraps ? i + last - 1 : high)
        let direction = (right - left).unit
        if direction != .zero { return direction }
        return FitEngine.middleTangent(sample(i - 1), samples[i], sample(i + 1))
    }

    /// The direction leaving sample `i` toward `limit` (a corner or an open end).
    func leaving(_ i: Int, step: Int, limit: Int) -> CurveVector {
        let next = samples[i + step]
        if window <= 0 { return (next - samples[i]).unit }
        let direction = (centroid(i, step: step, limit: limit) - samples[i]).unit
        return direction != .zero ? direction : (next - samples[i]).unit
    }

    /// The mean of the samples from `i + step` onward until half the window is covered, not passing `limit`.
    private func centroid(_ i: Int, step: Int, limit: Int) -> CurveVector {
        var sum = CurveVector.zero, count = 0.0, distance = 0.0
        var k = i
        while k != limit, distance < window / 2 {
            let next = k + step
            distance += (sample(next) - sample(k)).magnitude
            sum += sample(next)
            count += 1
            k = next
        }
        return count > 0 ? sum / count : samples[i]
    }
}
