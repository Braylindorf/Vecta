import Testing
import VectaCore
@testable import VectaTools

/// Tool gaps closed in the second round: options dialogs on a click, Pen joins into compound paths, Paintbrush
/// extends selected strokes.
@MainActor @Suite struct ToolGapsRoundTwoTests {
    @Test func clickWithAShapeToolAsksForOptionsAndFallsBackToTheDefault() {
        let ctx = Fixture.context(Document(size: CGSize(width: 800, height: 600)))
        let g = Gesture(.ellipse, ctx)
        g.click(CGPoint(x: 100, y: 100))
        #expect(ctx.optionRequests.map(\.tool) == [.ellipse])
        #expect(ctx.optionRequests.first?.point == CGPoint(x: 100, y: 100))
        // No dialog: today's default-sized shape.
        #expect(ctx.document.layers[0].children.count == 1)
        #expect(ctx.commits == ["Ellipse"])
        // A dialog took the click: the tool leaves the document alone.
        ctx.showsOptionDialogs = true
        g.click(CGPoint(x: 300, y: 100))
        #expect(ctx.document.layers[0].children.count == 1)
        #expect(ctx.commits == ["Ellipse"])
    }

    @Test func clickWithATransformToolSetsThePivotAndAsksForOptions() {
        let (doc, ids) = Fixture.rects([CGRect(x: 100, y: 100, width: 100, height: 100)])
        let ctx = Fixture.context(doc)
        ctx.selection.set(ids)
        let g = Gesture(.rotate, ctx)
        g.click(CGPoint(x: 400, y: 300))
        #expect(ctx.optionRequests.map(\.tool) == [.rotate])
        #expect((g.tool as? TransformTool)?.pivot(ctx) == CGPoint(x: 400, y: 300))
        #expect(ctx.commits.isEmpty)
    }

    @Test func penJoinsIntoAContourOfACompoundPath() throws {
        var doc = Document(size: CGSize(width: 800, height: 600))
        let compound = Node.path(VectorPath(subpaths: [
            Subpath(anchors: [Anchor(CGPoint(x: 300, y: 300)), Anchor(CGPoint(x: 400, y: 300))]),
            Subpath(anchors: [Anchor(CGPoint(x: 300, y: 400)), Anchor(CGPoint(x: 400, y: 400)), Anchor(CGPoint(x: 350, y: 450))], isClosed: true),
        ]))
        doc.layers[0].children = [compound]
        let ctx = Fixture.context(doc)
        let g = Gesture(.pen, ctx)
        g.click(CGPoint(x: 100, y: 300))
        g.click(CGPoint(x: 300, y: 301))
        #expect(!g.tool.hasPendingEdit)
        #expect(ctx.commits == ["Pen"])
        #expect(ctx.document.layers[0].children.map(\.id) == [compound.id])
        let path = try #require(ctx.document.node(compound.id)?.path)
        #expect(path.subpaths.count == 2)
        #expect(path.subpaths[0].anchors.map(\.point) == [CGPoint(x: 100, y: 300), CGPoint(x: 300, y: 300), CGPoint(x: 400, y: 300)])
        #expect(path.subpaths[1].isClosed)
    }

    @Test func paintbrushExtendsASelectedStrokeAndContinuesItsProfile() throws {
        let ctx = Fixture.context(Document(size: CGSize(width: 800, height: 600)))
        ctx.options.brushWidth = 6
        let g = Gesture(.brush, ctx)
        g.tool.pointerDown(ToolEvent(location: CGPoint(x: 100, y: 100), pressure: 0.2), ctx)
        for i in 1...40 { g.tool.pointerDragged(ToolEvent(location: CGPoint(x: 100 + Double(i) * 5, y: 100), pressure: 0.2 + 0.02 * Double(i)), ctx) }
        g.tool.pointerUp(ToolEvent(location: CGPoint(x: 300, y: 100)), ctx)
        let node = try #require(ctx.document.layers[0].children.first)
        let before = node.appearance.strokes[0].widthProfile
        #expect(!before.isEmpty)
        ctx.selection.set([node.id])
        g.tool.pointerDown(ToolEvent(location: CGPoint(x: 302, y: 101), pressure: 1), ctx)
        for i in 1...40 { g.tool.pointerDragged(ToolEvent(location: CGPoint(x: 300 + Double(i) * 5, y: 100), pressure: 1), ctx) }
        g.tool.pointerUp(ToolEvent(location: CGPoint(x: 500, y: 100)), ctx)
        #expect(ctx.commits == ["Paintbrush", "Paintbrush"])
        #expect(ctx.document.layers[0].children.count == 1)
        let extended = try #require(ctx.document.node(node.id))
        let sub = try #require(extended.path?.subpaths.first)
        #expect(sub.anchors.first?.point == CGPoint(x: 100, y: 100) && sub.anchors.last?.point == CGPoint(x: 500, y: 100))
        let profile = extended.appearance.strokes[0].widthProfile
        // The old stretch's thin start stays at the start; the new stretch is full width.
        #expect(abs(profile.first!.left - before.first!.left) < 1e-9)
        #expect(abs(profile.last!.left - 1) < 0.05)
        #expect(profile.allSatisfy { (0...1).contains($0.position) })
        #expect(zip(profile, profile.dropFirst()).allSatisfy { $0.position <= $1.position })
    }

    @Test func optionDragOnACornerWidgetSetsJustThatCorner() throws {
        let (doc, ids) = Fixture.rects([CGRect(x: 100, y: 100, width: 200, height: 200)])
        let ctx = Fixture.context(doc)
        ctx.selection.set(ids)
        let g = Gesture(.directSelection, ctx)
        // All four corners to 20 pt, then the top-right one alone to 40 pt.
        g.drag(CGPoint(x: 116, y: 116), CGPoint(x: 120, y: 120))
        g.drag(CGPoint(x: 280, y: 120), CGPoint(x: 260, y: 140), .option)
        guard case .rectangle(_, let radii, _)? = ctx.document.node(ids[0])?.pathContent?.liveShape else {
            Issue.record("shape no longer live"); return
        }
        #expect(radii == [20, 40, 20, 20])
        #expect(ctx.commits == ["Corner Radius", "Corner Radius"])
    }
}
