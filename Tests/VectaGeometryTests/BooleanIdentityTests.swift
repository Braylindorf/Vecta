import CoreGraphics
import Foundation
import Testing
@testable import VectaGeometry

/// Algebraic identities, curve preservation and anchor economy of the boolean engine.
@Suite struct BooleanIdentityTests {
    typealias F = BooleanFixtures

    static func area(_ p: VectorPath) -> Double { BooleanOracle.area(p) }

    @Test func areasObeyInclusionExclusion() {
        var r = BooleanRandom(seed: 0xA4EA)
        var worst = 0.0
        defer { print("BooleanIdentity worst relative inclusion-exclusion error: \(worst)") }
        for _ in 0..<60 {
            let a = F.shape(&r, center: CGPoint(x: r.range(80, 120), y: 100), radius: r.range(40, 80))
            let b = F.shape(&r, center: CGPoint(x: r.range(80, 120), y: 100), radius: r.range(40, 80))
            let ra: FillRule = r.int(3) == 0 ? .evenOdd : .nonZero, rb: FillRule = r.int(3) == 0 ? .evenOdd : .nonZero
            let areaA = Self.area(a.normalized(rule: ra)), areaB = Self.area(b.normalized(rule: rb))
            let union = Self.area(a.combined(with: b, .union, rule: ra, otherRule: rb))
            let inter = Self.area(a.combined(with: b, .intersection, rule: ra, otherRule: rb))
            let diff = Self.area(a.combined(with: b, .difference, rule: ra, otherRule: rb))
            let xor = Self.area(a.combined(with: b, .exclusion, rule: ra, otherRule: rb))
            // Results may move boundaries by the engine's tolerance (1e-6 of the extent), so areas agree to
            // within that tolerance times the length of the boundaries involved.
            let perimeter = [a, b].reduce(0) { $0 + $1.subpaths.flatMap(\.segments).reduce(0) { $0 + BooleanEngine.Curve($1).polygonLength } }
            let scale = BooleanEngine.relativeTolerance * max(a.controlBounds.width, b.controlBounds.height, 1) * perimeter * 4
            worst = max(worst, abs(union + inter - areaA - areaB) / max(areaA, areaB))
            #expect(abs(union + inter - areaA - areaB) <= scale)
            #expect(abs(diff + inter - areaA) <= scale)
            #expect(abs(xor - (union - inter)) <= scale)
            #expect(min(union, inter, diff, xor) >= -scale)
            // The filled area agrees with CoreGraphics' measure of the same shape (which approximates curves).
            #expect(abs(areaA - BooleanOracle.filledArea(a, rule: ra)) <= max(areaA, 1) * 0.01)
        }
    }

    @Test func circleMinusRectangleKeepsItsArcs() throws {
        let circle = F.circle(50, 50, 30)
        let original = circle.subpaths[0].segments.map(BooleanEngine.Curve.init)
        // Cut through the top and bottom anchors: the left half is two untouched arcs and a line.
        let half = circle.combined(with: F.rect(50, 0, 60, 100), .difference)
        #expect(half.subpaths.count == 1 && half.anchorCount == 3)
        let halfSegments = try #require(half.subpaths.first).segments
        #expect(halfSegments.filter(\.isLine).count == 1)
        let left = circle.subpaths[0].anchors[3]
        #expect(half.subpaths[0].anchors.contains(left))
        for s in halfSegments where !s.isLine {
            #expect(circle.subpaths[0].segments.contains(s))
        }
        // An off-centre cut adds exactly the two crossing points; every arc lies on the original curves.
        let cut = circle.combined(with: F.rect(60, 0, 60, 100), .difference)
        #expect(cut.anchorCount == 5)
        let segments = cut.subpaths[0].segments
        #expect(segments.filter(\.isLine).count == 1 && segments.filter { !$0.isLine }.count == 4)
        for s in segments where !s.isLine {
            let c = BooleanEngine.Curve(s)
            for k in 0...8 {
                let p = c.point(at: Double(k) / 8)
                let d = original.map { $0.nearest(to: p).distance }.min()!
                #expect(d < 1e-9)
            }
        }
        for a in cut.subpaths[0].anchors where a.point.x < 40 {
            #expect(circle.subpaths[0].anchors.contains(a))
        }
    }

    @Test func untouchedShapesComeBackExactly() {
        let circle = F.circle(20, 20, 10), square = F.rect(60, 60, 20, 20)
        let union = circle.combined(with: square, .union)
        #expect(union.subpaths.count == 2)
        #expect(union.subpaths.contains(circle.subpaths[0]))
        #expect(union.subpaths.contains(square.subpaths[0]))
        // A shape drawn the other way round keeps its anchors, traversed counter-clockwise.
        let reversed = circle.reversed().normalized()
        #expect(Set(reversed.subpaths[0].anchors.map(\.point.x)) == Set(circle.subpaths[0].anchors.map(\.point.x)))
        #expect(Self.area(reversed) > 0)
        // Difference with a disjoint shape returns the first untouched.
        #expect(circle.combined(with: square, .difference) == circle)
    }

    @Test func outerContoursAndHolesHaveOppositeOrientation() {
        let ring = F.circle(50, 50, 40).combined(with: F.circle(50, 50, 20), .difference)
        #expect(ring.subpaths.count == 2)
        let areas = ring.subpaths.map { Self.area(VectorPath($0)) }.sorted()
        #expect(areas[0] < 0 && areas[1] > 0)
        #expect(abs(areas[0] + .pi * 400) < 1 && abs(areas[1] - .pi * 1600) < 4)
        #expect(!ring.contains(CGPoint(x: 50, y: 50)) && ring.contains(CGPoint(x: 15, y: 50)))
    }

    @Test func adjacentRectanglesUniteIntoOneRectangle() {
        let u = F.rect(0, 0, 40, 40).combined(with: F.rect(40, 0, 40, 40), .union)
        #expect(u.subpaths.count == 1 && u.anchorCount == 4)
        #expect(u.bounds.equalTo(CGRect(x: 0, y: 0, width: 80, height: 40)))
        let three = VectorPath.union(of: [F.rect(0, 0, 40, 40), F.rect(40, 0, 40, 40), F.rect(0, 40, 80, 20)])
        #expect(three.subpaths.count == 1 && three.anchorCount == 4)
        // A 6 × 6 grid of touching squares unites into one square; with the centre square missing, a frame.
        let grid = (0..<36).map { F.rect(Double($0 % 6) * 10, Double($0 / 6) * 10, 10, 10) }
        let square = VectorPath.union(of: grid)
        #expect(square.subpaths.count == 1 && square.anchorCount == 4)
        let frame = VectorPath.union(of: grid.enumerated().filter { ![14, 15, 20, 21].contains($0.offset) }.map(\.element))
        #expect(frame.subpaths.count == 2 && frame.anchorCount == 8)
        #expect(abs(Self.area(frame) - 3200) < 1e-9)
    }

    @Test func anchorCountStaysEconomical() {
        var r = BooleanRandom(seed: 0xA2C4)
        var ours = 0, coreGraphics = 0, inputs = 0
        for _ in 0..<60 {
            let a = F.shape(&r, center: CGPoint(x: r.range(80, 120), y: 100), radius: r.range(40, 80))
            let b = F.shape(&r, center: CGPoint(x: r.range(80, 120), y: 100), radius: r.range(40, 80))
            inputs += a.anchorCount + b.anchorCount
            for op in BooleanOperation.allCases {
                ours += a.combined(with: b, op).anchorCount
                coreGraphics += VectorPath(cgPath: BooleanOracle.combine(a, .nonZero, b, .nonZero, op)).anchorCount
            }
        }
        print("BooleanIdentity anchors over 240 operations: engine \(ours), CoreGraphics \(coreGraphics), inputs \(inputs)")
        #expect(ours <= coreGraphics)
        #expect(ours <= inputs * 4)
    }

    @Test func normalizeResolvesSelfIntersections() {
        let figureEight = VectorPath.polygon([CGPoint(x: 0, y: 0), CGPoint(x: 40, y: 40), CGPoint(x: 40, y: 0),
                                              CGPoint(x: 0, y: 40)])
        let n = figureEight.normalized()
        #expect(abs(Self.area(n) - 800) < 1e-9)
        #expect(n.subpaths.count == 2)
        let pentagram = VectorPath.polygon((0..<5).map { k in
            let angle = -Double.pi / 2 + Double(k) * 4 * .pi / 5
            return CGPoint(x: 50 + 40 * cos(angle), y: 50 + 40 * sin(angle))
        })
        let nonZero = pentagram.normalized(rule: .nonZero), evenOdd = pentagram.normalized(rule: .evenOdd)
        #expect(nonZero.contains(CGPoint(x: 50, y: 50)) && !evenOdd.contains(CGPoint(x: 50, y: 50)))
        #expect(nonZero.subpaths.count == 1 && evenOdd.subpaths.count == 5)
        // Overlapping subpaths of one path merge.
        let overlapping = F.rect(0, 0, 40, 40) + F.rect(20, 20, 40, 40)
        #expect(overlapping.normalized().subpaths.count == 1)
        #expect(abs(Self.area(overlapping.normalized()) - 2800) < 1e-9)
    }
}
