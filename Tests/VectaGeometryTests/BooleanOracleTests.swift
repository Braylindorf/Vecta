import CoreGraphics
import Foundation
import Testing
@testable import VectaGeometry

/// The engine against ground truth (point containment in the inputs) and against CoreGraphics' booleans on a
/// seeded random corpus of polygons, self-intersecting polygons, smooth blobs, compound paths with holes,
/// ellipses and rounded rectangles, at several scales.
@Suite struct BooleanOracleTests {
    struct Tally {
        var runs = 0, fallbacks = 0, wrongSamples = 0, worstCG = 0.0
        var problems: [String] = []
    }

    /// Runs `count` random pairs through every operation, mapped by `transform`.
    static func run(seed: UInt64, count: Int, transform: CGAffineTransform) -> Tally {
        var r = BooleanRandom(seed: seed)
        var tally = Tally()
        for caseIndex in 0..<count {
            let a = BooleanFixtures.shape(&r, center: CGPoint(x: r.range(80, 120), y: r.range(80, 120)),
                                          radius: r.range(40, 80)).applying(transform)
            let b = BooleanFixtures.shape(&r, center: CGPoint(x: r.range(80, 120), y: r.range(80, 120)),
                                          radius: r.range(40, 80)).applying(transform)
            let ruleA: FillRule = r.int(3) == 0 ? .evenOdd : .nonZero
            let ruleB: FillRule = r.int(3) == 0 ? .evenOdd : .nonZero
            let box = BooleanOracle.bounds([a, b])
            let c = BooleanEdgeCaseTests.Case(name: "case \(caseIndex)", a: a, ruleA: ruleA, b: b, ruleB: ruleB)
            for op in BooleanOperation.allCases {
                let (ours, report) = BooleanEngine.combineReporting(a, ruleA, b, ruleB, op)
                tally.runs += 1
                if report.usedFallback { tally.fallbacks += 1 }
                var wrong = BooleanEdgeCaseTests.mismatches(c, op, ours, n: 24)
                let cg = BooleanOracle.difference(ours.cgPath, BooleanOracle.combine(a, ruleA, b, ruleB, op), in: box)
                tally.worstCG = max(tally.worstCG, cg)
                // A disagreement with CoreGraphics (which approximates curves) counts only when dense sampling
                // of the inputs confirms it.
                if cg > 0.01 { wrong += BooleanEdgeCaseTests.mismatches(c, op, ours, n: 128) }
                tally.wrongSamples += wrong
                if wrong > 0 || !BooleanOracle.isWellFormed(ours) {
                    tally.problems.append("case \(caseIndex) \(op): \(wrong) wrong samples, CG difference \(cg)")
                }
            }
        }
        return tally
    }

    @Test func randomCorpusMatchesGroundTruthAndCoreGraphics() {
        let t = Self.run(seed: 0x5EC7A, count: BooleanCorpus.size(100), transform: .identity)
        print("BooleanOracle random corpus: \(t.runs) operations, \(t.fallbacks) fallbacks, "
              + "\(t.wrongSamples) wrong samples, worst coverage difference from CoreGraphics \(t.worstCG)")
        #expect(t.problems.isEmpty, "\(t.problems)")
        #expect(t.fallbacks == 0)
    }

    @Test func randomCorpusAtTinyScale() {
        let t = Self.run(seed: 0x7171, count: BooleanCorpus.size(25), transform: CGAffineTransform(scaleX: 1e-5, y: 1e-5))
        print("BooleanOracle tiny corpus: \(t.runs) operations, \(t.fallbacks) fallbacks, \(t.wrongSamples) wrong samples")
        #expect(t.problems.isEmpty, "\(t.problems)")
        #expect(t.fallbacks == 0)
    }

    @Test func randomCorpusAtHugeScale() {
        let t = Self.run(seed: 0xB16, count: BooleanCorpus.size(25),
                         transform: CGAffineTransform(a: 1e4, b: 0, c: 0, d: 1e4, tx: 3e6, ty: -2e6))
        print("BooleanOracle huge corpus: \(t.runs) operations, \(t.fallbacks) fallbacks, \(t.wrongSamples) wrong samples")
        #expect(t.problems.isEmpty, "\(t.problems)")
        #expect(t.fallbacks == 0)
    }
}
