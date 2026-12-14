// Point-in-shape queries for the boolean engine: winding numbers by ray casting over y-monotone pieces.
import Foundation

extension BooleanEngine {
    /// Answers "which curves does a ray from this point cross, and in which direction" for many points.
    ///
    /// Curves are split into y-monotone pieces and bucketed into horizontal bands. A ray runs from the query
    /// point towards +x; a piece counts when the point's y lies in its half-open span [yMin, yMax), which counts
    /// a ray through a vertex exactly once. An upward piece adds +1: the region to the left of a curve's
    /// direction of travel gains winding.
    struct WindingIndex: Sendable {
        private struct Piece: Sendable {
            var curve: Curve
            var yMin, yMax, xMin, xMax: Double
            var sign: Int
            var owner: Int
        }

        private var pieces: [Piece] = []
        private var bands: [[Int32]] = []
        private var y0 = 0.0
        private var bandHeight = 1.0

        /// Indexes `curves`; `owner` is handed back with every crossing.
        init(_ curves: [(curve: Curve, owner: Int)]) {
            for (curve, owner) in curves where curve.isFinite && !curve.isPoint {
                var cuts = curve.extrema(axis: 1).sorted()
                cuts.append(1)
                var start = 0.0
                for end in cuts where end > start {
                    let piece = curve.sub(start, end)
                    start = end
                    let ya = piece.p0.y, yb = piece.p3.y
                    guard ya != yb else { continue }
                    let box = piece.controlBox
                    pieces.append(Piece(curve: piece, yMin: min(ya, yb), yMax: max(ya, yb), xMin: box.minX,
                                        xMax: box.maxX, sign: yb > ya ? 1 : -1, owner: owner))
                }
            }
            guard !pieces.isEmpty else { return }
            var lo = Double.infinity, hi = -Double.infinity
            for p in pieces { lo = min(lo, p.yMin); hi = max(hi, p.yMax) }
            let count = max(1, min(4096, pieces.count / 2))
            y0 = lo
            bandHeight = hi > lo ? (hi - lo) / Double(count) : 1
            bands = Array(repeating: [], count: count)
            for (i, p) in pieces.enumerated() {
                let a = band(p.yMin), b = band(p.yMax)
                for k in a...b { bands[k].append(Int32(i)) }
            }
        }

        private func band(_ y: Double) -> Int {
            let k = ((y - y0) / bandHeight).rounded(.down)
            guard k.isFinite else { return 0 }
            return Int(max(0, min(Double(bands.count - 1), k)))
        }

        /// Calls `body` with the owner and direction (+1 or −1) of every piece the ray from `p` crosses.
        func forEachCrossing(at p: Vec, _ body: (_ owner: Int, _ sign: Int) -> Void) {
            guard !bands.isEmpty, p.y >= y0 else { return }
            for i in bands[band(p.y)] {
                let piece = pieces[Int(i)]
                guard p.y >= piece.yMin, p.y < piece.yMax, p.x < piece.xMax else { continue }
                if p.x < piece.xMin || BooleanEngine.x(of: piece.curve, atY: p.y) > p.x {
                    body(piece.owner, piece.sign)
                }
            }
        }

        /// Every crossing of the ray from `p`: owner, direction, the x coordinate where the ray meets it, and
        /// the crossed y-monotone piece with its top.
        func crossings(at p: Vec) -> [(owner: Int, sign: Int, x: Double, piece: Curve, yMax: Double)] {
            guard !bands.isEmpty, p.y >= y0 else { return [] }
            var out: [(owner: Int, sign: Int, x: Double, piece: Curve, yMax: Double)] = []
            for i in bands[band(p.y)] {
                let piece = pieces[Int(i)]
                guard p.y >= piece.yMin, p.y < piece.yMax, p.x < piece.xMax else { continue }
                let x = BooleanEngine.x(of: piece.curve, atY: p.y)
                if x > p.x { out.append((piece.owner, piece.sign, x, piece.curve, piece.yMax)) }
            }
            return out
        }

        /// The winding number of every owner at `p`, as owner → winding for owners with a non-zero total.
        func windings(at p: Vec) -> [Int: Int] {
            var out: [Int: Int] = [:]
            forEachCrossing(at: p) { owner, sign in out[owner, default: 0] += sign }
            return out.filter { $0.value != 0 }
        }
    }

    /// The x coordinate where a y-monotone curve reaches height `y` (between its end heights).
    static func x(of c: Curve, atY y: Double) -> Double {
        c.point(at: parameter(of: c, axis: 1, at: y)).x
    }

    /// The parameter where a curve monotone along `axis` (0: x, 1: y) reaches `value` on that axis, which must
    /// lie between its ends. Newton iteration safeguarded by bisection.
    static func parameter(of c: Curve, axis: Int, at value: Double) -> Double {
        let a = c.p0[axis], b = c.p3[axis]
        guard a != b else { return 0 }
        var t = min(1, max(0, (value - a) / (b - a)))
        if c.isLine { return t }
        let rising = b > a
        var lo = 0.0, hi = 1.0
        for _ in 0..<64 {
            let f = c.point(at: t)[axis] - value
            if f == 0 { break }
            if (f < 0) == rising { lo = t } else { hi = t }
            let d = c.derivative(at: t)[axis]
            var next = d != 0 ? t - f / d : .nan
            if !(next > lo && next < hi) { next = (lo + hi) / 2 }
            if abs(next - t) < 1e-15 { t = next; break }
            t = next
        }
        return t
    }

    /// For a curve monotone in x and y: how far `p` is from the curve straight across the other axis, where the
    /// curve reaches `p`'s coordinate on `axis`; infinity when it never does.
    static func gap(_ c: Curve, axis: Int, at p: Vec) -> Double {
        let a = c.p0[axis], b = c.p3[axis]
        guard p[axis] >= min(a, b), p[axis] <= max(a, b) else { return .infinity }
        let other = 1 - axis
        if a == b { return min(abs(c.p0[other] - p[other]), abs(c.p3[other] - p[other])) }
        return abs(c.point(at: parameter(of: c, axis: axis, at: p[axis]))[other] - p[other])
    }
}
