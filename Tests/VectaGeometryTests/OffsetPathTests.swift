import CoreGraphics
import Foundation
import Testing
@testable import VectaGeometry

/// Offset Path keeps the structure of the shape it grows: one offset cubic per segment within a tight bound, joins
/// only at real corners.
@Suite struct OffsetPathTests {
    /// Largest gap between `|distance|` and how far the offset's outline is from the original's.
    static func distanceError(_ result: VectorPath, from original: VectorPath, distance: Double) -> Double {
        var worst = 0.0
        for sub in result.subpaths {
            for segment in sub.segments {
                for k in 0...16 {
                    let p = segment.point(at: Double(k) / 16)
                    worst = max(worst, abs((original.nearestLocation(to: p)?.distance ?? .infinity) - abs(distance)))
                }
            }
        }
        return worst
    }

    static func corners(_ path: VectorPath) -> [CGPoint] {
        path.subpaths.flatMap { $0.anchors.filter { $0.kind == .corner }.map(\.point) }
    }

    @Test func circleOffsetsToAFourAnchorCircle() {
        let circle = VectorPath.ellipse(in: CGRect(x: 100, y: 100, width: 100, height: 100))
        let grown = circle.offset(by: 6)
        #expect(grown.anchorCount == 4)
        #expect(grown.subpaths.count == 1 && grown.subpaths[0].anchors.allSatisfy { $0.kind == .smooth })
        #expect(Self.distanceError(grown, from: circle, distance: 6) <= OffsetEngine.tolerance(for: 6))
        let bounds = grown.bounds
        #expect(abs(bounds.width - 112) < 0.01 && abs(bounds.height - 112) < 0.01)

        let shrunk = circle.offset(by: -6)
        #expect(shrunk.anchorCount == 4)
        #expect(Self.distanceError(shrunk, from: circle, distance: 6) <= OffsetEngine.tolerance(for: 6))
    }

    @Test func roundedRectangleOffsetsToARoundedRectangle() {
        let shape = VectorPath.roundedRect(CGRect(x: 0, y: 0, width: 200, height: 120), radius: 20)
        for distance in [6.0, -6.0] {
            let result = shape.offset(by: distance)
            #expect(result.anchorCount == shape.anchorCount)
            #expect(Self.corners(result).isEmpty)
            #expect(Self.distanceError(result, from: shape, distance: distance) <= OffsetEngine.tolerance(for: distance))
            let bounds = result.bounds
            #expect(abs(bounds.width - (200 + 2 * distance)) < 1e-6)
            // Straight sides stay straight, arcs stay single cubics of radius 20 + distance.
            let lines = result.subpaths[0].segments.filter(\.isLine)
            #expect(lines.count == 4)
        }
    }

    @Test func rectangleCornersStaySharpWithAMiterJoin() {
        let square = VectorPath.rect(CGRect(x: 0, y: 0, width: 100, height: 60))
        let mitered = square.offset(by: 5, join: .miter)
        #expect(mitered.anchorCount == 4)
        #expect(Set(Self.corners(mitered).map { "\($0.x),\($0.y)" }) == ["-5.0,-5.0", "105.0,-5.0", "105.0,65.0", "-5.0,65.0"])
        let rounded = square.offset(by: 5, join: .round)
        #expect(rounded.anchorCount == 8)
        #expect(Self.distanceError(rounded, from: square, distance: 5) <= OffsetEngine.tolerance(for: 5))
        let inset = square.offset(by: -5, join: .round)
        #expect(inset.anchorCount == 4)
        #expect(abs(inset.bounds.width - 90) < 1e-9 && abs(inset.bounds.height - 50) < 1e-9)
    }

    @Test func concaveCornerIsTrimmed() {
        let ell = VectorPath.polygon([CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0), CGPoint(x: 100, y: 40),
                                      CGPoint(x: 40, y: 40), CGPoint(x: 40, y: 100), CGPoint(x: 0, y: 100)])
        let grown = ell.offset(by: 4)
        #expect(grown.anchorCount == 6)
        #expect(Self.corners(grown).contains { abs($0.x - 44) < 1e-9 && abs($0.y - 44) < 1e-9 })
    }

    @Test func insetThatPinchesFallsBackAndStaysCompact() {
        // Two discs joined by a thin bar: insetting by more than half the bar's height splits the shape.
        let left = VectorPath.ellipse(in: CGRect(x: 0, y: 0, width: 80, height: 80))
        let right = VectorPath.ellipse(in: CGRect(x: 160, y: 0, width: 80, height: 80))
        let bar = VectorPath.rect(CGRect(x: 40, y: 35, width: 160, height: 10))
        let dumbbell = VectorPath.union(of: [left, bar, right])
        // A round join keeps every point of the eroded outline exactly 8 pt from the original.
        let inset = dumbbell.offset(by: -8, join: .round)
        #expect(inset.subpaths.count == 2)
        // Each half: the remaining disc arc, two small arcs where the bar met it, merged from 18 boolean pieces.
        #expect(inset.subpaths.allSatisfy { $0.anchors.count <= 9 })
        #expect(Self.distanceError(inset, from: dumbbell, distance: 8) <= OffsetEngine.tolerance(for: 8))
    }
}
