import CoreGraphics
import Foundation
import Testing
@testable import VectaGeometry

/// Hand-drawn input: samples 2 pt apart with alternating ±0.6 pt jitter, fitted at 2.5 pt (the Pencil's fidelity
/// at 100% zoom).
@Suite struct FreehandFitTests {
    static let tolerance = 2.5

    static func jittered(_ points: [CGPoint]) -> [CGPoint] {
        guard points.count > 2 else { return points }
        return points.enumerated().map { i, p in
            guard i > 0, i < points.count - 1 else { return p }
            let a = points[i - 1], b = points[i + 1]
            let d = CGVector(dx: b.x - a.x, dy: b.y - a.y)
            let length = hypot(d.dx, d.dy)
            let sign: CGFloat = i.isMultiple(of: 2) ? 0.6 : -0.6
            return CGPoint(x: p.x - d.dy / length * sign, y: p.y + d.dx / length * sign)
        }
    }

    /// Points every `spacing` along a polyline through `corners`.
    static func resampled(_ corners: [CGPoint], spacing: Double) -> [CGPoint] {
        var out = [corners[0]]
        for (a, b) in zip(corners, corners.dropFirst()) {
            let length = hypot(b.x - a.x, b.y - a.y)
            let steps = max(1, Int((length / spacing).rounded()))
            for k in 1...steps {
                let t = CGFloat(k) / CGFloat(steps)
                out.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
            }
        }
        return out
    }

    /// Largest turn (degrees) at an interior anchor between its arriving and leaving directions.
    static func sharpestTurn(_ sub: Subpath, excluding: Set<Int> = []) -> Double {
        var worst = 0.0
        let n = sub.anchors.count
        for i in 0..<n where (sub.isClosed || (i > 0 && i < n - 1)) && !excluding.contains(i) {
            let incoming = sub.segment(at: (i + n - 1) % n), outgoing = sub.segment(at: i)
            let u = incoming.tangent(at: 1), v = outgoing.tangent(at: 0)
            let cosine = Double((u.dx * v.dx + u.dy * v.dy) / (hypot(u.dx, u.dy) * hypot(v.dx, v.dy)))
            worst = max(worst, acos(max(-1, min(1, cosine))) * 180 / .pi)
        }
        return worst
    }

    static func maxDistance(_ samples: [CGPoint], to sub: Subpath) -> Double {
        let path = VectorPath(sub)
        return samples.map { path.nearestLocation(to: $0)?.distance ?? .infinity }.max() ?? 0
    }

    /// Sign changes of the turning direction along the fitted curve, ignoring stretches flatter than a 200 pt radius.
    static func turnReversals(_ sub: Subpath) -> Int {
        var signs: [Double] = []
        for segment in sub.segments {
            for k in 1..<16 {
                guard let curvature = segment.curvature(at: Double(k) / 16), abs(curvature) > 5e-3 else { continue }
                signs.append(curvature)
            }
        }
        return zip(signs, signs.dropFirst()).filter { $0 * $1 < 0 }.count
    }

    @Test func jitteredSineComesOutSmooth() {
        let clean = stride(from: 0.0, through: 480, by: 2).map { x in CGPoint(x: x, y: 40 * sin(x * 2 * .pi / 160)) }
        let samples = Self.jittered(clean)
        let fit = PathFitter.fit(points: samples, tolerance: Self.tolerance)
        // Before windowed corners this fit had 41 anchors, 29 of them corners turning by up to 69°.
        #expect(!fit.anchors.dropFirst().dropLast().contains { $0.kind == .corner })
        #expect(Self.sharpestTurn(fit) < 1)
        #expect(Self.maxDistance(samples, to: fit) <= Self.tolerance)
        #expect(Self.turnReversals(fit) == 5)
        #expect(fit.anchors.count <= 14)
    }

    @Test func jitteredCircleStaysOneSmoothLoop() {
        let clean = (0..<126).map { i in
            let a = Double(i) / 126 * 2 * .pi
            return CGPoint(x: 200 + 40 * cos(a), y: 200 + 40 * sin(a))
        }
        let samples = Self.jittered(clean + [clean[0]])
        let fit = PathFitter.fit(points: samples, isClosed: true, tolerance: Self.tolerance)
        #expect(fit.isClosed)
        #expect(fit.anchors.allSatisfy { $0.kind == .smooth })
        #expect(Self.sharpestTurn(fit) < 1)
        #expect(Self.maxDistance(samples, to: fit) <= Self.tolerance)
        #expect(fit.anchors.count <= 6)
    }

    @Test func jitteredStraightLineIsOneSegment() {
        let samples = Self.jittered(Self.resampled([CGPoint(x: 10, y: 10), CGPoint(x: 310, y: 160)], spacing: 2))
        let fit = PathFitter.fit(points: samples, tolerance: Self.tolerance)
        #expect(fit.anchors.count == 2)
        #expect(Self.maxDistance(samples, to: fit) <= Self.tolerance)
    }

    @Test func drawnVKeepsItsCorner() {
        let tip = CGPoint(x: 100, y: 200)
        let samples = Self.jittered(Self.resampled([CGPoint(x: 0, y: 0), tip, CGPoint(x: 200, y: 0)], spacing: 2))
        let fit = PathFitter.fit(points: samples, tolerance: Self.tolerance)
        let corners = fit.anchors.indices.dropFirst().dropLast().filter { fit.anchors[$0].kind == .corner }
        #expect(corners.count == 1)
        if let corner = corners.first {
            #expect(hypot(fit.anchors[corner].point.x - tip.x, fit.anchors[corner].point.y - tip.y) <= Self.tolerance)
            #expect(Self.sharpestTurn(fit, excluding: [corner]) < 1)
        }
        #expect(fit.anchors.count <= 5)
        #expect(Self.maxDistance(samples, to: fit) <= Self.tolerance)
    }

    @Test func drawnSquareKeepsFourCorners() {
        let square = [CGPoint(x: 0, y: 0), CGPoint(x: 120, y: 0), CGPoint(x: 120, y: 120), CGPoint(x: 0, y: 120), CGPoint(x: 0, y: 0)]
        let samples = Self.jittered(Self.resampled(square, spacing: 2))
        let fit = PathFitter.fit(points: samples, isClosed: true, tolerance: Self.tolerance)
        #expect(fit.isClosed)
        let corners = fit.anchors.filter { $0.kind == .corner }.map(\.point)
        #expect(corners.count == 4)
        // Each corner lands on a sample within a sample spacing and the jitter of the true corner.
        for c in square.dropLast() {
            #expect(corners.contains { hypot($0.x - c.x, $0.y - c.y) <= Self.tolerance })
        }
        #expect(fit.anchors.count <= 8)
        #expect(Self.maxDistance(samples, to: fit) <= Self.tolerance)
    }
}
