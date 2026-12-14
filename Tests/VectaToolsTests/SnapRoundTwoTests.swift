import Foundation
import Testing
import VectaCore
@testable import VectaTools

/// Smart guides added in the second round: path crossings, angle guides and equal spacing.
@MainActor @Suite struct SnapRoundTwoTests {
    func context(_ frames: [CGRect]) -> MockToolContext {
        let (doc, _) = Fixture.rects(frames)
        let ctx = MockToolContext(document: doc)
        ctx.options.smartGuides = true
        ctx.options.snapToPoint = true
        ctx.options.snapToGrid = false
        ctx.options.snapTolerance = 6
        return ctx
    }

    @Test func snapsToWherePathsCross() {
        // Two squares whose edges cross at (200, 100) and (150, 150), away from every anchor and centre.
        let ctx = context([CGRect(x: 100, y: 50, width: 100, height: 100), CGRect(x: 150, y: 100, width: 100, height: 100)])
        let snapper = Snapper()
        snapper.begin(ctx)
        for (near, crossing) in [(CGPoint(x: 198, y: 103), CGPoint(x: 200, y: 100)), (CGPoint(x: 152, y: 147), CGPoint(x: 150, y: 150))] {
            let hit = snapper.snap(near)
            #expect(hit.point == crossing && hit.kind == .intersect)
        }
    }

    @Test func angleGuidesRunAt45DegreesFromTheOrigin() {
        let ctx = context([])
        let snapper = Snapper()
        snapper.begin(ctx)
        let origin = CGPoint(x: 100, y: 100)
        let hit = snapper.snap(CGPoint(x: 203, y: 199), from: origin)
        #expect(hit.kind == .angle)
        #expect(abs(hit.point.x - 100 - (hit.point.y - 100)) < 1e-9)
        #expect(snapper.overlay.contains { if case .label(let text, _) = $0 { text == "-45.0°" } else { false } })
        // Off every ray: untouched.
        #expect(snapper.snap(CGPoint(x: 230, y: 160), from: origin).point == CGPoint(x: 230, y: 160))
    }

    @Test func movingBoxLandsAtEqualSpacing() {
        // Neighbours at 0…100 and 200…300; a 50 pt box dropped near the middle centres between them.
        let ctx = context([CGRect(x: 0, y: 0, width: 100, height: 100), CGRect(x: 200, y: 0, width: 100, height: 100)])
        let snapper = Snapper()
        snapper.begin(ctx)
        let box = CGRect(x: 120, y: 400, width: 50, height: 50)
        let move = snapper.snapMove(bounds: box, grab: box.center, delta: CGPoint(x: 3, y: -380))
        #expect(approx(move.x, 5))
        #expect(snapper.overlay.contains { if case .label("spacing", _) = $0 { true } else { false } })

        // Past the right neighbour, the box repeats the 100 pt gap between the two.
        let far = snapper.snapMove(bounds: box, grab: box.center, delta: CGPoint(x: 278, y: -380))
        #expect(approx(far.x, 280))
    }
}
