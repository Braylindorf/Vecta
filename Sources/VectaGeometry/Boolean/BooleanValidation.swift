// The boolean engine's self-check: a result is only returned when it agrees with its inputs.
import Foundation

extension BooleanEngine {
    /// Number of points the self-check samples.
    static let validationSamples = 192

    /// Checks results against the inputs at sampled points.
    ///
    /// The points form a Halton sequence over the inputs' bounds. At each point the inputs' windings say which
    /// operands cover it; `expected` turns that into the key of the output that must contain it (nil: none).
    /// The point must then lie inside exactly one output, with winding 1, and that output must carry the
    /// expected key. A disagreement within `tol.validation` of any input or output curve is ignored, because
    /// tolerance-sized movement of a boundary is allowed. Outputs must also be finite closed contours inside
    /// the inputs' control box.
    static func validate(_ arrangement: Arrangement, rules: [FillRule], outputs: [(path: VectorPath, key: Int)],
                         expected: ([Int]) -> Int?) -> Bool {
        let tol = arrangement.tol
        var inputCurves: [(curve: Curve, owner: Int)] = []
        var box = Box.empty
        for o in arrangement.origins where o.operand >= 0 {
            inputCurves.append((o.curve, o.operand))
            box.add(o.curve.controlBox)
        }
        var outputCurves: [(curve: Curve, owner: Int)] = []
        for (i, output) in outputs.enumerated() {
            for sub in output.path.subpaths {
                guard sub.isClosed, sub.anchors.count >= 2 else { return false }
                for segment in sub.segments {
                    let c = Curve(segment)
                    guard c.isFinite else { return false }
                    outputCurves.append((c, i))
                }
            }
        }
        guard !box.isEmpty else { return outputCurves.isEmpty }
        // Outputs are made of pieces of the inputs, so they stay inside the inputs' control box.
        for (c, _) in outputCurves {
            let b = c.controlBox
            guard b.minX >= box.minX - tol.validation, b.maxX <= box.maxX + tol.validation,
                  b.minY >= box.minY - tol.validation, b.maxY <= box.maxY + tol.validation else { return false }
        }
        let inputs = WindingIndex(inputCurves), results = WindingIndex(outputCurves)
        let margin = max(box.width, box.height) * 0.01
        let all = inputCurves + outputCurves
        for k in 1...validationSamples {
            let p = Vec(box.minX - margin + (box.width + 2 * margin) * radicalInverse(k, base: 2),
                        box.minY - margin + (box.height + 2 * margin) * radicalInverse(k, base: 3))
            let covered = inputs.windings(at: p).compactMap { input, winding -> Int? in
                fills(input < rules.count ? rules[input] : .nonZero, winding: winding) ? input : nil
            }.sorted()
            let want = expected(covered)
            let got = results.windings(at: p)
            let agrees: Bool
            if let want {
                agrees = got.count == 1 && got.allSatisfy { $0.value == 1 && outputs[$0.key].key == want }
            } else {
                agrees = got.isEmpty
            }
            if !agrees && distance(from: p, to: all, within: tol.validation) > tol.validation { return false }
        }
        return true
    }

    /// Distance from `p` to the nearest curve, or `limit` when none is nearer than it.
    private static func distance(from p: Vec, to curves: [(curve: Curve, owner: Int)], within limit: Double) -> Double {
        var best = limit * 2
        for (c, _) in curves where c.controlBox.distance(to: p) < best {
            best = min(best, c.nearest(to: p).distance)
        }
        return best
    }

    /// The k-th element of the van der Corput sequence in `base`.
    static func radicalInverse(_ k: Int, base: Int) -> Double {
        var k = k, f = 1.0, r = 0.0
        while k > 0 {
            f /= Double(base)
            r += f * Double(k % base)
            k /= base
        }
        return r
    }
}
