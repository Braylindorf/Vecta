import CoreGraphics
import Foundation
import Testing
@testable import VectaGeometry

struct GeometryRandom {
    var state: UInt64 = 0x8d6e_3c96_70de_2a17

    mutating func next() -> Double {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Double(state >> 11) * 0x1p-53
    }

    mutating func point(size: Double) -> CGPoint {
        CGPoint(x: (next() - 0.5) * size, y: (next() - 0.5) * size)
    }
}

func path(for segment: CubicSegment) -> VectorPath {
    VectorPath(Subpath(anchors: [
        Anchor(point: segment.p0, handleIn: segment.p0, handleOut: segment.c1),
        Anchor(point: segment.p3, handleIn: segment.c2, handleOut: segment.p3)
    ]))
}

@Suite struct CurveKernelTests {
    @Test func boundsContainmentAndFlatnessMatchQuartzOnSeededCurves() {
        var random = GeometryRandom()
        let cases = [
            CubicSegment(p0: .zero, c1: CGPoint(x: 60, y: 80), c2: CGPoint(x: -60, y: 80), p3: .zero),
            CubicSegment(p0: .zero, c1: CGPoint(x: 100, y: 0), c2: CGPoint(x: -90, y: 1e-8), p3: CGPoint(x: 10, y: 0)),
            CubicSegment(p0: CGPoint(x: 30, y: 30), c1: CGPoint(x: 30, y: 30),
                         c2: CGPoint(x: 30, y: 30), p3: CGPoint(x: 30, y: 30))
        ] + (0..<28).map { _ in
            CubicSegment(p0: random.point(size: 100), c1: random.point(size: 150),
                         c2: random.point(size: 150), p3: random.point(size: 100))
        }
        for (i, s) in cases.enumerated() {
            for scale in [1e-3, 1.0, 1e6] {
                let coordinates = CGAffineTransform(scaleX: scale, y: scale).concatenating(
                    CGAffineTransform(translationX: 72 * scale, y: -39 * scale))
                let curve = path(for: s).applying(coordinates)
                let measured = curve.bounds, oracle = curve.cgPath.boundingBoxOfPath
                let boundsError = max(abs(measured.minX - oracle.minX), abs(measured.maxX - oracle.maxX),
                                      abs(measured.minY - oracle.minY), abs(measured.maxY - oracle.maxY))
                #expect(boundsError < 3e-8 * scale, "curve \(i) scale \(scale) error \(boundsError)")
                let tolerance = 0.02 * scale
                let flattened = curve.flattened(tolerance: tolerance)[0]
                let proxy = VectorPath.polygon(flattened.points, closed: false)
                let transformed = curve.subpaths[0].segment(at: 0)
                var maximum = 0.0
                for j in 0...160 {
                    let p = transformed.point(at: Double(j) / 160)
                    maximum = max(maximum, proxy.nearestLocation(to: p)?.distance ?? .infinity)
                }
                #expect(maximum <= tolerance * (1 + 1e-8), "curve \(i) scale \(scale)")
                if measured.width > 0, measured.height > 0 {
                    for _ in 0..<64 {
                        let p = CGPoint(x: measured.minX + random.next() * measured.width,
                                        y: measured.minY + random.next() * measured.height)
                        // Quartz coverage near the boundary is sensitive to its internal flattening.
                        if (proxy.nearestLocation(to: p)?.distance ?? 0) < 2 * tolerance { continue }
                        let line = CubicSegment.straight(transformed.p3, transformed.p0)
                        if line.nearest(to: p).distance < 2 * tolerance { continue }
                        let expected = curve.cgPath.contains(p)
                        #expect(curve.contains(p) == expected, "curve \(i) scale \(scale) point \(p)")
                        #expect(proxy.contains(p) == expected, "flattened curve \(i) scale \(scale) point \(p)")
                    }
                }
            }
        }
    }

    @Test func windingRulesAndSignedAreaUseImplicitClosure() {
        let outer = VectorPath.rect(CGRect(x: 0, y: 0, width: 40, height: 40))
        let inner = VectorPath.rect(CGRect(x: 10, y: 10, width: 20, height: 20))
        let center = CGPoint(x: 20, y: 20)
        for shape in [outer + inner, outer + inner.reversed()] {
            for rule in FillRule.allCases {
                #expect(shape.contains(center, rule: rule) == shape.cgPath.contains(center, using: rule.cgFillRule))
                for point in [CGPoint(x: 40, y: 20), CGPoint(x: 20, y: 40), CGPoint(x: 10, y: 20), .zero] {
                    #expect(shape.contains(point, rule: rule) == shape.cgPath.contains(point, using: rule.cgFillRule))
                }
            }
        }
        #expect((outer + inner.reversed()).area == 1200)
        #expect(outer.isClockwise)
        #expect(!outer.reversed().isClockwise)
        let open = VectorPath.polygon([.zero, CGPoint(x: 3, y: 0), CGPoint(x: 0, y: 4)], closed: false)
        #expect(open.area == 6)
        #expect(open.contains(CGPoint(x: 1, y: 1)))
    }

    @Test func nearestFindsStationaryMinimaAndKeepsEndpointSolutions() {
        var random = GeometryRandom()
        for _ in 0..<36 {
            let curve = CubicSegment(p0: random.point(size: 80), c1: random.point(size: 100),
                                     c2: random.point(size: 100), p3: random.point(size: 80))
            let query = random.point(size: 90)
            let hit = curve.nearest(to: query)
            let sampled = (0...1024).map {
                (curve.point(at: Double($0) / 1024).curveVector - query.curveVector).magnitude
            }.min() ?? .infinity
            #expect(hit.distance <= sampled + 1e-10)
            #expect(hit.point == curve.point(at: hit.t))
            if hit.t > 1e-8 && hit.t < 1 - 1e-8 {
                #expect(abs((hit.point.curveVector - query.curveVector).dot(curve.velocity(hit.t))) < 1e-7)
            }
        }
        let line = CubicSegment.straight(.zero, CGPoint(x: 40, y: 0))
        let hit = line.nearest(to: CGPoint(x: 10, y: 8))
        #expect(hit.t == 0.25 && line.point(at: hit.t) == hit.point)
        #expect(line.split(at: hit.t).0.p3 == hit.point)
    }

    @Test func nearLinesAndInvalidCoordinatesStayBounded() {
        let near = CubicSegment(p0: .zero, c1: CGPoint(x: 2, y: 1e-6), c2: CGPoint(x: 99, y: -1e-6),
                                p3: CGPoint(x: 100, y: 0))
        #expect(path(for: near).flattened(tolerance: 1e-5)[0].points.count == 2)
        let invalid = VectorPath.line(from: .zero, to: CGPoint(x: Double.nan, y: 0))
        #expect(invalid.flattened(tolerance: 0.1).isEmpty)
        #expect(invalid.bounds.isNull)
        #expect(invalid.nearestLocation(to: .zero) == nil)
        #expect(!invalid.contains(.zero))
        #expect(invalid.stroked(StrokeGeometry(width: 2)).isEmpty)
        #expect(path(for: near).flattened(tolerance: .infinity).isEmpty)
    }

    @Test func lengthsTrimAcrossContoursAndCurvatureHasDocumentSign() throws {
        let s = CubicSegment(p0: .zero, c1: CGPoint(x: 120, y: 0), c2: CGPoint(x: 120, y: 150), p3: CGPoint(x: 160, y: 180))
        let curve = path(for: s)
        let destination = CGPoint(x: 510, y: 0)
        let compound = curve + .line(from: CGPoint(x: 500, y: 0), to: destination)
        let trimmed = compound.trimmed(from: s.length * 0.3, to: s.length + 7)
        #expect(abs(trimmed.length - (s.length * 0.7 + 7)) < 1e-7)
        let location = try #require(compound.location(atDistance: s.length + 7))
        #expect(location.subpath == 1 && location.t == 0.7)
        #expect(compound.location(atDistance: .infinity)?.point == destination)
        #expect(compound.tangent(atDistance: s.length + 7) == CGVector(dx: 1, dy: 0))
        let circle = VectorPath.ellipse(in: CGRect(x: -10, y: -10, width: 20, height: 20))
        #expect(abs(circle.length - 20 * .pi) < 0.01)
        #expect(abs(circle.area - 100 * .pi) < 0.1)
        let quarter = circle.subpaths[0].segment(at: 0)
        let curvature = try #require(quarter.curvature(at: 0.5))
        #expect(abs(curvature - 0.1) < 0.001)
        let sCurve = CubicSegment(p0: .zero, c1: CGPoint(x: 4, y: 10), c2: CGPoint(x: 6, y: -10), p3: CGPoint(x: 10, y: 0))
        let inflection = try #require(sCurve.inflections.first)
        #expect(abs(inflection - 0.5) < 1e-12)
        #expect(sCurve.extrema.count == 2)
    }

    @Test func analyticAndSubdividedIntersectionsReturnBothParameters() throws {
        func cubic(_ y: Double) -> CubicSegment {
            CubicSegment(p0: CGPoint(x: 0, y: y), c1: CGPoint(x: 1, y: -y / 3),
                         c2: CGPoint(x: 2, y: -y / 3), p3: CGPoint(x: 3, y: y))
        }
        let baseline = CubicSegment.straight(CGPoint(x: -1, y: 0), CGPoint(x: 4, y: 0))
        for hits in [baseline.intersections(with: cubic(1)), cubic(1).intersections(with: cubic(-1))] {
            #expect(hits.count == 1)
            let hit = try #require(hits.first)
            #expect(abs(hit.first - 0.5) < 2e-7 && abs(hit.second - 0.5) < 2e-7)
        }
        let a = cubic(1)
        let child = a.portion(from: 0.2, to: 0.6)
        let overlap = a.intersections(with: child)
        #expect(overlap.count == 2)
        #expect(abs((overlap.first?.first ?? 0) - 0.2) < 1e-9)
        #expect(abs((overlap.last?.first ?? 0) - 0.6) < 1e-9)

        let box = VectorPath.rect(CGRect(x: 0, y: 0, width: 10, height: 10))
        let diagonal = VectorPath.line(from: CGPoint(x: -1, y: -1), to: CGPoint(x: 11, y: 11))
        let corners = box.intersections(with: diagonal)
        #expect(corners.count == 2)
        #expect(corners.first?.point == .zero)
        #expect(corners.last?.point == CGPoint(x: 10, y: 10))
        let overlappingLines = baseline.intersections(with: .straight(CGPoint(x: 3, y: 0), CGPoint(x: 0, y: 0)))
        #expect(overlappingLines.count == 2)

        let folded = CubicSegment(p0: .zero, c1: CGPoint(x: 10, y: 0),
                                  c2: CGPoint(x: -10, y: 0), p3: .zero)
        let overlappingCurve = CubicSegment(p0: CGPoint(x: 0.5, y: 0), c1: CGPoint(x: 0.9, y: 0),
                                            c2: CGPoint(x: 1.7, y: 0), p3: CGPoint(x: 2, y: 0))
        let foldedHits = folded.intersections(with: overlappingCurve)
        #expect(foldedHits.count == 4)
        for hit in foldedHits {
            #expect((folded.point(at: hit.first).curveVector - overlappingCurve.point(at: hit.second).curveVector).magnitude < 1e-9)
        }
    }
}
