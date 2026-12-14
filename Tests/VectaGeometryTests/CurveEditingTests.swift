import CoreGraphics
import Foundation
import Testing
@testable import VectaGeometry

@Suite struct CurveEditingTests {
    @Test func fittingKeepsCornersAndBoundsSampleError() throws {
        let samples: [CGPoint] = (0...400).map { i in
            let t = Double(i) / 400
            return CGPoint(x: 120 * t, y: 20 * sin(2 * .pi * t))
        }
        let fit = PathFitter.fit(points: samples, tolerance: 0.1)
        #expect(fit.anchors.count < 15)
        #expect(fit.anchors.first?.point == samples.first)
        #expect(fit.anchors.last?.point == samples.last)
        let path = VectorPath(fit)
        var maximum = 0.0
        for sample in samples { maximum = max(maximum, path.nearestLocation(to: sample)?.distance ?? .infinity) }
        #expect(maximum <= 0.1)

        let withCorner = [CGPoint.zero, CGPoint(x: 10, y: 0), CGPoint(x: 20, y: 0),
                          CGPoint(x: 20, y: 10), CGPoint(x: 20, y: 20)]
        let cornered = PathFitter.fit(points: withCorner, tolerance: 4)
        #expect(cornered.anchors.contains { $0.point == withCorner[2] && $0.kind == .corner })

        let circle = (0...160).map { i in CGPoint(x: 40 * cos(Double(i) * .pi / 80), y: 40 * sin(Double(i) * .pi / 80)) }
        let closed = PathFitter.fit(points: Array(circle.dropLast()) + [circle[0]], isClosed: true, tolerance: 0.1)
        #expect(closed.isClosed)
        #expect(closed.anchors.count < 16)
        #expect(closed.anchors.first?.kind == .smooth)
        for p in circle { #expect((VectorPath(closed).nearestLocation(to: p)?.distance ?? .infinity) <= 0.1) }
    }

    @Test func simplificationBoundsContinuousDeviationWithoutMovingOpenEndpoints() {
        let source = VectorPath.polygon((0...100).map { i in
            CGPoint(x: Double(i), y: 8 * sin(Double(i) / 13))
        }, closed: false)
        let simplified = source.simplified(tolerance: 0.15)
        #expect(simplified.anchorCount < 18)
        #expect(simplified.subpaths[0].anchors.first?.point == source.subpaths[0].anchors.first?.point)
        #expect(simplified.subpaths[0].anchors.last?.point == source.subpaths[0].anchors.last?.point)
        for i in 0...300 {
            let expected = source.location(atDistance: source.length * Double(i) / 300)
            if let expected { #expect((simplified.nearestLocation(to: expected.point)?.distance ?? .infinity) <= 0.15) }
            let actual = simplified.location(atDistance: simplified.length * Double(i) / 300)
            if let actual { #expect((source.nearestLocation(to: actual.point)?.distance ?? .infinity) <= 0.15) }
        }
        let smoothed = source.smoothed(tolerance: 0.15)
        #expect(smoothed.anchorCount < 18)
        #expect(smoothed.subpaths[0].anchors.first?.point == source.subpaths[0].anchors.first?.point)
    }

    @Test func roundingMakesTangentFilletsAndSupportsSpecificAnchors() throws {
        let rect = VectorPath.rect(CGRect(x: 0, y: 0, width: 40, height: 20))
        let all = rect.roundingCorners(radius: 4)
        let expected = VectorPath.roundedRect(rect.bounds, radius: 4)
        #expect(abs(all.area - expected.area) < 1e-8)
        #expect(all.anchorCount == 8)
        let one = rect.roundingCorners(radii: [AnchorIndex(subpath: 0, anchor: 2): 4])
        #expect(one.anchorCount == 5)
        #expect(one.subpaths[0].isClosed)
        #expect(!one.contains(CGPoint(x: 39.9, y: 19.9)))
        #expect(one.contains(CGPoint(x: 39.9, y: 0.1)))

        let start = CGPoint(x: 0, y: 4), corner = CGPoint(x: 20, y: 0), end = CGPoint(x: 25, y: 20)
        let shape = VectorPath(Subpath(anchors: [
            Anchor(point: start, handleIn: start, handleOut: CGPoint(x: 5, y: -4)),
            Anchor(point: corner, handleIn: CGPoint(x: 15, y: 0), handleOut: CGPoint(x: 20, y: 5)),
            Anchor(point: end, handleIn: CGPoint(x: 29, y: 17), handleOut: end)
        ]))
        let rounded = shape.roundingCorners(radius: 3)
        #expect(rounded.anchorCount == 4)
        let sub = try #require(rounded.subpaths.first)
        let arc = sub.segment(at: 1)
        #expect(arc.direction(atEnd: false).dot(sub.segment(at: 0).direction(atEnd: true)) > 1 - 1e-8)
        #expect(arc.direction(atEnd: true).dot(sub.segment(at: 2).direction(atEnd: false)) > 1 - 1e-8)
    }

    @Test func midpointRefitConversionAndJoiningAreShapeAware() throws {
        let segment = CubicSegment(p0: .zero, c1: CGPoint(x: 5, y: 15), c2: CGPoint(x: 12, y: -7), p3: CGPoint(x: 17, y: 10))
        let curve = path(for: segment)
        let inserted = curve.addingMidpointAnchors()
        #expect(inserted.anchorCount == 3)
        #expect(abs(inserted.subpaths[0].segment(at: 0).length - segment.length / 2) < 1e-7)
        let restored = inserted.removingAnchor(at: AnchorIndex(subpath: 0, anchor: 1))
        let roundTrip = restored.subpaths[0].segment(at: 0)
        #expect((roundTrip.c1.curveVector - segment.c1.curveVector).magnitude < 1e-9)
        #expect((roundTrip.c2.curveVector - segment.c2.curveVector).magnitude < 1e-9)

        let corner = VectorPath.polygon([.zero, CGPoint(x: 20, y: 0), CGPoint(x: 20, y: 20)], closed: false)
        let index = AnchorIndex(subpath: 0, anchor: 1)
        let smooth = corner.settingAnchorKind(.smooth, at: index)
        let anchor = smooth[index]
        #expect(anchor.kind == .smooth && anchor.hasHandleIn && anchor.hasHandleOut)
        let a = anchor.point.curveVector - anchor.handleIn.curveVector
        let b = anchor.handleOut.curveVector - anchor.point.curveVector
        #expect(a.unit.dot(b.unit) > 1 - 1e-10)
        #expect(smooth.settingAnchorKind(.corner, at: index)[index].handleOut == anchor.handleOut)

        let extra = VectorPath.line(from: CGPoint(x: 24, y: 12), to: segment.p3)
        let joined = (curve + extra).joiningOpenSubpaths(0, 1, reversingSecond: true)
        #expect(joined.subpaths.count == 1)
        #expect(joined.anchorCount == 3)
        #expect(joined.subpaths[0].segment(at: 0) == segment)
        let cutLocation = try #require(joined.location(atDistance: segment.length))
        var cut = joined
        cut.cut(at: cutLocation)
        #expect(cut.subpaths.count == 2)
        #expect(cut.subpaths[0].anchors.last?.point == cut.subpaths[1].anchors.first?.point)
        #expect(abs(cut.length - joined.length) < 1e-8)
    }
}
