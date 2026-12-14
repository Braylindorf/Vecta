// Sparse per-input counters for the boolean engine.
import Foundation

extension BooleanEngine {
    /// A sparse vector of integers indexed by input: windings of a face, or what an edge adds to them.
    struct Tally: Hashable, Sendable {
        /// (input, count) pairs sorted by input, without zero counts.
        private(set) var entries: [SIMD2<Int32>] = []

        init() {}

        init(input: Int, count: Int) {
            if count != 0 { entries = [SIMD2(Int32(input), Int32(count))] }
        }

        var isZero: Bool { entries.isEmpty }

        subscript(input: Int) -> Int {
            for e in entries where e.x == Int32(input) { return Int(e.y) }
            return 0
        }

        /// `self + other × factor`.
        func adding(_ other: Tally, times factor: Int32 = 1) -> Tally {
            if other.entries.isEmpty { return self }
            var out = Tally()
            out.entries.reserveCapacity(entries.count + other.entries.count)
            var i = 0, j = 0
            while i < entries.count || j < other.entries.count {
                if j >= other.entries.count || (i < entries.count && entries[i].x < other.entries[j].x) {
                    out.entries.append(entries[i]); i += 1
                } else if i >= entries.count || other.entries[j].x < entries[i].x {
                    let v = other.entries[j].y &* factor
                    if v != 0 { out.entries.append(SIMD2(other.entries[j].x, v)) }
                    j += 1
                } else {
                    let v = entries[i].y &+ other.entries[j].y &* factor
                    if v != 0 { out.entries.append(SIMD2(entries[i].x, v)) }
                    i += 1; j += 1
                }
            }
            return out
        }

        /// The inputs whose winding counts as inside under their fill rule, ascending.
        func covered(rules: [FillRule]) -> [Int] {
            entries.compactMap { e in
                let input = Int(e.x)
                let rule = input < rules.count ? rules[input] : .nonZero
                return BooleanEngine.fills(rule, winding: Int(e.y)) ? input : nil
            }
        }
    }

    /// Whether a point with winding number `winding` is filled under `rule`.
    static func fills(_ rule: FillRule, winding: Int) -> Bool {
        switch rule {
        case .nonZero: winding != 0
        case .evenOdd: winding & 1 != 0
        }
    }
}
