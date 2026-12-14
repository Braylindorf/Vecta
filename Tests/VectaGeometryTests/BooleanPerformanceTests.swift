import CoreGraphics
import Foundation
import Testing
@testable import VectaGeometry

/// Timings of the boolean engine on large inputs. Numbers are only meaningful in a release build
/// (`swift test -c release --filter BooleanPerformanceTests`); debug builds run the same work and print.
@Suite(.serialized) struct BooleanPerformanceTests {
    static func time<T>(_ label: String, repeats: Int = 3, _ body: () -> T) -> (T, Double) {
        var best = Double.infinity
        var result: T?
        for _ in 0..<repeats {
            let start = DispatchTime.now().uptimeNanoseconds
            result = body()
            best = min(best, Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
        }
        #if DEBUG
        let mode = "debug"
        #else
        let mode = "release"
        #endif
        print(String(format: "BooleanPerformance [%@] %@: %.2f ms", mode, label, best))
        return (result!, best)
    }

    /// A wavy closed curve of `count` cubic segments.
    static func wavy(center: CGPoint, radius: Double, waves: Int, count: Int, phase: Double) -> VectorPath {
        var anchors: [Anchor] = []
        func point(_ a: Double) -> CGPoint {
            let r = radius * (1 + 0.2 * sin(Double(waves) * a + phase))
            return CGPoint(x: center.x + cos(a) * r, y: center.y + sin(a) * r)
        }
        let step = 2 * Double.pi / Double(count)
        for i in 0..<count {
            let a = Double(i) * step
            let p = point(a), before = point(a - 1e-4), after = point(a + 1e-4)
            let d = CGVector(dx: (after.x - before.x) / 2e-4 * step / 3, dy: (after.y - before.y) / 2e-4 * step / 3)
            anchors.append(Anchor(point: p, handleIn: CGPoint(x: p.x - d.dx, y: p.y - d.dy),
                                  handleOut: CGPoint(x: p.x + d.dx, y: p.y + d.dy), kind: .smooth))
        }
        return VectorPath(Subpath(anchors: anchors, isClosed: true))
    }

    @Test func twoComplexShapes() {
        let a = Self.wavy(center: CGPoint(x: 0, y: 0), radius: 100, waves: 37, count: 400, phase: 0)
        let b = Self.wavy(center: CGPoint(x: 30, y: 10), radius: 100, waves: 41, count: 400, phase: 1)
        for op in BooleanOperation.allCases {
            let ((path, report), _) = Self.time("two 400-segment shapes, \(op)") {
                BooleanEngine.combineReporting(a, .nonZero, b, .nonZero, op)
            }
            #expect(!report.usedFallback, "\(report.reason ?? "")")
            #expect(!path.isEmpty)
        }
    }

    @Test func hundredOverlappingCirclesRegions() {
        var r = BooleanRandom(seed: 100)
        let circles = (0..<100).map { _ in
            BooleanFixtures.circle(r.range(0, 400), r.range(0, 400), r.range(30, 90))
        }
        let ((regions, report), ms) = Self.time("regions of 100 overlapping circles") {
            BooleanEngine.regionsReporting(of: circles, rules: [])
        }
        print("BooleanPerformance regions of 100 circles: \(regions.count) regions")
        #expect(!report.usedFallback, "\(report.reason ?? "")")
        #expect(regions.count > 100)
        #if !DEBUG
        #expect(ms < 1000)
        #endif
        let (union, _) = Self.time("union of 100 overlapping circles") { VectorPath.union(of: circles) }
        #expect(!union.isEmpty)
    }

    @Test func thousandSegmentSelfUnion() {
        // A spirograph (hypotrochoid) that crosses itself many times, as 1000 cubic segments, with faces of
        // odd and even winding.
        var anchors: [Anchor] = []
        let count = 1000
        func point(_ t: Double) -> CGPoint {
            CGPoint(x: 40 * (2 * cos(t) + 5 * cos(2.0 / 3.0 * t)), y: 40 * (2 * sin(t) - 5 * sin(2.0 / 3.0 * t)))
        }
        let total = 6 * Double.pi, step = total / Double(count)
        for i in 0..<count {
            let t = Double(i) * step
            let p = point(t), before = point(t - 1e-5), after = point(t + 1e-5)
            let d = CGVector(dx: (after.x - before.x) / 2e-5 * step / 3, dy: (after.y - before.y) / 2e-5 * step / 3)
            anchors.append(Anchor(point: p, handleIn: CGPoint(x: p.x - d.dx, y: p.y - d.dy),
                                  handleOut: CGPoint(x: p.x + d.dx, y: p.y + d.dy), kind: .smooth))
        }
        let curve = VectorPath(Subpath(anchors: anchors, isClosed: true))
        for rule in FillRule.allCases {
            let ((path, report), _) = Self.time("1000-segment self-intersecting path, normalize \(rule)") {
                BooleanEngine.normalizeReporting(curve, rule: rule)
            }
            #expect(!report.usedFallback, "\(report.reason ?? "")")
            var wrong = 0
            let box = BooleanOracle.bounds([curve])
            for i in 0..<24 {
                for j in 0..<24 {
                    let p = CGPoint(x: box.minX + box.width * (Double(i) + 0.37) / 24,
                                    y: box.minY + box.height * (Double(j) + 0.61) / 24)
                    if path.contains(p) != curve.contains(p, rule: rule) { wrong += 1 }
                }
            }
            #expect(wrong == 0)
            #expect(!path.isEmpty)
        }
    }
}
