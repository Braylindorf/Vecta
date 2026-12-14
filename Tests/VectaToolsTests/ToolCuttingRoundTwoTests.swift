import Testing
import VectaCore
@testable import VectaTools

/// Knife and Eraser through the boolean engine's `sliced(by:)` and `erased(along:width:)`.
@MainActor @Suite struct ToolCuttingRoundTwoTests {
    @Test func knifeCutsWithoutASeam() throws {
        let (doc, _) = Fixture.rects([CGRect(x: 100, y: 100, width: 200, height: 100)])
        let ctx = Fixture.context(doc)
        Gesture(.knife, ctx).stroke([CGPoint(x: 200, y: 50), CGPoint(x: 200, y: 250)])
        let pieces = ctx.document.layers[0].children.compactMap(\.path).sorted { $0.bounds.minX < $1.bounds.minX }
        #expect(pieces.count == 2)
        // The two halves meet exactly on the blade: nothing of the shape is lost to the cut.
        #expect(pieces[0].bounds.maxX == 200 && pieces[1].bounds.minX == 200)
        #expect(abs(abs(pieces[0].area) + abs(pieces[1].area) - 20000) < 1e-6)
    }

    @Test func eraserErasesLiveAndCommitsOnRelease() throws {
        let (doc, ids) = Fixture.rects([CGRect(x: 100, y: 100, width: 200, height: 100)])
        let ctx = Fixture.context(doc)
        ctx.options.eraserWidth = 20
        let tool = ToolRegistry.make(.eraser)
        tool.pointerDown(ctx.event(at: CGPoint(x: 200, y: 50)), ctx)
        for y in stride(from: 60.0, through: 250, by: 10) { tool.pointerDragged(ctx.event(at: CGPoint(x: 200, y: y)), ctx) }
        // Mid-drag the shape is already split, and nothing is committed yet.
        let live = try #require(ctx.document.node(ids[0])?.path)
        #expect(!live.contains(CGPoint(x: 200, y: 150)) && live.contains(CGPoint(x: 150, y: 150)))
        #expect(ctx.commits.isEmpty)
        tool.pointerUp(ctx.event(at: CGPoint(x: 200, y: 250)), ctx)
        #expect(ctx.commits == ["Eraser"])
        let erased = try #require(ctx.document.node(ids[0])?.path)
        #expect(abs(abs(erased.area) - (20000 - 20 * 100)) < 0.01)

        // Escape mid-drag puts everything back.
        tool.pointerDown(ctx.event(at: CGPoint(x: 120, y: 50)), ctx)
        for y in stride(from: 60.0, through: 250, by: 10) { tool.pointerDragged(ctx.event(at: CGPoint(x: 120, y: y)), ctx) }
        #expect(ctx.document.node(ids[0])?.path != erased)
        #expect(tool.keyDown(.escape, modifiers: [], ctx))
        #expect(ctx.document.node(ids[0])?.path == erased)
        #expect(ctx.commits == ["Eraser"])
    }

    @Test func eraserLeavesTextAndSaysSo() {
        var doc = Document(size: CGSize(width: 800, height: 600))
        let text = Node(content: .text(TextContent("Erase me", style: CharacterStyle(size: 40), at: CGPoint(x: 100, y: 200))),
                        appearance: Appearance(fill: .solid(.black)))
        doc.layers[0].children = [text]
        let ctx = Fixture.context(doc)
        Gesture(.eraser, ctx).stroke([CGPoint(x: 90, y: 185), CGPoint(x: 300, y: 185)])
        #expect(ctx.document.node(text.id) == doc.node(text.id))
        #expect(ctx.commits.isEmpty)
        #expect(ctx.messages.count == 1)
    }
}
