// Curve–curve intersection for the boolean engine: overlaps, T-junctions and crossings of two Béziers.
import Foundation

extension BooleanEngine {
    /// A point both curves pass through: parameter `s` on the first, `t` on the second.
    struct Hit: Sendable {
        var s: Double
        var t: Double
    }

    /// Work limit for one pair of curves, in subdivision steps. Two curves that hug each other for a long
    /// stretch without being coincident can exhaust it; the operation then falls back to CoreGraphics.
    static let pairBudget = 40_000

    /// The points where two curves meet, and whether they coincide along a stretch.
    struct Meeting: Sendable {
        var hits: [Hit]
        var overlap: Bool
    }

    /// Every point where `a` and `b` meet, or nil when the pair needed more work than `pairBudget`.
    ///
    /// Ends of one curve lying on the other are reported first (shared vertices, T-junctions). When the curves
    /// coincide along a stretch, only the ends of that stretch are reported: the arrangement then merges the
    /// pieces between them into one edge. Otherwise crossings and touches come from recursive subdivision,
    /// pruned by bounding boxes and fat lines, down to pieces flat within `tol.flat`, whose chords are
    /// intersected and refined with Newton iteration on the original curves.
    static func intersections(_ a: Curve, _ b: Curve, tol: Tolerance) -> Meeting? {
        guard a.controlBox.overlaps(b.controlBox, slack: tol.snap) else { return Meeting(hits: [], overlap: false) }
        var ends: [(hit: Hit, distance: Double)] = []
        for (q, t) in [(b.p0, 0.0), (b.p3, 1.0)] {
            let n = a.nearest(to: q)
            if n.distance <= tol.snap { ends.append((Hit(s: n.t, t: t), n.distance)) }
        }
        for (q, s) in [(a.p0, 0.0), (a.p3, 1.0)] {
            let n = b.nearest(to: q)
            if n.distance <= tol.snap { ends.append((Hit(s: s, t: n.t), n.distance)) }
        }
        if ends.count >= 2, isOverlap(a, b, ends.map(\.hit), tol: tol) {
            return Meeting(hits: ends.map(\.hit), overlap: true)
        }
        var hits = ends.filter { $0.distance <= tol.snap }.map(\.hit)
        if a.isLine && b.isLine {
            if let h = lineCrossing(a.p0, a.p3, b.p0, b.p3, slack: 0) { hits.append(h) }
            return Meeting(hits: hits, overlap: false)
        }
        var raw: [Hit] = []
        var budget = pairBudget
        guard subdivide(a, 0, 1, b, 0, 1, depth: 0, tol: tol, budget: &budget, into: &raw) else { return nil }
        raw.sort { $0.s < $1.s }
        var last: Hit?
        for h in raw {
            if let l = last, abs(l.s - h.s) < 1e-12, abs(l.t - h.t) < 1e-12 { continue }
            last = h
            let (refined, gap) = refine(a, b, h)
            if gap <= tol.snap { hits.append(refined) }
        }
        return Meeting(hits: hits, overlap: false)
    }

    /// Whether two curves coincide between the two ends in `ends` that lie furthest apart.
    private static func isOverlap(_ a: Curve, _ b: Curve, _ ends: [Hit], tol: Tolerance) -> Bool {
        var lo = ends[0], hi = ends[0]
        for e in ends {
            if e.s < lo.s { lo = e }
            if e.s > hi.s { hi = e }
        }
        guard abs(hi.t - lo.t) > 1e-9,
              distance(a.point(at: lo.s), a.point(at: hi.s)) > tol.snap * 4 else { return false }
        for k in 1...7 {
            let s = lo.s + (hi.s - lo.s) * Double(k) / 8
            if b.nearest(to: a.point(at: s)).distance > tol.snap { return false }
        }
        for k in [1, 3] {
            let t = lo.t + (hi.t - lo.t) * Double(k) / 4
            if a.nearest(to: b.point(at: t)).distance > tol.snap { return false }
        }
        return true
    }

    /// The crossing of segments a0–a1 and b0–b1, allowing parameters up to `slack` outside 0…1.
    static func lineCrossing(_ a0: Vec, _ a1: Vec, _ b0: Vec, _ b1: Vec, slack: Double) -> Hit? {
        let da = a1 - a0, db = b1 - b0
        let den = cross(da, db)
        guard abs(den) > 1e-14 * length(da) * length(db), den.isFinite else { return nil }
        let w = b0 - a0
        let s = cross(w, db) / den, t = cross(w, da) / den
        guard s >= -slack, s <= 1 + slack, t >= -slack, t <= 1 + slack else { return nil }
        return Hit(s: min(1, max(0, s)), t: min(1, max(0, t)))
    }

    /// Whether `b` lies entirely on one side of the fat line around `a`.
    private static func fatLineSeparates(_ a: Curve, _ b: Curve, slack: Double) -> Bool {
        let d = a.p3 - a.p0
        let len = length(d)
        guard len > 0 else { return false }
        let n = Vec(-d.y, d.x) / len
        var lo = 0.0, hi = 0.0
        if !a.isLine {
            for q in [a.p1, a.p2] {
                let v = dot(q - a.p0, n)
                lo = min(lo, v); hi = max(hi, v)
            }
        }
        let ds = b.isLine ? [dot(b.p0 - a.p0, n), dot(b.p3 - a.p0, n)]
            : [dot(b.p0 - a.p0, n), dot(b.p1 - a.p0, n), dot(b.p2 - a.p0, n), dot(b.p3 - a.p0, n)]
        return ds.allSatisfy { $0 > hi + slack } || ds.allSatisfy { $0 < lo - slack }
    }

    private static func subdivide(_ a: Curve, _ a0: Double, _ a1: Double, _ b: Curve, _ b0: Double, _ b1: Double,
                                  depth: Int, tol: Tolerance, budget: inout Int, into out: inout [Hit]) -> Bool {
        budget -= 1
        if budget < 0 { return false }
        guard a.controlBox.overlaps(b.controlBox, slack: tol.snap),
              !fatLineSeparates(a, b, slack: tol.snap), !fatLineSeparates(b, a, slack: tol.snap) else { return true }
        let aFlat = a.flatness <= tol.flat, bFlat = b.flatness <= tol.flat
        if (aFlat && bFlat) || depth >= 64 {
            if let h = lineCrossing(a.p0, a.p3, b.p0, b.p3, slack: 0.01) {
                out.append(Hit(s: a0 + h.s * (a1 - a0), t: b0 + h.t * (b1 - b0)))
            }
            return true
        }
        if !aFlat && (bFlat || a.controlBox.diagonal >= b.controlBox.diagonal) {
            let (l, r) = a.split(at: 0.5), m = (a0 + a1) / 2
            return subdivide(l, a0, m, b, b0, b1, depth: depth + 1, tol: tol, budget: &budget, into: &out)
                && subdivide(r, m, a1, b, b0, b1, depth: depth + 1, tol: tol, budget: &budget, into: &out)
        }
        let (l, r) = b.split(at: 0.5), m = (b0 + b1) / 2
        return subdivide(a, a0, a1, l, b0, m, depth: depth + 1, tol: tol, budget: &budget, into: &out)
            && subdivide(a, a0, a1, r, m, b1, depth: depth + 1, tol: tol, budget: &budget, into: &out)
    }

    /// Newton iteration on a(s) = b(t) from `h`. Returns the best parameters found and the gap left there.
    static func refine(_ a: Curve, _ b: Curve, _ h: Hit) -> (Hit, Double) {
        var s = h.s, t = h.t
        var best = (h, distance(a.point(at: s), b.point(at: t)))
        for _ in 0..<16 {
            let f = a.point(at: s) - b.point(at: t)
            let da = a.derivative(at: s), db = b.derivative(at: t)
            let det = -cross(da, db)
            guard abs(det) > 1e-14 * length(da) * length(db), det.isFinite else { break }
            let ds = cross(-f, -db) / det, dt = cross(da, -f) / det
            s = min(1, max(0, s + ds)); t = min(1, max(0, t + dt))
            let gap = distance(a.point(at: s), b.point(at: t))
            if gap < best.1 { best = (Hit(s: s, t: t), gap) }
            if abs(ds) < 1e-16 && abs(dt) < 1e-16 { break }
        }
        return best
    }
}
