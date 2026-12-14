import Testing
import VectaCore
@testable import VectaTools

@MainActor @Suite struct ToolFreehandTests {
    func empty() -> MockToolContext { Fixture.context(Document(size: CGSize(width: 1000, height: 800))) }

    func wiggle(_ amplitude: Double) -> [CGPoint] {
        (0...100).map { i in CGPoint(x: 100 + Double(i) * 2, y: 300 + (i.isMultiple(of: 10) ? amplitude : 0) * (i.isMultiple(of: 20) ? 1 : -1)) }
    }

    @Test func pencilFitsAPathAndFidelityScalesWithZoom() {
        let ctx = empty()
        let g = Gesture(.pencil, ctx)
        g.stroke(wiggle(1))
        #expect(ctx.commits == ["Pencil"])
        let coarse = ctx.document.layers[0].children[0].path!.anchorCount
        ctx.viewport.zoom = 4
        g.stroke(wiggle(1).map { $0 + CGPoint(x: 0, y: 100) })
        let fine = ctx.document.layers[0].children[1].path!.anchorCount
        // At 100% the 1 pt wiggle is inside the 2.5 pt fidelity and mostly smooths away; at 400% it is kept.
        #expect(coarse <= 6)
        #expect(fine > coarse * 3)
        #expect(ctx.document.layers[0].children[0].appearance == ctx.currentAppearance)
    }

    @Test func pencilClosesWhenEndingNearTheStart() {
        let ctx = empty()
        let loop = (0...60).map { i -> CGPoint in
            let a = Double(i) / 60 * 2 * .pi * 0.99
            return CGPoint(x: 300 + cos(a) * 100, y: 300 + sin(a) * 100)
        }
        Gesture(.pencil, ctx).stroke(loop)
        #expect(ctx.document.layers[0].children[0].path!.subpaths[0].isClosed)
    }

    @Test func optionDrawsAStraightSegment() {
        let ctx = empty()
        let g = Gesture(.pencil, ctx)
        g.tool.pointerDown(ctx.event(at: CGPoint(x: 100, y: 100)), ctx)
        for i in 1...20 { g.tool.pointerDragged(ctx.event(at: CGPoint(x: 100 + Double(i) * 5, y: 100 + sin(Double(i)) * 10)), ctx) }
        g.tool.pointerDragged(ctx.event(at: CGPoint(x: 300, y: 300), modifiers: .option), ctx)
        g.tool.pointerDragged(ctx.event(at: CGPoint(x: 400, y: 400), modifiers: .option), ctx)
        g.tool.pointerUp(ctx.event(at: CGPoint(x: 400, y: 400), modifiers: .option), ctx)
        let anchors = ctx.document.layers[0].children[0].path!.subpaths[0].anchors
        #expect(anchors.last?.point == CGPoint(x: 400, y: 400))
        #expect(!anchors.last!.hasHandleIn)
    }

    @Test func pencilExtendsASelectedOpenPathFromItsEndpoint() {
        var doc = Document(size: CGSize(width: 800, height: 600))
        let line = Node.path(.line(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 200, y: 100)))
        doc.layers[0].children = [line]
        let ctx = Fixture.context(doc)
        ctx.selection.set([line.id])
        Gesture(.pencil, ctx).stroke([CGPoint(x: 202, y: 101), CGPoint(x: 250, y: 100), CGPoint(x: 300, y: 100)])
        #expect(ctx.document.layers[0].children.count == 1)
        let sub = ctx.document.node(line.id)!.path!.subpaths[0]
        #expect(sub.anchors.first?.point == CGPoint(x: 100, y: 100) && sub.anchors.last?.point == CGPoint(x: 300, y: 100))
        #expect(sub.anchors.count == 3)
        #expect(ctx.commits == ["Pencil"])
    }

    @Test func brushProfileFollowsPressure() {
        let ctx = empty()
        ctx.options.brushWidth = 8
        let g = Gesture(.brush, ctx)
        g.tool.pointerDown(ToolEvent(location: CGPoint(x: 100, y: 100), pressure: 0.2), ctx)
        for i in 1...40 {
            let pressure = 0.2 + 0.8 * Double(i) / 40
            g.tool.pointerDragged(ToolEvent(location: CGPoint(x: 100 + Double(i) * 5, y: 100), pressure: pressure), ctx)
        }
        g.tool.pointerUp(ToolEvent(location: CGPoint(x: 300, y: 100)), ctx)
        let node = ctx.document.layers[0].children[0]
        let stroke = node.appearance.strokes[0]
        #expect(node.appearance.fills.isEmpty && stroke.width == 8 && stroke.cap == .round)
        #expect(stroke.widthProfile.count == BrushTool.maxStops)
        #expect(stroke.widthProfile.first!.left < stroke.widthProfile.last!.left)
        #expect(stroke.widthProfile.first?.position == 0 && stroke.widthProfile.last?.position == 1)
        #expect(ctx.commits == ["Paintbrush"])
    }

    @Test func brushProfileThinsWithSpeedAndIsUniformWithoutTiming() {
        // Accelerating: equal spacing, shrinking time steps.
        var t = 0.0
        var times: [Double] = [0]
        for i in 1...30 { t += 0.05 / Double(i); times.append(t) }
        let points = (0...30).map { CGPoint(x: Double($0) * 4, y: 0) }
        let profile = BrushTool.profile(points: points, pressures: Array(repeating: 1, count: 31), times: times)
        #expect(!profile.isEmpty)
        #expect(profile.first!.left > profile.last!.left)
        #expect(BrushTool.profile(points: points, pressures: Array(repeating: 1, count: 31), times: Array(repeating: 0, count: 31)).isEmpty)
    }
}

@MainActor @Suite struct ToolCuttingTests {
    @Test func eraserSplitsAFilledShapeAndCutsAnOpenPath() {
        var (doc, ids) = Fixture.rects([CGRect(x: 100, y: 100, width: 200, height: 100)])
        let line = Node.path(.line(from: CGPoint(x: 100, y: 400), to: CGPoint(x: 300, y: 400)), appearance: Appearance(fill: nil, stroke: Stroke(.solid(.black))))
        doc.layers[0].children.append(line)
        let ctx = Fixture.context(doc)
        ctx.options.eraserWidth = 20
        Gesture(.eraser, ctx).stroke((0...50).map { CGPoint(x: 200, y: 50 + Double($0) * 8) })
        #expect(ctx.commits == ["Eraser"])
        let rect = ctx.document.node(ids[0])!
        #expect(rect.pathContent?.liveShape == nil)
        #expect(!rect.path!.contains(CGPoint(x: 200, y: 150)))
        #expect(rect.path!.contains(CGPoint(x: 150, y: 150)) && rect.path!.contains(CGPoint(x: 250, y: 150)))
        // The open line became two objects with a gap of the eraser's width.
        #expect(ctx.document.layers[0].children.count == 3)
        let pieces = ctx.document.layers[0].children.dropFirst().compactMap(\.path)
        #expect(pieces.allSatisfy { $0.subpaths.count == 1 && !$0.subpaths[0].isClosed })
        let ends = pieces.flatMap { [$0.subpaths[0].anchors.first!.point.x, $0.subpaths[0].anchors.last!.point.x] }.sorted()
        #expect(approx(ends[1], 190, 0.05) && approx(ends[2], 210, 0.05))
    }

    @Test func eraserOnlyTouchesTheSelectionAndMissesCommitNothing() {
        let (doc, ids) = Fixture.rects([CGRect(x: 100, y: 100, width: 100, height: 100), CGRect(x: 250, y: 100, width: 100, height: 100)])
        let ctx = Fixture.context(doc)
        ctx.selection.set([ids[1]])
        Gesture(.eraser, ctx).stroke([CGPoint(x: 50, y: 150), CGPoint(x: 400, y: 150)])
        #expect(ctx.document.node(ids[0])?.path == doc.node(ids[0])?.path)
        #expect(ctx.document.node(ids[1])?.path != doc.node(ids[1])?.path)
        Gesture(.eraser, ctx).click(CGPoint(x: 700, y: 700))
        #expect(ctx.commits == ["Eraser"])
    }

    @Test func scissorsOpensAClosedPathAndSplitsAnOpenOne() {
        var (doc, ids) = Fixture.rects([CGRect(x: 100, y: 100, width: 100, height: 100)])
        let line = Node.path(.line(from: CGPoint(x: 100, y: 400), to: CGPoint(x: 300, y: 400)))
        doc.layers[0].children.append(line)
        let ctx = Fixture.context(doc)
        let g = Gesture(.scissors, ctx)
        g.click(CGPoint(x: 150, y: 101))
        let sub = ctx.document.node(ids[0])!.path!.subpaths[0]
        #expect(!sub.isClosed && approx(sub.anchors.first!.point, CGPoint(x: 150, y: 100)) && approx(sub.anchors.last!.point, CGPoint(x: 150, y: 100)))
        g.click(CGPoint(x: 200, y: 400))
        #expect(ctx.document.layers[0].children.count == 3)
        #expect(ctx.selection.count == 2)
        g.click(CGPoint(x: 600, y: 600))
        #expect(ctx.commits == ["Cut Path", "Cut Path"])
    }

    @Test func knifeSlicesClosedShapesItCrosses() {
        let (doc, ids) = Fixture.rects([CGRect(x: 100, y: 100, width: 200, height: 100)])
        let ctx = Fixture.context(doc)
        let g = Gesture(.knife, ctx)
        g.stroke([CGPoint(x: 200, y: 50), CGPoint(x: 190, y: 150), CGPoint(x: 200, y: 250)])
        #expect(ctx.commits == ["Knife"])
        #expect(ctx.document.layers[0].children.count == 2)
        let bounds = ctx.document.layers[0].children.map(\.geometryBounds).sorted { $0.minX < $1.minX }
        #expect(approx(bounds[0].minX, 100, 0.01) && bounds[0].maxX < 201 && approx(bounds[1].maxX, 300, 0.01) && bounds[1].minX > 189)
        #expect(ctx.document.node(ids[0])?.appearance == doc.node(ids[0])?.appearance)
        // A line that does not cross the shape cuts nothing.
        g.stroke([CGPoint(x: 150, y: 50), CGPoint(x: 150, y: 150)])
        #expect(ctx.commits == ["Knife"])
    }

    @Test func optionKnifeCutsStraight() {
        let (doc, _) = Fixture.rects([CGRect(x: 100, y: 100, width: 200, height: 100)])
        let ctx = Fixture.context(doc)
        Gesture(.knife, ctx).drag(CGPoint(x: 50, y: 150), CGPoint(x: 350, y: 152), [.option, .shift])
        let bounds = ctx.document.layers[0].children.map(\.geometryBounds).sorted { $0.minY < $1.minY }
        #expect(bounds.count == 2 && approx(bounds[0].maxY, 150, 0.02) && approx(bounds[1].minY, 150, 0.02))
    }
}
