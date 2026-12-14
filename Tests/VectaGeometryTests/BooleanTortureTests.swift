import CoreGraphics
import Foundation
import Testing
@testable import VectaGeometry

/// Seeded degenerate inputs: everything snapped to coarse grids so edges coincide, vertices land on edges and
/// circles touch; near-copies of a shape; and the messy self-overlapping outlines CoreGraphics strokes produce.
@Suite struct BooleanTortureTests {
    typealias F = BooleanFixtures

    static func gridRects(_ r: inout BooleanRandom) -> VectorPath {
        var path = VectorPath()
        for _ in 0..<(1 + r.int(3)) {
            let x = Double(r.int(8)) * 10, y = Double(r.int(8)) * 10
            path = path + F.rect(x, y, Double(1 + r.int(5)) * 10, Double(1 + r.int(5)) * 10)
        }
        return path
    }

    static func gridCircle(_ r: inout BooleanRandom) -> VectorPath {
        F.circle(Double(2 + r.int(6)) * 10, Double(2 + r.int(6)) * 10, Double(1 + r.int(4)) * 10)
    }

    static func gridPolygon(_ r: inout BooleanRandom) -> VectorPath {
        .polygon((0..<(3 + r.int(5))).map { _ in CGPoint(x: Double(r.int(6)) * 20, y: Double(r.int(6)) * 20) })
    }

    static func scribble(_ r: inout BooleanRandom) -> VectorPath {
        let points = (0..<(4 + r.int(10))).map { _ in CGPoint(x: r.range(0, 100), y: r.range(0, 100)) }
        let cap: LineCap = r.int(2) == 0 ? .round : .butt
        return VectorPath.polygon(points, closed: false)
            .stroked(StrokeGeometry(width: r.range(2, 20), cap: cap, join: r.int(2) == 0 ? .round : .miter))
    }

    static func nearCopy(_ r: inout BooleanRandom, of shape: VectorPath) -> VectorPath {
        let c = shape.controlBounds
        let center = CGPoint(x: c.midX, y: c.midY)
        let about = { (t: CGAffineTransform) in
            CGAffineTransform(translationX: -center.x, y: -center.y).concatenating(t)
                .concatenating(CGAffineTransform(translationX: center.x, y: center.y))
        }
        switch r.int(4) {
        case 0:
            let d = pow(10, -r.range(3, 9))
            return shape.applying(CGAffineTransform(translationX: d, y: d * r.range(-1, 1)))
        case 1: return shape.applying(about(CGAffineTransform(rotationAngle: Double(1 + r.int(3)) * .pi / 2)))
        case 2:
            let s = 1 + (r.int(2) == 0 ? 1 : -1) * pow(10, -r.range(4, 9))
            return shape.applying(about(CGAffineTransform(scaleX: s, y: s)))
        default: return shape.reversed()
        }
    }

    static func pair(_ r: inout BooleanRandom, kind: Int) -> (VectorPath, VectorPath) {
        switch kind {
        case 0: return (gridRects(&r), gridRects(&r))
        case 1: return (gridCircle(&r), gridCircle(&r))
        case 2: return (gridPolygon(&r), gridPolygon(&r))
        case 3: return (gridRects(&r), gridCircle(&r))
        case 4:
            let a = F.shape(&r, center: CGPoint(x: 50, y: 50), radius: 40)
            return (a, nearCopy(&r, of: a))
        case 5: return (F.shape(&r, center: CGPoint(x: 50, y: 50), radius: 40), scribble(&r))
        default: return (scribble(&r), scribble(&r))
        }
    }

    @Test func degenerateCorpus() {
        var r = BooleanRandom(seed: 0x70127)
        var runs = 0, fallbacks: [String] = [], problems: [String] = []
        for caseIndex in 0..<BooleanCorpus.size(140) {
            let kind = caseIndex % 7
            let (a, b) = Self.pair(&r, kind: kind)
            let c = BooleanEdgeCaseTests.Case(name: "", a: a, b: b)
            let box = BooleanOracle.bounds([a, b])
            for op in BooleanOperation.allCases {
                runs += 1
                let (ours, report) = BooleanEngine.combineReporting(a, .nonZero, b, .nonZero, op)
                if report.usedFallback {
                    fallbacks.append("case \(caseIndex) kind \(kind) \(op): \(report.reason ?? "")")
                    continue
                }
                var wrong = BooleanEdgeCaseTests.mismatches(c, op, ours, n: 24)
                let cg = BooleanOracle.difference(ours.cgPath, BooleanOracle.combine(a, .nonZero, b, .nonZero, op), in: box)
                // CoreGraphics is wrong on some of these inputs; a disagreement with it is a problem only when
                // dense sampling of the inputs confirms it.
                if cg > 0.01 { wrong += BooleanEdgeCaseTests.mismatches(c, op, ours, n: 128) }
                if wrong > 0 || !BooleanOracle.isWellFormed(ours) {
                    problems.append("case \(caseIndex) kind \(kind) \(op): \(wrong) wrong samples, CG difference \(cg)")
                }
            }
        }
        print("BooleanTorture: \(runs) operations, \(fallbacks.count) fallbacks \(fallbacks)")
        #expect(problems.isEmpty, "\(problems)")
        #expect(Double(fallbacks.count) / Double(runs) <= 0.01, "\(fallbacks)")
    }

    @Test func degenerateRegions() {
        var r = BooleanRandom(seed: 0x4E9)
        var fallbacks = 0, wrong = 0
        for round in 0..<BooleanCorpus.size(6) {
            let paths = (0..<10).map { i -> VectorPath in
                switch (i + round) % 3 {
                case 0: Self.gridRects(&r)
                case 1: Self.gridCircle(&r)
                default: Self.gridPolygon(&r)
                }
            }
            let (regions, report) = BooleanEngine.regionsReporting(of: paths, rules: [])
            if report.usedFallback { fallbacks += 1; continue }
            for p in BooleanPathfinderTests.samples(paths, n: 30) {
                let covering = paths.indices.filter { paths[$0].contains(p) }
                let containing = regions.filter { $0.path.contains(p) }
                if covering.isEmpty ? !containing.isEmpty : (containing.count != 1 || containing[0].sources != covering) {
                    wrong += 1
                }
            }
        }
        print("BooleanTorture regions: 6 arrangements, \(fallbacks) fallbacks, \(wrong) wrong samples")
        #expect(fallbacks == 0 && wrong == 0)
    }

    /// A shape against a copy moved or scaled by every magnitude from 1e-2 down to 1e-11 of its size: the band
    /// around the tolerance is where snapping alone would let edges cross without meeting.
    @Test func nearCopiesAtEveryOffset() {
        var r = BooleanRandom(seed: 99)
        var fallbacks = 0, wrong = 0
        for i in 0..<BooleanCorpus.size(120) {
            let a = F.shape(&r, center: CGPoint(x: 50, y: 50), radius: 40)
            let d = pow(10, -2 - Double(i % 10)) * r.range(1, 9.9) * 80
            let b = r.int(2) == 0
                ? a.applying(CGAffineTransform(translationX: d, y: d * r.range(-1, 1)))
                : a.applying(CGAffineTransform(translationX: -50, y: -50).scaledBy(x: 1 + d / 50, y: 1 + d / 50)
                    .concatenating(CGAffineTransform(translationX: 50, y: 50)))
            for op in [BooleanOperation.union, .difference] {
                let (result, report) = BooleanEngine.combineReporting(a, .nonZero, b, .nonZero, op)
                if report.usedFallback { fallbacks += 1 }
                wrong += BooleanEdgeCaseTests.mismatches(BooleanEdgeCaseTests.Case(name: "", a: a, b: b), op, result, n: 16)
            }
        }
        print("BooleanTorture near copies: 240 operations, \(fallbacks) fallbacks, \(wrong) wrong samples")
        #expect(fallbacks == 0 && wrong == 0)
    }

    /// The self-check rejects results that disagree with the inputs, which is what triggers the fallback.
    @Test func validationRejectsWrongResults() {
        let a = F.circle(40, 50, 30), b = F.rect(40, 20, 60, 60)
        let arrangement = BooleanEngine.Arrangement([.init(path: a, operand: 0), .init(path: b, operand: 1)])
        let key: ([Int]) -> Int? = { $0.isEmpty ? nil : 0 }
        let union = a.combined(with: b, .union)
        #expect(BooleanEngine.validate(arrangement, rules: [.nonZero, .nonZero], outputs: [(union, 0)], expected: key))
        let wrongs = [VectorPath(), a, union + union, union.reversed(), union + F.rect(200, 200, 10, 10)]
        for wrong in wrongs {
            #expect(!BooleanEngine.validate(arrangement, rules: [.nonZero, .nonZero], outputs: [(wrong, 0)], expected: key))
        }
        let open = VectorPath(subpaths: union.subpaths.map { Subpath(anchors: $0.anchors, isClosed: false) })
        #expect(!BooleanEngine.validate(arrangement, rules: [.nonZero, .nonZero], outputs: [(open, 0)], expected: key))
    }
}
