import Foundation
import Testing
import VectaCore
@testable import VectaTools

@MainActor @Suite struct SnapTests {
    func context(_ frames: [CGRect], guides: [Guide] = []) -> MockToolContext {
        var (doc, _) = Fixture.rects(frames)
        doc.guides = guides
        let ctx = MockToolContext(document: doc)
        ctx.options.smartGuides = true
        ctx.options.snapToPoint = true
        ctx.options.snapToGuides = true
        ctx.options.snapToGrid = false
        ctx.options.snapTolerance = 6
        return ctx
    }

    @Test func snapsToAnchorsWithinTheToleranceAndLabelsThem() {
        let ctx = context([CGRect(x: 100, y: 100, width: 100, height: 100)])
        let snapper = Snapper()
        snapper.begin(ctx)
        let hit = snapper.snap(CGPoint(x: 203, y: 196))
        #expect(hit.point == CGPoint(x: 200, y: 200) && hit.kind == .anchor)
        #expect(snapper.overlay.contains { if case .label("anchor", _) = $0 { true } else { false } })
        let miss = snapper.snap(CGPoint(x: 230, y: 250))
        #expect(miss.point == CGPoint(x: 230, y: 250) && !miss.isSnapped)
    }

    @Test func toleranceIsInScreenPoints() {
        let ctx = context([CGRect(x: 100, y: 100, width: 100, height: 100)])
        ctx.viewport = Viewport(zoom: 4, center: CGPoint(x: 200, y: 200))
        let snapper = Snapper()
        snapper.begin(ctx)
        #expect(snapper.snap(CGPoint(x: 203, y: 200)).point == CGPoint(x: 203, y: 200)) // 12 screen points away
        #expect(snapper.snap(CGPoint(x: 201, y: 200)).point == CGPoint(x: 200, y: 200)) // 4 screen points away
    }

    @Test func alignsEdgesAndCentresAndDrawsTheGuide() {
        let ctx = context([CGRect(x: 100, y: 100, width: 100, height: 100)])
        let snapper = Snapper()
        snapper.begin(ctx)
        let r = snapper.snap(CGPoint(x: 153, y: 430))
        #expect(r.point == CGPoint(x: 150, y: 430) && r.snappedX && !r.snappedY && r.kind == .center)
        let guide = snapper.overlay.contains {
            if case .line(let a, let b, let style) = $0 { return a.x == 150 && b.x == 150 && style.role == .smartGuide && b.y >= 430 && a.y <= 100 }
            return false
        }
        #expect(guide)
    }

    @Test func hysteresisHoldsASnapUntilThePointerLeavesFurther() {
        let ctx = context([CGRect(x: 100, y: 100, width: 100, height: 100)])
        let snapper = Snapper()
        snapper.begin(ctx)
        #expect(snapper.snap(CGPoint(x: 105, y: 400)).point.x == 100)
        // 7 pt is past the 6 pt acquire radius but inside the 9 pt release radius: still held.
        #expect(snapper.snap(CGPoint(x: 107, y: 400)).point.x == 100)
        #expect(snapper.snap(CGPoint(x: 110, y: 400)).point.x == 110)
        // Approaching from outside, 7 pt does not acquire.
        #expect(snapper.snap(CGPoint(x: 107, y: 400)).point.x == 107)
    }

    @Test func rulerGuidesAndTheirIntersectionsWithPaths() {
        let ctx = context([CGRect(x: 100, y: 100, width: 100, height: 100)], guides: [Guide(axis: .vertical, position: 160)])
        ctx.options.smartGuides = false
        let snapper = Snapper()
        snapper.begin(ctx)
        let onGuide = snapper.snap(CGPoint(x: 157, y: 400))
        #expect(onGuide.point == CGPoint(x: 160, y: 400) && onGuide.kind == .guide)
        let crossing = snapper.snap(CGPoint(x: 158, y: 203))
        #expect(crossing.point == CGPoint(x: 160, y: 200) && crossing.kind == .intersect)
    }

    @Test func gridSnapsWhenOnAndEachFlagTurnsItsSnappingOff() {
        let ctx = context([CGRect(x: 100, y: 100, width: 100, height: 100)])
        ctx.options.smartGuides = false
        ctx.options.snapToPoint = false
        ctx.options.snapToGuides = false
        let snapper = Snapper()
        snapper.begin(ctx)
        #expect(!snapper.snap(CGPoint(x: 201, y: 201)).isSnapped)
        ctx.options.snapToGrid = true // 72 pt grid with 8 subdivisions: 9 pt steps
        snapper.begin(ctx)
        #expect(snapper.snap(CGPoint(x: 31, y: 40)).point == CGPoint(x: 27, y: 36))
    }

    @Test func snapsToOutlinesBetweenAnchors() {
        let ctx = context([CGRect(x: 100, y: 100, width: 300, height: 100)])
        let snapper = Snapper()
        snapper.begin(ctx)
        let r = snapper.snap(CGPoint(x: 273, y: 103))
        #expect(r.point == CGPoint(x: 273, y: 100) && r.kind == .path)
    }

    @Test func movingBoundsSnapEdgesAndSkipExcludedObjects() {
        var (doc, ids) = Fixture.rects([CGRect(x: 100, y: 100, width: 100, height: 100), CGRect(x: 400, y: 300, width: 50, height: 50)])
        doc.artboards = []
        let ctx = MockToolContext(document: doc)
        let snapper = Snapper()
        snapper.begin(ctx, excluding: [ids[1]])
        let moving = CGRect(x: 400, y: 300, width: 50, height: 50)
        // Left edge 404 → 400 is its own old position (excluded); right edge near 200? Move so the left edge lands near 203.
        let d = snapper.snapMove(bounds: moving, grab: CGPoint(x: 425, y: 325), delta: CGPoint(x: -197, y: -150))
        #expect(d == CGPoint(x: -200, y: -150)) // left edge 200 meets the square's right edge, top edge 150 meets its centre
    }

    @Test func staysFastOnTenThousandObjects() {
        var doc = Document(size: CGSize(width: 10000, height: 10000))
        doc.layers[0].children = (0..<10_000).map { i in
            Node.shape(.rectangle(frame: CGRect(x: Double(i % 100) * 100, y: Double(i / 100) * 100, width: 60, height: 60), cornerRadii: [0, 0, 0, 0], rotation: 0))
        }
        let ctx = MockToolContext(document: doc)
        ctx.viewport = Viewport(zoom: 1, center: CGPoint(x: 5000, y: 5000))
        let index = SceneIndex.shared(for: ctx)
        let builds = index.buildCount
        let snapper = Snapper()
        let clock = ContinuousClock()
        let collect = clock.measure { snapper.begin(ctx) }
        var hits = 0
        let moves = clock.measure {
            for i in 0..<1000 {
                let p = CGPoint(x: 4600 + Double(i % 40) * 20 + 0.5, y: 4700 + Double(i / 40) * 20 + 0.5)
                if snapper.snap(p).isSnapped { hits += 1 }
                if SceneIndex.shared(for: ctx).pick(at: p, tolerance: 3, deep: false, in: ctx.document) != nil { hits += 1 }
            }
        }
        #expect(hits > 0)
        #expect(SceneIndex.shared(for: ctx).buildCount == builds) // pointer moves never rebuild the index
        #expect(collect < .milliseconds(500), "collecting candidates took \(collect)")
        #expect(moves < .milliseconds(500), "1000 snaps and picks took \(moves)")
    }
}
