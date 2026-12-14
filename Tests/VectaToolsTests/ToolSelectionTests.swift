import Testing
import VectaCore
@testable import VectaTools

@MainActor @Suite struct ToolSelectionTests {
    let frames = [CGRect(x: 100, y: 100, width: 100, height: 100), CGRect(x: 300, y: 100, width: 100, height: 100)]

    @Test func clickShiftClickAndEmptyClick() {
        let (doc, ids) = Fixture.rects(frames)
        let ctx = Fixture.context(doc)
        let g = Gesture(.selection, ctx)
        g.click(CGPoint(x: 150, y: 150))
        #expect(ctx.selection.nodes == [ids[0]])
        g.click(CGPoint(x: 350, y: 150), .shift)
        #expect(ctx.selection.nodes == [ids[0], ids[1]])
        g.click(CGPoint(x: 150, y: 150), .shift)
        #expect(ctx.selection.nodes == [ids[1]])
        g.click(CGPoint(x: 600, y: 600))
        #expect(ctx.selection.isEmpty)
        #expect(ctx.commits.isEmpty)
    }

    @Test func marqueeSelectsTouchedObjectsAndShiftToggles() {
        let (doc, ids) = Fixture.rects(frames)
        let ctx = Fixture.context(doc)
        let g = Gesture(.selection, ctx)
        g.drag(CGPoint(x: 50, y: 50), CGPoint(x: 120, y: 120))
        #expect(ctx.selection.nodes == [ids[0]])
        g.drag(CGPoint(x: 50, y: 50), CGPoint(x: 450, y: 250), .shift)
        #expect(ctx.selection.nodes == [ids[1]])
        #expect(ctx.commits.isEmpty)
    }

    @Test func dragMovesWithLiveTransformAndBakesOnRelease() {
        let (doc, ids) = Fixture.rects(frames)
        let ctx = Fixture.context(doc)
        let g = Gesture(.selection, ctx)
        g.drag(CGPoint(x: 150, y: 150), CGPoint(x: 180, y: 170), release: false)
        #expect(ctx.liveTransforms[ids[0]] == CGAffineTransform(translationX: 30, y: 20))
        #expect(ctx.document.node(ids[0])?.geometryBounds.minX == 100) // geometry untouched while dragging
        g.tool.pointerUp(ctx.event(at: CGPoint(x: 180, y: 170)), ctx)
        #expect(ctx.liveTransforms.isEmpty)
        #expect(approx(ctx.document.node(ids[0])!.geometryBounds, CGRect(x: 130, y: 120, width: 100, height: 100)))
        #expect(ctx.commits == ["Move"])
        // The live shape follows the move.
        if case .rectangle(let frame, _, _) = ctx.document.node(ids[0])?.pathContent?.liveShape {
            #expect(approx(frame, CGRect(x: 130, y: 120, width: 100, height: 100)))
        } else { Issue.record("live shape lost") }
    }

    @Test func shiftConstrainsMoveToFortyFiveDegrees() {
        let (doc, ids) = Fixture.rects(frames)
        let ctx = Fixture.context(doc)
        Gesture(.selection, ctx).drag(CGPoint(x: 150, y: 150), CGPoint(x: 200, y: 153), .shift)
        #expect(approx(ctx.document.node(ids[0])!.geometryBounds.origin, CGPoint(x: 150, y: 100)))
    }

    @Test func optionDragLeavesTheOriginalAndMovesACopy() {
        let (doc, ids) = Fixture.rects(frames)
        let ctx = Fixture.context(doc)
        Gesture(.selection, ctx).drag(CGPoint(x: 150, y: 150), CGPoint(x: 150, y: 450), .option)
        #expect(ctx.document.layers[0].children.count == 3)
        #expect(ctx.document.node(ids[0])?.geometryBounds.minY == 100)
        let copy = ctx.selection.nodes[0]
        #expect(copy != ids[0])
        #expect(approx(ctx.document.node(copy)!.geometryBounds.minY, 400))
        #expect(ctx.commits == ["Duplicate"])
    }

    @Test func clickWithoutMovingCommitsNothingAndEscapeReverts() {
        let (doc, ids) = Fixture.rects(frames)
        let ctx = Fixture.context(doc)
        let g = Gesture(.selection, ctx)
        g.click(CGPoint(x: 150, y: 150))
        #expect(ctx.commits.isEmpty)
        g.drag(CGPoint(x: 150, y: 150), CGPoint(x: 250, y: 150), .option, release: false)
        #expect(ctx.document.layers[0].children.count == 3)
        #expect(g.key(.escape))
        #expect(ctx.document.layers[0].children.count == 2)
        #expect(ctx.liveTransforms.isEmpty)
        #expect(ctx.selection.nodes == [ids[0]])
        #expect(ctx.commits.isEmpty)
    }

    @Test func boundingBoxHandleScalesAndOptionScalesFromCentre() {
        let (doc, ids) = Fixture.rects(frames)
        let ctx = Fixture.context(doc)
        let g = Gesture(.selection, ctx)
        g.click(CGPoint(x: 150, y: 150))
        g.drag(CGPoint(x: 200, y: 200), CGPoint(x: 300, y: 250)) // bottom-right handle
        #expect(approx(ctx.document.node(ids[0])!.geometryBounds, CGRect(x: 100, y: 100, width: 200, height: 150)))
        #expect(ctx.commits == ["Scale"])
        g.drag(CGPoint(x: 300, y: 250), CGPoint(x: 400, y: 250), .shift) // proportional
        #expect(approx(ctx.document.node(ids[0])!.geometryBounds, CGRect(x: 100, y: 100, width: 300, height: 225)))
        g.drag(CGPoint(x: 400, y: 212.5), CGPoint(x: 450, y: 212.5), .option) // right edge from centre
        #expect(approx(ctx.document.node(ids[0])!.geometryBounds, CGRect(x: 50, y: 100, width: 400, height: 225)))
    }

    @Test func rotateJustOutsideTheCornerWithShiftSteps() {
        let (doc, ids) = Fixture.rects(frames)
        let ctx = Fixture.context(doc)
        let g = Gesture(.selection, ctx)
        g.click(CGPoint(x: 150, y: 150))
        // Start just outside the bottom-right corner and swing round the centre (150, 150).
        g.drag(CGPoint(x: 210, y: 210), CGPoint(x: 90, y: 212), .shift)
        #expect(ctx.commits == ["Rotate"])
        let path = ctx.document.node(ids[0])!.path!
        // A 90 degree turn maps the square onto itself.
        #expect(approx(path.bounds, CGRect(x: 100, y: 100, width: 100, height: 100), 1e-6))
        #expect(approx(path.subpaths[0].anchors[0].point, CGPoint(x: 200, y: 100), 1e-6))
    }

    @Test func arrowKeysNudgeAndOptionDuplicates() {
        let (doc, ids) = Fixture.rects(frames)
        let ctx = Fixture.context(doc)
        ctx.options.keyboardIncrement = 2
        let g = Gesture(.selection, ctx)
        g.click(CGPoint(x: 150, y: 150))
        #expect(g.key(.right))
        #expect(g.key(.down, .shift))
        #expect(approx(ctx.document.node(ids[0])!.geometryBounds.origin, CGPoint(x: 102, y: 120)))
        #expect(g.key(.left, .option))
        #expect(ctx.document.layers[0].children.count == 3)
        #expect(ctx.commits == ["Move", "Move", "Duplicate"])
    }

    @Test func doubleClickGroupEntersIsolationAndEscapeLeaves() {
        var (doc, ids) = Fixture.rects(frames)
        let group = Node.group(doc.layers[0].children)
        doc.layers[0].children = [group]
        let ctx = Fixture.context(doc)
        let g = Gesture(.selection, ctx)
        g.click(CGPoint(x: 150, y: 150))
        #expect(ctx.selection.nodes == [group.id])
        g.click(CGPoint(x: 150, y: 150), count: 2)
        #expect(ctx.isolatedGroup == group.id)
        #expect(ctx.selection.nodes == [ids[0]])
        g.click(CGPoint(x: 350, y: 150))
        #expect(ctx.selection.nodes == [ids[1]])
        #expect(g.key(.escape))
        #expect(ctx.isolatedGroup == nil)
        #expect(ctx.selection.nodes == [group.id])
    }

    @Test func doubleClickTextBeginsEditing() {
        var doc = Document(size: CGSize(width: 800, height: 600))
        let text = Node(content: .text(TextContent("Hello", style: CharacterStyle(size: 40), at: CGPoint(x: 100, y: 200))),
                        appearance: Appearance(fill: .solid(.black)))
        doc.layers[0].children = [text]
        let ctx = Fixture.context(doc)
        Gesture(.selection, ctx).click(CGPoint(x: 101, y: 190), count: 2)
        #expect(ctx.textEditingRequests.count == 1)
        #expect(ctx.textEditingRequests.first?.0 == text.id)
        #expect(ctx.textEditingRequests.first?.1 == 0)
    }

    @Test func commandClickSelectsBehindAndLockedHiddenAreNeverPicked() {
        var (doc, ids) = Fixture.rects([CGRect(x: 100, y: 100, width: 100, height: 100),
                                        CGRect(x: 120, y: 120, width: 100, height: 100),
                                        CGRect(x: 140, y: 140, width: 100, height: 100)])
        doc.layers[0].children[2].isLocked = true
        let ctx = Fixture.context(doc)
        let g = Gesture(.selection, ctx)
        g.click(CGPoint(x: 150, y: 150))
        #expect(ctx.selection.nodes == [ids[1]])
        g.click(CGPoint(x: 150, y: 150), .command)
        #expect(ctx.selection.nodes == [ids[0]])
        g.click(CGPoint(x: 150, y: 150), .command)
        #expect(ctx.selection.nodes == [ids[1]])
        ctx.document.updateNode(ids[1]) { $0.isVisible = false }
        g.click(CGPoint(x: 150, y: 150))
        #expect(ctx.selection.nodes == [ids[0]])
        var hiddenLayer = ctx.document
        hiddenLayer.layers[0].isVisible = false
        ctx.document = hiddenLayer
        g.click(CGPoint(x: 150, y: 150))
        #expect(ctx.selection.isEmpty)
    }

    @Test func hoverHighlightsTheObjectUnderThePointer() {
        let (doc, ids) = Fixture.rects(frames)
        let ctx = Fixture.context(doc)
        let g = Gesture(.selection, ctx)
        g.move(CGPoint(x: 350, y: 150))
        let items = g.tool.overlay(ctx)
        let hasHover = items.contains { if case .path(let p, let s) = $0 { return s.width == 2 && p == ctx.document.node(ids[1])!.path! } else { return false } }
        #expect(hasHover)
        g.click(CGPoint(x: 150, y: 150))
        g.move(CGPoint(x: 200, y: 200))
        #expect(g.tool.cursor(ctx) == .resizeDiagonalDown)
        g.move(CGPoint(x: 212, y: 88))
        #expect(g.tool.cursor(ctx) == .rotate)
    }

    @Test func snappingAlignsMovedEdgesWithNeighbours() {
        let (doc, ids) = Fixture.rects(frames)
        let ctx = MockToolContext(document: doc)
        // Drag the first square so its right edge lands 3 pt short of the second square's left edge.
        Gesture(.selection, ctx).drag(CGPoint(x: 150, y: 150), CGPoint(x: 247, y: 162))
        #expect(approx(ctx.document.node(ids[0])!.geometryBounds.maxX, 300))
    }
}
