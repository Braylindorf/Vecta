import Testing
import VectaCore
@testable import VectaTools

@MainActor @Suite struct ToolShapeTests {
    func empty() -> MockToolContext { Fixture.context(Document(size: CGSize(width: 1000, height: 800))) }

    @Test func rectangleDragMakesALiveShapeWithTheCurrentAppearance() {
        let ctx = empty()
        ctx.currentAppearance = Appearance(fill: .solid(RGBAColor(hex: 0xFF0000)))
        let g = Gesture(.rectangle, ctx)
        g.drag(CGPoint(x: 100, y: 100), CGPoint(x: 250, y: 180))
        let node = ctx.document.layers[0].children[0]
        #expect(node.pathContent?.liveShape == .rectangle(frame: CGRect(x: 100, y: 100, width: 150, height: 80), cornerRadii: [0, 0, 0, 0], rotation: 0))
        #expect(node.appearance == ctx.currentAppearance)
        #expect(ctx.selection.nodes == [node.id])
        #expect(ctx.commits == ["Rectangle"])
    }

    @Test func shiftSquaresAndOptionDrawsFromTheCentre() {
        let ctx = empty()
        let g = Gesture(.rectangle, ctx)
        g.drag(CGPoint(x: 100, y: 100), CGPoint(x: 250, y: 180), [.shift, .option])
        #expect(approx(ctx.document.layers[0].children[0].geometryBounds, CGRect(x: -50, y: -50, width: 300, height: 300)))
    }

    @Test func ellipseShiftDrawsACircle() {
        let ctx = empty()
        Gesture(.ellipse, ctx).drag(CGPoint(x: 100, y: 100), CGPoint(x: 200, y: 140), .shift)
        guard case .ellipse(let frame, _)? = ctx.document.layers[0].children[0].pathContent?.liveShape else { Issue.record("not an ellipse"); return }
        #expect(frame == CGRect(x: 100, y: 100, width: 100, height: 100))
        #expect(ctx.commits == ["Ellipse"])
    }

    @Test func roundedRectangleUsesTheCornerRadiusAndArrowKeysChangeIt() {
        let ctx = empty()
        ctx.options.cornerRadius = 10
        let g = Gesture(.roundedRectangle, ctx)
        g.drag(CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 300), release: false)
        #expect(g.key(.up))
        #expect(g.key(.up))
        g.tool.pointerUp(ctx.event(at: CGPoint(x: 300, y: 300)), ctx)
        guard case .rectangle(_, let radii, _)? = ctx.document.layers[0].children[0].pathContent?.liveShape else { Issue.record("not a rectangle"); return }
        #expect(radii == [12, 12, 12, 12])
        #expect(ctx.commits == ["Rounded Rectangle"])
    }

    @Test func polygonSidesAndStarPointsChangeWithArrowKeys() {
        let ctx = empty()
        let g = Gesture(.polygon, ctx)
        g.drag(CGPoint(x: 300, y: 300), CGPoint(x: 300, y: 200), release: false)
        #expect(g.key(.down))
        g.tool.pointerUp(ctx.event(at: CGPoint(x: 300, y: 200)), ctx)
        guard case .polygon(let c, let r, let sides, let rotation)? = ctx.document.layers[0].children[0].pathContent?.liveShape else {
            Issue.record("not a polygon"); return
        }
        #expect(c == CGPoint(x: 300, y: 300) && approx(r, 100) && sides == 5 && approx(rotation, 0))
        #expect(ctx.options.polygonSides == 5)

        let s = Gesture(.star, ctx)
        s.drag(CGPoint(x: 600, y: 300), CGPoint(x: 700, y: 300), .shift, release: false)
        #expect(s.key(.up))
        s.tool.pointerUp(ctx.event(at: CGPoint(x: 700, y: 300), modifiers: .shift), ctx)
        guard case .star(_, let outer, let inner, let points, let rot)? = ctx.document.layers[0].children[1].pathContent?.liveShape else {
            Issue.record("not a star"); return
        }
        #expect(approx(outer, 100) && approx(inner, 50) && points == 6 && rot == 0)
        #expect(ctx.commits == ["Polygon", "Star"])
    }

    @Test func commandHoldsTheStarInnerRadius() {
        let ctx = empty()
        let g = Gesture(.star, ctx)
        g.tool.pointerDown(ctx.event(at: CGPoint(x: 300, y: 300)), ctx)
        g.tool.pointerDragged(ctx.event(at: CGPoint(x: 300, y: 200), modifiers: .shift), ctx)
        g.tool.pointerDragged(ctx.event(at: CGPoint(x: 300, y: 100), modifiers: [.shift, .command]), ctx)
        g.tool.pointerUp(ctx.event(at: CGPoint(x: 300, y: 100), modifiers: [.shift, .command]), ctx)
        guard case .star(_, let outer, let inner, _, _)? = ctx.document.layers[0].children[0].pathContent?.liveShape else { Issue.record("not a star"); return }
        #expect(approx(outer, 200) && approx(inner, 50))
        #expect(approx(ctx.options.starInnerRatio, 0.25))
    }

    @Test func lineShiftConstrainsAndHasAStroke() {
        let ctx = empty()
        ctx.currentAppearance = Appearance(fill: .solid(.white))
        Gesture(.line, ctx).drag(CGPoint(x: 100, y: 100), CGPoint(x: 200, y: 106), .shift)
        let node = ctx.document.layers[0].children[0]
        guard case .line(let a, let b)? = node.pathContent?.liveShape else { Issue.record("not a line"); return }
        #expect(a == CGPoint(x: 100, y: 100) && approx(b, CGPoint(x: 200, y: 100)))
        #expect(node.appearance.fills.isEmpty && node.appearance.strokes.count == 1)
        #expect(ctx.commits == ["Line"])
    }

    @Test func spaceMovesTheShapeWhileDrawing() {
        let ctx = empty()
        let g = Gesture(.rectangle, ctx)
        g.tool.pointerDown(ctx.event(at: CGPoint(x: 100, y: 100)), ctx)
        g.tool.pointerDragged(ctx.event(at: CGPoint(x: 200, y: 200)), ctx)
        #expect(g.key(.space))
        g.tool.pointerDragged(ctx.event(at: CGPoint(x: 250, y: 220)), ctx)
        #expect(g.tool.keyUp(.space, modifiers: [], ctx))
        g.tool.pointerDragged(ctx.event(at: CGPoint(x: 300, y: 220)), ctx)
        g.tool.pointerUp(ctx.event(at: CGPoint(x: 300, y: 220)), ctx)
        #expect(approx(ctx.document.layers[0].children[0].geometryBounds, CGRect(x: 150, y: 120, width: 150, height: 100)))
    }

    @Test func clickMakesADefaultShapeAndEscapeCancelsADrag() {
        let ctx = empty()
        let g = Gesture(.ellipse, ctx)
        g.click(CGPoint(x: 400, y: 400))
        #expect(approx(ctx.document.layers[0].children[0].geometryBounds, CGRect(x: 400, y: 400, width: 100, height: 100)))
        #expect(ctx.commits == ["Ellipse"])
        g.drag(CGPoint(x: 100, y: 100), CGPoint(x: 150, y: 150), release: false)
        #expect(ctx.document.layers[0].children.count == 2)
        #expect(g.key(.escape))
        #expect(ctx.document.layers[0].children.count == 1)
        #expect(ctx.commits == ["Ellipse"])
    }

    @Test func measurementLabelShowsWhileDrawing() {
        let ctx = empty()
        let g = Gesture(.rectangle, ctx)
        g.drag(CGPoint(x: 100, y: 100), CGPoint(x: 220, y: 180), release: false)
        let labels = g.tool.overlay(ctx).compactMap { if case .label(let s, _) = $0 { s } else { nil } }
        #expect(labels.contains("W: 120 pt  H: 80 pt"))
    }

    @Test func drawingSnapsToNearbyAnchors() {
        let (doc, _) = Fixture.rects([CGRect(x: 100, y: 100, width: 100, height: 100)])
        let ctx = MockToolContext(document: doc)
        Gesture(.rectangle, ctx).drag(CGPoint(x: 203, y: 197), CGPoint(x: 300, y: 300))
        #expect(approx(ctx.document.layers[0].children[1].geometryBounds.origin, CGPoint(x: 200, y: 200)))
    }
}
