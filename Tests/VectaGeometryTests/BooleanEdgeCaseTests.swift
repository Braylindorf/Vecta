import CoreGraphics
import Foundation
import Testing
@testable import VectaGeometry

/// Hand-written hard cases: tangencies, shared edges and vertices, overlaps, nesting, slivers, extreme scales.
@Suite struct BooleanEdgeCaseTests {
    typealias F = BooleanFixtures

    struct Case {
        var name: String
        var a: VectorPath
        var ruleA: FillRule = .nonZero
        var b: VectorPath
        var ruleB: FillRule = .nonZero
    }

    static func scaled(_ p: VectorPath, _ s: Double, dx: Double = 0, dy: Double = 0) -> VectorPath {
        p.applying(CGAffineTransform(a: s, b: 0, c: 0, d: s, tx: dx, ty: dy))
    }

    static var cases: [Case] {
        let circle = F.circle(50, 50, 30)
        var resampled = circle
        for s in stride(from: 3, through: 0, by: -1) {
            let seg = resampled.subpaths[0].segment(at: s)
            resampled.insertAnchor(at: PathLocation(subpath: 0, segment: s, t: 0.5,
                                                    point: CGPoint(x: seg.point(at: 0.5).x, y: seg.point(at: 0.5).y)))
        }
        let figureEight = VectorPath.polygon([CGPoint(x: 0, y: 0), CGPoint(x: 40, y: 40), CGPoint(x: 40, y: 0),
                                              CGPoint(x: 0, y: 40)])
        let pentagram = VectorPath.star(center: CGPoint(x: 50, y: 50), outerRadius: 40, innerRadius: 40, points: 5)
        let openTriangle = VectorPath(Subpath(anchors: [Anchor(CGPoint(x: 10, y: 10)), Anchor(CGPoint(x: 90, y: 20)),
                                                        Anchor(CGPoint(x: 40, y: 80))], isClosed: false))
        var manyDots = VectorPath()
        for i in 0..<7 { for j in 0..<7 { manyDots = manyDots + F.circle(10 + Double(i) * 13, 10 + Double(j) * 13, 5) } }
        return [
            Case(name: "tangent circles", a: F.circle(30, 50, 20), b: F.circle(70, 50, 20)),
            Case(name: "internally tangent circles", a: F.circle(50, 50, 40), b: F.circle(70, 50, 20)),
            Case(name: "rectangles sharing a side", a: F.rect(0, 0, 40, 40), b: F.rect(40, 0, 40, 40)),
            Case(name: "rectangles sharing part of a side", a: F.rect(0, 0, 40, 40), b: F.rect(20, 40, 40, 40)),
            Case(name: "rectangles sharing a corner", a: F.rect(0, 0, 40, 40), b: F.rect(40, 40, 40, 40)),
            Case(name: "rectangle T-junction", a: F.rect(0, 0, 80, 40), b: F.rect(20, 40, 20, 40)),
            Case(name: "overlapping collinear rectangles", a: F.rect(0, 0, 60, 40), b: F.rect(30, 0, 60, 40)),
            Case(name: "rectangle inside sharing two sides", a: F.rect(0, 0, 80, 80), b: F.rect(0, 0, 40, 40)),
            Case(name: "identical circles", a: circle, b: circle),
            Case(name: "identical reversed circles", a: circle, b: circle.reversed()),
            Case(name: "circle and resampled circle", a: circle, b: resampled),
            Case(name: "identical rectangles", a: F.rect(10, 10, 50, 30), b: F.rect(10, 10, 50, 30)),
            Case(name: "concentric circles", a: F.circle(50, 50, 40), b: F.circle(50, 50, 20)),
            Case(name: "disjoint shapes", a: F.circle(20, 20, 10), b: F.rect(60, 60, 20, 20)),
            Case(name: "nearly coincident rectangles", a: F.rect(0, 0, 50, 50), b: F.rect(1e-7, 1e-7, 50, 50)),
            Case(name: "sliver overlap", a: F.rect(0, 0, 50, 50), b: F.rect(50 - 1e-6, 0, 50, 50)),
            Case(name: "nearly tangent circles", a: F.circle(30, 50, 20), b: F.circle(70 - 1e-6, 50, 20)),
            Case(name: "circle grazing a rectangle", a: F.circle(50, 50, 30), b: F.rect(0, 80, 100, 20)),
            Case(name: "circle tangent inside a square", a: F.rect(20, 20, 60, 60), b: F.circle(50, 50, 30)),
            Case(name: "rotated circle", a: circle,
                 b: circle.applying(CGAffineTransform(translationX: -50, y: -50).rotated(by: .pi / 4)
                    .concatenating(CGAffineTransform(translationX: 50, y: 50)))),
            Case(name: "figure eight", a: figureEight, b: F.rect(10, 10, 20, 20)),
            Case(name: "pentagram even-odd", a: pentagram, ruleA: .evenOdd, b: F.circle(50, 50, 15)),
            Case(name: "pentagram non-zero", a: pentagram, b: F.circle(50, 50, 15)),
            Case(name: "open triangle", a: openTriangle, b: F.rect(30, 0, 30, 100)),
            Case(name: "many subpaths", a: manyDots, b: F.rect(20, 20, 50, 50)),
            Case(name: "compound with hole", a: F.circle(50, 50, 40) + F.circle(50, 50, 20).reversed(),
                 b: F.rect(40, 0, 20, 100)),
            Case(name: "even-odd compound", a: F.circle(50, 50, 40) + F.circle(50, 50, 20), ruleA: .evenOdd,
                 b: F.circle(80, 50, 25)),
            Case(name: "tiny coordinates", a: scaled(F.circle(50, 50, 30), 1e-5), b: scaled(F.rect(40, 40, 50, 30), 1e-5)),
            Case(name: "huge coordinates", a: scaled(F.circle(50, 50, 30), 1e4, dx: 1e6, dy: 1e6),
                 b: scaled(F.rect(40, 40, 50, 30), 1e4, dx: 1e6, dy: 1e6)),
            Case(name: "small shapes far away", a: F.circle(1e6, 1e6, 5), b: F.rect(1e6, 1e6 - 3, 8, 6)),
            Case(name: "zero-area input", a: VectorPath.polygon([CGPoint(x: 0, y: 0), CGPoint(x: 50, y: 50),
                                                                 CGPoint(x: 100, y: 100)]), b: F.rect(20, 20, 50, 50)),
            Case(name: "empty input", a: VectorPath(), b: F.circle(50, 50, 20)),
            Case(name: "shared curved edge", a: F.circle(50, 50, 30).combined(with: F.rect(0, 0, 50, 100), .intersection),
                 b: F.circle(50, 50, 30).combined(with: F.rect(50, 0, 50, 100), .intersection)),
        ]
    }

    /// Points where `result` disagrees with the boolean of the inputs, on an irregular grid.
    static func mismatches(_ c: Case, _ op: BooleanOperation, _ result: VectorPath, n: Int = 32) -> Int {
        let box = BooleanOracle.bounds([c.a, c.b])
        guard !box.isNull else { return result.isEmpty ? 0 : 1 }
        var bad = 0
        for i in 0..<n {
            for j in 0..<n {
                // Offsets that never line up with each other, so no sample sits on a diagonal or an axis line.
                let p = CGPoint(x: box.minX + box.width * (Double(i) + 0.37 + 0.2718281828 * Double(j % 3) / 3) / Double(n),
                                y: box.minY + box.height * (Double(j) + 0.61 + 0.1414213562 * Double(i % 5) / 5) / Double(n))
                let inA = c.a.contains(p, rule: c.ruleA), inB = c.b.contains(p, rule: c.ruleB)
                let want = switch op {
                case .union: inA || inB
                case .intersection: inA && inB
                case .difference: inA && !inB
                case .exclusion: inA != inB
                }
                if result.contains(p) != want { bad += 1 }
            }
        }
        return bad
    }

    @Test func hardCasesAreExact() {
        var fallbacks: [String] = []
        var wrong: [String] = []
        for c in Self.cases {
            for op in BooleanOperation.allCases {
                for (a, b, name) in [(c.a, c.b, c.name), (c.b, c.a, c.name + " (swapped)")] {
                    let swapped = Case(name: name, a: a, ruleA: a == c.a ? c.ruleA : c.ruleB, b: b,
                                       ruleB: a == c.a ? c.ruleB : c.ruleA)
                    let (result, report) = BooleanEngine.combineReporting(a, swapped.ruleA, b, swapped.ruleB, op)
                    if report.usedFallback { fallbacks.append("\(name) \(op): \(report.reason ?? "")") }
                    let bad = Self.mismatches(swapped, op, result)
                    if bad > 0 || !BooleanOracle.isWellFormed(result) {
                        wrong.append("\(name) \(op): \(bad) wrong samples")
                    }
                }
            }
        }
        print("BooleanEdgeCases: \(Self.cases.count * 8) operations, \(fallbacks.count) fallbacks \(fallbacks)")
        #expect(wrong.isEmpty, "\(wrong)")
        #expect(fallbacks.isEmpty, "\(fallbacks)")
    }
}
