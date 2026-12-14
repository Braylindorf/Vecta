import Testing
import VectaCore
@testable import VectaTools

@MainActor @Suite struct ToolTypeTests {
    @Test func clickMakesPointTypeAtTheBaselineAndBeginsEditing() {
        let ctx = Fixture.context(Document(size: CGSize(width: 800, height: 600)))
        ctx.currentCharacterStyle = CharacterStyle(fontName: "Helvetica", size: 24)
        Gesture(.type, ctx).click(CGPoint(x: 120, y: 200))
        let node = ctx.document.layers[0].children[0]
        guard let text = node.text else { Issue.record("not text"); return }
        #expect(text.frame == .point && text.transform == CGAffineTransform(translationX: 120, y: 200))
        #expect(text.runs.first?.style == ctx.currentCharacterStyle)
        #expect(node.appearance == Appearance(fill: .solid(.black)))
        #expect(ctx.textEditingRequests.count == 1 && ctx.textEditingRequests[0].0 == node.id && ctx.textEditingRequests[0].1 == 0)
        #expect(ctx.selection.nodes == [node.id])
        #expect(ctx.commits.isEmpty) // the editor's commit records creation and typing together
    }

    @Test func dragMakesAreaType() {
        let ctx = Fixture.context(Document(size: CGSize(width: 800, height: 600)))
        Gesture(.type, ctx).drag(CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 250))
        guard let text = ctx.document.layers[0].children.first?.text else { Issue.record("not text"); return }
        #expect(text.frame == .area(CGSize(width: 200, height: 150)))
        #expect(text.transform == CGAffineTransform(translationX: 100, y: 100))
    }

    @Test func clickOnExistingTextEditsAtTheCharacter() {
        var doc = Document(size: CGSize(width: 800, height: 600))
        let content = TextContent("Hello world", style: CharacterStyle(size: 40), at: CGPoint(x: 100, y: 200))
        let node = Node(content: .text(content), appearance: Appearance(fill: .solid(.black)))
        doc.layers[0].children = [Node.group([node])]
        let ctx = Fixture.context(doc)
        let layout = TextLayout.cached(for: content)
        let caret = layout.caret(at: 5)
        Gesture(.type, ctx).click(CGPoint(x: caret.top.x + 1, y: 190))
        #expect(ctx.document.layers[0].children.count == 1)
        #expect(ctx.textEditingRequests.first?.0 == node.id && ctx.textEditingRequests.first?.1 == 5)
    }
}

@MainActor @Suite struct ToolTransformTests {
    func sample() -> (MockToolContext, NodeID) {
        let (doc, ids) = Fixture.rects([CGRect(x: 100, y: 100, width: 100, height: 100)])
        let ctx = Fixture.context(doc)
        ctx.selection.set([ids[0]])
        return (ctx, ids[0])
    }

    @Test func rotateAboutTheSelectionCentreWithShiftSteps() {
        let (ctx, id) = sample()
        let g = Gesture(.rotate, ctx)
        g.drag(CGPoint(x: 250, y: 150), CGPoint(x: 152, y: 249), .shift, release: false)
        #expect(ctx.liveTransforms[id] != nil)
        g.tool.pointerUp(ctx.event(at: CGPoint(x: 152, y: 249), modifiers: .shift), ctx)
        #expect(approx(ctx.document.node(id)!.path!.subpaths[0].anchors[0].point, CGPoint(x: 200, y: 100)))
        #expect(ctx.commits == ["Rotate"])
    }

    @Test func clickSetsThePivot() {
        let (ctx, id) = sample()
        let g = Gesture(.scale, ctx)
        g.click(CGPoint(x: 100, y: 100))
        g.drag(CGPoint(x: 200, y: 200), CGPoint(x: 300, y: 250))
        #expect(approx(ctx.document.node(id)!.geometryBounds, CGRect(x: 100, y: 100, width: 200, height: 150)))
        #expect(ctx.commits == ["Scale"])
        let pivot = g.tool.overlay(ctx).contains { if case .handles(let p, .pivot, _) = $0 { return p == [CGPoint(x: 100, y: 100)] } else { return false } }
        #expect(pivot)
    }

    @Test func scaleShiftIsUniformAndScaleStrokesOption() {
        let (ctx, id) = sample()
        ctx.options.scaleStrokes = true
        let g = Gesture(.scale, ctx)
        g.drag(CGPoint(x: 200, y: 200), CGPoint(x: 250, y: 230), .shift)
        let b = ctx.document.node(id)!.geometryBounds
        #expect(approx(b.width, b.height) && b.width > 100)
        #expect(ctx.document.node(id)!.appearance.strokes[0].width > 1)
    }

    @Test func reflectAcrossTheDraggedAxisWithOptionCopy() {
        let (doc, ids) = Fixture.rects([CGRect(x: 100, y: 100, width: 50, height: 100)])
        let ctx = Fixture.context(doc)
        ctx.selection.set([ids[0]])
        let g = Gesture(.reflect, ctx)
        g.click(CGPoint(x: 200, y: 150))
        g.drag(CGPoint(x: 200, y: 50), CGPoint(x: 201, y: 40), [.option, .shift])
        #expect(ctx.document.layers[0].children.count == 2)
        let copy = ctx.selection.nodes[0]
        #expect(copy != ids[0])
        #expect(approx(ctx.document.node(copy)!.geometryBounds, CGRect(x: 250, y: 100, width: 50, height: 100)))
        #expect(approx(ctx.document.node(ids[0])!.geometryBounds, CGRect(x: 100, y: 100, width: 50, height: 100)))
        #expect(ctx.commits == ["Reflect"])
    }

    @Test func shearAlongTheDragDirection() {
        let (ctx, id) = sample()
        let g = Gesture(.shear, ctx)
        g.click(CGPoint(x: 150, y: 200))
        g.drag(CGPoint(x: 150, y: 100), CGPoint(x: 200, y: 100))
        let a = ctx.document.node(id)!.path!.subpaths[0].anchors
        #expect(approx(a[0].point, CGPoint(x: 150, y: 100)) && approx(a[3].point, CGPoint(x: 100, y: 200)))
        #expect(ctx.commits == ["Shear"])
    }

    @Test func escapeCancelsAndNothingSelectedDoesNothing() {
        let (ctx, id) = sample()
        let g = Gesture(.rotate, ctx)
        g.drag(CGPoint(x: 250, y: 150), CGPoint(x: 150, y: 250), release: false)
        #expect(g.key(.escape))
        #expect(ctx.liveTransforms.isEmpty && ctx.document.node(id)?.path == ctx.committedDocument.node(id)?.path)
        ctx.selection.clear()
        g.drag(CGPoint(x: 250, y: 150), CGPoint(x: 150, y: 250))
        #expect(ctx.commits.isEmpty)
    }
}
