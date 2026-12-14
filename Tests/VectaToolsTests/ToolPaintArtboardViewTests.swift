import Testing
import VectaCore
@testable import VectaTools

@MainActor @Suite struct ToolShapeBuilderTests {
    /// Two overlapping squares: left (red) behind right (blue), both selected.
    func overlap() -> (MockToolContext, NodeID, NodeID) {
        var doc = Document(size: CGSize(width: 800, height: 600))
        let a = Node.path(.rect(CGRect(x: 100, y: 100, width: 200, height: 200)), appearance: Appearance(fill: .solid(RGBAColor(hex: 0xFF0000))))
        let b = Node.path(.rect(CGRect(x: 200, y: 100, width: 200, height: 200)), appearance: Appearance(fill: .solid(RGBAColor(hex: 0x0000FF))))
        doc.layers[0].children = [a, b]
        let ctx = Fixture.context(doc)
        ctx.selection.set([a.id, b.id])
        return (ctx, a.id, b.id)
    }

    @Test func hoverHighlightsTheRegionUnderThePointer() {
        let (ctx, _, _) = overlap()
        let g = Gesture(.shapeBuilder, ctx)
        g.move(CGPoint(x: 250, y: 200))
        let highlighted = g.tool.overlay(ctx).compactMap { item -> VectorPath? in
            if case .path(let p, let s) = item, s.role == .preview { return p } else { return nil }
        }
        #expect(highlighted.count == 1)
        #expect(approx(highlighted[0].bounds, CGRect(x: 200, y: 100, width: 100, height: 200), 1e-3))
    }

    @Test func dragMergesRegionsWithTheFirstRegionsAppearance() {
        let (ctx, a, b) = overlap()
        Gesture(.shapeBuilder, ctx).drag(CGPoint(x: 150, y: 200), CGPoint(x: 250, y: 200))
        #expect(ctx.commits == ["Shape Builder"])
        // The left square was wholly used: it is gone; the right one keeps only what was not merged.
        #expect(!ctx.document.contains(a))
        #expect(approx(ctx.document.node(b)!.geometryBounds, CGRect(x: 300, y: 100, width: 100, height: 200), 1e-3))
        let merged = ctx.document.layers[0].children.first { $0.id != b }!
        #expect(approx(merged.geometryBounds, CGRect(x: 100, y: 100, width: 200, height: 200), 1e-3))
        #expect(merged.appearance.fill?.paint == .solid(RGBAColor(hex: 0xFF0000)))
    }

    @Test func optionClickDeletesARegion() {
        let (ctx, a, b) = overlap()
        Gesture(.shapeBuilder, ctx).click(CGPoint(x: 250, y: 200), .option)
        #expect(ctx.commits == ["Shape Builder"])
        #expect(approx(ctx.document.node(a)!.geometryBounds, CGRect(x: 100, y: 100, width: 100, height: 200), 1e-3))
        #expect(approx(ctx.document.node(b)!.geometryBounds, CGRect(x: 300, y: 100, width: 100, height: 200), 1e-3))
        #expect(ctx.document.layers[0].children.count == 2)
    }

    @Test func clickingOutsideOrOnAWholeShapeChangesNothing() {
        var doc = Document(size: CGSize(width: 800, height: 600))
        let a = Node.path(.rect(CGRect(x: 100, y: 100, width: 50, height: 50)))
        doc.layers[0].children = [a]
        let ctx = Fixture.context(doc)
        ctx.selection.set([a.id])
        let g = Gesture(.shapeBuilder, ctx)
        g.click(CGPoint(x: 500, y: 500))
        g.click(CGPoint(x: 120, y: 120))
        #expect(ctx.commits.isEmpty)
    }
}

@MainActor @Suite struct ToolGradientTests {
    @Test func dragConvertsTheFillToAGradientAlongTheDrag() {
        let (doc, ids) = Fixture.rects([CGRect(x: 100, y: 100, width: 200, height: 100)])
        let ctx = Fixture.context(doc)
        ctx.selection.set([ids[0]])
        Gesture(.gradient, ctx).drag(CGPoint(x: 100, y: 150), CGPoint(x: 300, y: 152), .shift)
        guard let g = ctx.document.node(ids[0])?.appearance.fill?.paint.gradient else { Issue.record("no gradient"); return }
        #expect(g.start == CGPoint(x: 100, y: 150) && approx(g.end, CGPoint(x: 300, y: 150)))
        #expect(g.stops.map(\.color) == [.white, .black])
        #expect(ctx.commits == ["Gradient"])
    }

    @Test func annotatorMovesEndpointsAddsMovesAndDeletesStops() {
        var (doc, ids) = Fixture.rects([CGRect(x: 100, y: 100, width: 200, height: 100)])
        doc.layers[0].children[0].appearance.fill = Fill(.gradient(.blackToWhite(from: CGPoint(x: 100, y: 150), to: CGPoint(x: 300, y: 150))))
        let ctx = Fixture.context(doc)
        ctx.selection.set([ids[0]])
        let g = Gesture(.gradient, ctx)
        func gradient() -> Gradient { ctx.document.node(ids[0])!.appearance.fill!.paint.gradient! }

        g.drag(CGPoint(x: 300, y: 150), CGPoint(x: 300, y: 200))
        #expect(gradient().end == CGPoint(x: 300, y: 200))
        g.drag(CGPoint(x: 300, y: 200), CGPoint(x: 300, y: 150))
        g.click(CGPoint(x: 150, y: 150))
        #expect(gradient().stops.count == 3 && approx(gradient().stops[1].offset, 0.25, 1e-6))
        g.drag(CGPoint(x: 150, y: 150), CGPoint(x: 250, y: 150))
        #expect(approx(gradient().stops[1].offset, 0.75, 1e-6))
        g.drag(CGPoint(x: 250, y: 150), CGPoint(x: 250, y: 250))
        #expect(gradient().stops.count == 2)
        #expect(ctx.commits == ["Gradient", "Gradient", "Add Gradient Stop", "Move Gradient Stop", "Delete Gradient Stop"])
        let stops = g.tool.overlay(ctx).filter { if case .handles(_, .gradientStop, _) = $0 { true } else { false } }
        #expect(stops.count == 2)
    }
}

@MainActor @Suite struct ToolEyedropperTests {
    func sample() -> (MockToolContext, NodeID, NodeID) {
        var doc = Document(size: CGSize(width: 800, height: 600))
        let source = Node.path(.rect(CGRect(x: 100, y: 100, width: 100, height: 100)),
                               appearance: Appearance(fill: .solid(RGBAColor(hex: 0x00FF00)), stroke: Stroke(.solid(.black), width: 5)))
        let target = Node.path(.rect(CGRect(x: 300, y: 100, width: 100, height: 100)))
        doc.layers[0].children = [source, target]
        let ctx = Fixture.context(doc)
        ctx.selection.set([target.id])
        return (ctx, source.id, target.id)
    }

    @Test func clickCopiesTheAppearanceToTheSelectionAndTheToolbar() {
        let (ctx, source, target) = sample()
        Gesture(.eyedropper, ctx).click(CGPoint(x: 150, y: 150))
        #expect(ctx.document.node(target)?.appearance == ctx.document.node(source)?.appearance)
        #expect(ctx.currentAppearance == ctx.document.node(source)?.appearance)
        #expect(ctx.commits == ["Eyedropper"])
    }

    @Test func shiftTakesOnlyTheFillColour() {
        let (ctx, _, target) = sample()
        Gesture(.eyedropper, ctx).click(CGPoint(x: 150, y: 150), .shift)
        let appearance = ctx.document.node(target)!.appearance
        #expect(appearance.fill?.paint == .solid(RGBAColor(hex: 0x00FF00)))
        #expect(appearance.stroke?.width == 1)
    }

    @Test func clickingWithNothingSelectedOnlyUpdatesTheToolbar() {
        let (ctx, source, _) = sample()
        ctx.selection.clear()
        Gesture(.eyedropper, ctx).click(CGPoint(x: 150, y: 150))
        #expect(ctx.commits.isEmpty)
        #expect(ctx.currentAppearance == ctx.document.node(source)?.appearance)
    }
}

@MainActor @Suite struct ToolArtboardTests {
    func sample() -> (MockToolContext, NodeID) {
        let (doc, ids) = Fixture.rects([CGRect(x: 100, y: 100, width: 100, height: 100)])
        return (Fixture.context(doc), ids[0])
    }

    @Test func dragOnThePasteboardCreatesAnArtboard() {
        let (ctx, _) = sample()
        let g = Gesture(.artboard, ctx)
        g.drag(CGPoint(x: 1100, y: 100), CGPoint(x: 1300, y: 250))
        #expect(ctx.document.artboards.count == 2)
        #expect(ctx.document.artboards[1].frame == CGRect(x: 1100, y: 100, width: 200, height: 150))
        #expect(ctx.document.artboards[1].name == "Artboard 2")
        #expect(ctx.commits == ["New Artboard"])
        let labels = g.tool.overlay(ctx).compactMap { if case .label(let s, _) = $0 { s } else { nil } }
        #expect(labels.contains("Artboard 1") && labels.contains("Artboard 2"))
    }

    @Test func dragMovesTheArtboardWithItsArtworkAndOptionDuplicates() {
        let (ctx, id) = sample()
        let g = Gesture(.artboard, ctx)
        g.drag(CGPoint(x: 500, y: 500), CGPoint(x: 600, y: 520), release: false)
        #expect(ctx.liveTransforms[id] == CGAffineTransform(translationX: 100, y: 20))
        g.tool.pointerUp(ctx.event(at: CGPoint(x: 600, y: 520)), ctx)
        #expect(ctx.document.artboards[0].frame.origin == CGPoint(x: 100, y: 20))
        #expect(ctx.document.node(id)?.geometryBounds.origin == CGPoint(x: 200, y: 120))
        #expect(ctx.commits == ["Move Artboard"])
        g.drag(CGPoint(x: 600, y: 520), CGPoint(x: 600, y: 1420), .option)
        #expect(ctx.document.artboards.count == 2 && ctx.document.artboards[1].frame.minY == 920)
        #expect(ctx.document.layers[0].children.count == 2)
        #expect(ctx.commits.last == "Duplicate Artboard")
    }

    @Test func handlesResizeAndDeleteRemovesAllButTheLast() {
        let (ctx, _) = sample()
        let g = Gesture(.artboard, ctx)
        g.drag(CGPoint(x: 1000, y: 800), CGPoint(x: 1200, y: 900))
        #expect(ctx.document.artboards[0].frame == CGRect(x: 0, y: 0, width: 1200, height: 900))
        #expect(ctx.commits == ["Resize Artboard"])
        #expect(g.key(.delete))
        #expect(ctx.document.artboards.count == 1 && ctx.messages.count == 1)
        g.drag(CGPoint(x: 1300, y: 0), CGPoint(x: 1400, y: 100))
        #expect(g.key(.delete))
        #expect(ctx.document.artboards.count == 1)
        #expect(ctx.commits == ["Resize Artboard", "New Artboard", "Delete Artboard"])
    }
}

@MainActor @Suite struct ToolViewTests {
    @Test func handPansWithoutHistory() {
        let ctx = Fixture.context(Document(size: CGSize(width: 800, height: 600)))
        let g = Gesture(.hand, ctx)
        let before = ctx.viewport.center
        g.tool.pointerDown(ToolEvent(location: .zero, viewLocation: CGPoint(x: 100, y: 100)), ctx)
        g.tool.pointerDragged(ToolEvent(location: .zero, viewLocation: CGPoint(x: 150, y: 80)), ctx)
        #expect(g.tool.cursor(ctx) == .closedHand)
        g.tool.pointerUp(ToolEvent(location: .zero, viewLocation: CGPoint(x: 150, y: 80)), ctx)
        #expect(ctx.viewport.center == CGPoint(x: before.x - 50, y: before.y + 20))
        #expect(ctx.commits.isEmpty)
    }

    @Test func zoomClickInOptionOutAndMarquee() {
        let ctx = Fixture.context(Document(size: CGSize(width: 800, height: 600)))
        let g = Gesture(.zoom, ctx)
        let p = CGPoint(x: 300, y: 200)
        g.click(p)
        #expect(ctx.viewport.zoom == 1.5)
        #expect(approx(ctx.viewport.documentToView(p, viewSize: ctx.viewSize), CGPoint(x: 300, y: 200), 1e-6))
        g.click(p, .option)
        #expect(ctx.viewport.zoom == 1)
        g.drag(CGPoint(x: 100, y: 100), CGPoint(x: 200, y: 180))
        #expect(approx(ctx.viewport.zoom, 10, 1e-9)) // 100 x 80 pt into a 1000 x 800 pt view
        #expect(approx(ctx.viewport.center, CGPoint(x: 150, y: 140)))
        #expect(ctx.commits.isEmpty)
    }
}

@MainActor @Suite struct ToolRegistryTests {
    @Test func everyToolIsAvailable() {
        for id in ToolID.allCases {
            #expect(ToolRegistry.isAvailable(id), "\(id) is not built")
            #expect(ToolRegistry.make(id).id == id)
        }
    }
}
