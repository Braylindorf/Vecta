import CoreGraphics
import Foundation
import Testing
@testable import VectaGeometry

/// Planar regions, n-ary operations (union, Trim, Merge, Crop, Minus Back), Knife and Eraser.
@Suite struct BooleanPathfinderTests {
    typealias F = BooleanFixtures

    static func area(_ p: VectorPath) -> Double { BooleanOracle.area(p) }

    static func randomShapes(seed: UInt64, count: Int) -> [VectorPath] {
        var r = BooleanRandom(seed: seed)
        return (0..<count).map { _ in
            F.shape(&r, center: CGPoint(x: r.range(50, 250), y: r.range(50, 250)), radius: r.range(25, 70))
        }
    }

    /// Irregular sample points over the paths' bounds.
    static func samples(_ paths: [VectorPath], n: Int = 40) -> [CGPoint] {
        let box = BooleanOracle.bounds(paths)
        var out: [CGPoint] = []
        for i in 0..<n {
            for j in 0..<n {
                out.append(CGPoint(x: box.minX + box.width * (Double(i) + 0.37 + 0.27 * Double(j % 3) / 3) / Double(n),
                                   y: box.minY + box.height * (Double(j) + 0.61 + 0.14 * Double(i % 5) / 5) / Double(n)))
            }
        }
        return out
    }

    @Test func regionsPartitionTheUnionAndCarryTheirSources() {
        let paths = Self.randomShapes(seed: 0x4E61, count: 14)
        let rules: [FillRule] = paths.indices.map { $0 % 4 == 3 ? .evenOdd : .nonZero }
        let (regions, report) = BooleanEngine.regionsReporting(of: paths, rules: rules)
        #expect(!report.usedFallback, "\(report.reason ?? "")")
        #expect(regions.allSatisfy { !$0.sources.isEmpty && $0.sources == $0.sources.sorted() })
        let union = VectorPath.union(of: paths, rules: rules)
        let total = regions.reduce(0) { $0 + Self.area($1.path) }
        #expect(abs(total - Self.area(union)) <= Self.area(union) * 1e-6)
        var wrong = 0
        for p in Self.samples(paths) {
            let covering = paths.indices.filter { paths[$0].contains(p, rule: rules[$0]) }
            let containing = regions.filter { $0.path.contains(p) }
            if covering.isEmpty ? !containing.isEmpty : (containing.count != 1 || containing[0].sources != covering) {
                wrong += 1
            }
        }
        #expect(wrong == 0)
    }

    @Test func regionsOfSimpleArrangements() {
        let same = VectorPath.regions(of: [F.circle(50, 50, 30), F.circle(50, 50, 30)], rules: [])
        #expect(same.count == 1 && same[0].sources == [0, 1])
        let nested = VectorPath.regions(of: [F.circle(50, 50, 40), F.circle(50, 50, 20)], rules: [])
        #expect(nested.map(\.sources) == [[0], [0, 1]])
        #expect(nested[0].path.subpaths.count == 2 && !nested[0].path.contains(CGPoint(x: 50, y: 50)))
        let lens = VectorPath.regions(of: [F.circle(40, 50, 30), F.circle(70, 50, 30)], rules: [])
        #expect(lens.map(\.sources) == [[0], [0, 1], [1]])
        // Disconnected pieces with the same sources are separate regions.
        let crossing = VectorPath.regions(of: [F.rect(0, 40, 100, 20), F.rect(40, 0, 20, 100)], rules: [])
        #expect(crossing.filter { $0.sources == [0] }.count == 2 && crossing.filter { $0.sources == [1] }.count == 2)
        #expect(crossing.count == 5)
        #expect(VectorPath.regions(of: [], rules: []).isEmpty)
    }

    @Test func naryUnionMatchesPairwiseUnion() {
        let paths = Self.randomShapes(seed: 0x0417, count: 12)
        let nary = VectorPath.union(of: paths)
        let folded = paths.dropFirst().reduce(paths[0]) { $0.combined(with: $1, .union) }
        #expect(abs(Self.area(nary) - Self.area(folded)) <= Self.area(nary) * 1e-9)
        for p in Self.samples(paths, n: 30) { #expect(nary.contains(p) == paths.contains { $0.contains(p) }) }
    }

    @Test func combiningByCoverage() {
        let paths = [F.circle(40, 50, 30), F.circle(70, 50, 30), F.circle(55, 75, 30)]
        let exactlyOne = VectorPath.combining(paths) { $0.count == 1 }
        let all = VectorPath.combining(paths) { $0.count == 3 }
        for p in Self.samples(paths, n: 30) {
            let n = paths.filter { $0.contains(p) }.count
            #expect(exactlyOne.contains(p) == (n == 1))
            #expect(all.contains(p) == (n == 3))
        }
    }

    @Test func trimMergeCropAndMinusBack() {
        let paths = Self.randomShapes(seed: 0x7E1B, count: 8)
        let trimmed = VectorPath.trimmed(paths)
        #expect(trimmed.count == paths.count)
        let groups = [0, 1, 0, 1, 2, 0, 2, 1]
        let merged = VectorPath.merged(paths, groups: groups)
        let cropped = VectorPath.cropped(paths)
        #expect(cropped.count == paths.count - 1)
        let minusBack = VectorPath.minusBack(paths)
        for p in Self.samples(paths, n: 32) {
            let covering = paths.indices.filter { paths[$0].contains(p) }
            let top = covering.last
            for i in paths.indices { #expect(trimmed[i].contains(p) == (top == i)) }
            for g in Set(groups) { #expect((merged[g]?.contains(p) ?? false) == (top.map { groups[$0] } == g)) }
            let front = paths.count - 1
            let belowFront = covering.last == front && covering.count > 1 ? covering[covering.count - 2] : nil
            for i in 0..<front { #expect(cropped[i].contains(p) == (belowFront == i)) }
            #expect(minusBack.contains(p) == (covering == [front]))
        }
    }

    @Test func knifeSplitsAlongTheCut() {
        let circle = F.circle(50, 50, 30)
        let across = circle.sliced(by: .line(from: CGPoint(x: 0, y: 50), to: CGPoint(x: 100, y: 50)))
        #expect(across.count == 2)
        #expect(abs(Self.area(across[0]) - Self.area(across[1])) < 1e-6)
        #expect(abs(across.reduce(0) { $0 + Self.area($1) } - Self.area(circle)) < 1e-6)
        #expect(across[0].contains(CGPoint(x: 50, y: 40)) && across[1].contains(CGPoint(x: 50, y: 60)))
        // Every piece keeps the circle's arcs: two anchors from the circle, two on the cut.
        #expect(across.allSatisfy { $0.anchorCount == 3 || $0.anchorCount == 4 })

        let partial = circle.sliced(by: .line(from: CGPoint(x: 0, y: 50), to: CGPoint(x: 50, y: 50)))
        #expect(partial.count == 1)
        #expect(abs(Self.area(partial[0]) - Self.area(circle)) < 1e-6)

        let zigzag = VectorPath.polygon([CGPoint(x: 0, y: 30), CGPoint(x: 100, y: 40), CGPoint(x: 0, y: 55),
                                         CGPoint(x: 100, y: 70)], closed: false)
        #expect(circle.sliced(by: zigzag).count == 4)

        let loop = circle.sliced(by: F.circle(50, 50, 10))
        #expect(loop.count == 2)
        #expect(loop.contains { $0.subpaths.count == 2 })

        let miss = circle.sliced(by: .line(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 10, y: 0)))
        #expect(miss.count == 1)

        // A compound shape with a hole is cut through the hole.
        let ring = F.circle(50, 50, 40) + F.circle(50, 50, 20).reversed()
        let halves = ring.sliced(by: .line(from: CGPoint(x: 50, y: 0), to: CGPoint(x: 50, y: 100)))
        #expect(halves.count == 2)
        #expect(abs(halves.reduce(0) { $0 + Self.area($1) } - Self.area(ring.normalized())) < 1e-6)
    }

    @Test func eraserRemovesTheBrushedBand() {
        let rect = F.rect(0, 0, 100, 60)
        let erased = rect.erased(along: .line(from: CGPoint(x: -10, y: 30), to: CGPoint(x: 110, y: 30)), width: 10)
        #expect(erased.subpaths.count == 2)
        #expect(!erased.contains(CGPoint(x: 50, y: 30)) && !erased.contains(CGPoint(x: 50, y: 34)))
        #expect(erased.contains(CGPoint(x: 50, y: 10)) && erased.contains(CGPoint(x: 50, y: 50)))
        #expect(abs(Self.area(erased) - 5000) < 1)
        #expect(rect.erased(along: VectorPath(), width: 10) == rect.normalized())
    }

    @Test func pathfinderOperationsUseTheEngine() {
        let paths = Self.randomShapes(seed: 0x7E1B, count: 8)
        let keys: [([Int]) -> Int?] = [{ $0.last }, { $0.isEmpty ? nil : 0 }, { $0 == [7] ? 0 : nil },
                                       { $0.last == 7 && $0.count > 1 ? $0[$0.count - 2] : nil }]
        for key in keys {
            let report = BooleanEngine.keyedReporting(paths, rules: [], key: key).report
            #expect(!report.usedFallback, "\(report.reason ?? "")")
        }
        let circle = F.circle(50, 50, 30), ring = F.circle(50, 50, 40) + F.circle(50, 50, 20).reversed()
        let cuts: [(VectorPath, VectorPath)] = [
            (circle, .line(from: CGPoint(x: 0, y: 50), to: CGPoint(x: 100, y: 50))),
            (circle, .line(from: CGPoint(x: 0, y: 50), to: CGPoint(x: 50, y: 50))),
            (circle, F.circle(50, 50, 10)),
            (circle, .line(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 10, y: 0))),
            (ring, .line(from: CGPoint(x: 50, y: 0), to: CGPoint(x: 50, y: 100))),
            (ring, .polygon([CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 100), CGPoint(x: 0, y: 100)], closed: false)),
        ]
        for (shape, cut) in cuts {
            let report = BooleanEngine.sliceReporting(shape, rule: .nonZero, by: cut).report
            #expect(!report.usedFallback, "\(report.reason ?? "")")
        }
        let brush = VectorPath.line(from: CGPoint(x: -10, y: 30), to: CGPoint(x: 110, y: 30))
            .stroked(StrokeGeometry(width: 10, cap: .round, join: .round))
        #expect(!BooleanEngine.combineReporting(F.rect(0, 0, 100, 60), .nonZero, brush, .nonZero, .difference).report.usedFallback)
        let scribble = VectorPath.polygon((0..<40).map { CGPoint(x: Double($0) * 3, y: 30 + 25 * sin(Double($0))) },
                                          closed: false).stroked(StrokeGeometry(width: 6, cap: .round, join: .round))
        #expect(!BooleanEngine.combineReporting(circle, .nonZero, scribble, .nonZero, .difference).report.usedFallback)
    }
}
