import CoreGraphics
import Testing
@testable import VectaGeometry

@Suite struct VectorPathTests {
    @Test func cgPathRoundTripKeepsAnchorsAndClosure() {
        let ellipse = VectorPath.ellipse(in: CGRect(x: 10, y: 20, width: 100, height: 60))
        let back = VectorPath(cgPath: ellipse.cgPath)
        #expect(back.subpaths.count == 1)
        #expect(back.subpaths[0].isClosed)
        #expect(back.subpaths[0].anchors.count == 4)
        #expect(abs(back.bounds.width - 100) < 0.01 && abs(back.bounds.height - 60) < 0.01)
    }

    @Test func flatteningStaysWithinTolerance() {
        let circle = VectorPath.ellipse(in: CGRect(x: -50, y: -50, width: 100, height: 100))
        let line = circle.flattened(tolerance: 0.05)[0]
        #expect(line.isClosed && line.points.count > 8)
        for p in line.points { #expect(abs(hypot(p.x, p.y) - 50) < 0.1) }
    }

    @Test func booleanUnionCoversBothRectangles() {
        let a = VectorPath.rect(CGRect(x: 0, y: 0, width: 10, height: 10))
        let b = VectorPath.rect(CGRect(x: 5, y: 5, width: 10, height: 10))
        let u = a.combined(with: b, .union)
        #expect(u.contains(CGPoint(x: 1, y: 1)) && u.contains(CGPoint(x: 14, y: 14)))
        #expect(!u.contains(CGPoint(x: 14, y: 1)))
        let d = a.combined(with: b, .difference)
        #expect(d.contains(CGPoint(x: 1, y: 1)) && !d.contains(CGPoint(x: 7, y: 7)))
    }

    @Test func insertAnchorKeepsShape() {
        var path = VectorPath.ellipse(in: CGRect(x: 0, y: 0, width: 80, height: 80))
        let before = path.bounds
        let location = path.nearestLocation(to: CGPoint(x: 80, y: 80))!
        path.insertAnchor(at: location)
        #expect(path.subpaths[0].anchors.count == 5)
        #expect(abs(path.bounds.width - before.width) < 1e-6)
    }

    @Test func strokeOutlineContainsCentreLine() {
        let line = VectorPath.line(from: .zero, to: CGPoint(x: 100, y: 0))
        let outline = line.stroked(StrokeGeometry(width: 10))
        #expect(outline.contains(CGPoint(x: 50, y: 4)) && !outline.contains(CGPoint(x: 50, y: 6)))
    }
}
