import Testing
import VectaCore
@testable import VectaTools

@MainActor @Suite struct ToolDirectSelectionTests {
    let square = CGRect(x: 100, y: 100, width: 100, height: 100)

    @Test func dragAnAnchorMovesOnlyItAndClearsTheLiveShape() {
        let (doc, ids) = Fixture.rects([square])
        let ctx = Fixture.context(doc)
        let g = Gesture(.directSelection, ctx)
        g.drag(CGPoint(x: 200, y: 200), CGPoint(x: 230, y: 210))
        let path = ctx.document.node(ids[0])!.path!
        #expect(path.subpaths[0].anchors[2].point == CGPoint(x: 230, y: 210))
        #expect(path.subpaths[0].anchors[0].point == CGPoint(x: 100, y: 100))
        #expect(ctx.document.node(ids[0])?.pathContent?.liveShape == nil)
        #expect(ctx.selection.anchors[ids[0]] == [AnchorIndex(subpath: 0, anchor: 2)])
        #expect(ctx.commits == ["Move"])
    }

    @Test func marqueeSelectsAnchorsAndShiftAdds() {
        let (doc, ids) = Fixture.rects([square])
        let ctx = Fixture.context(doc)
        let g = Gesture(.directSelection, ctx)
        g.drag(CGPoint(x: 90, y: 90), CGPoint(x: 210, y: 110))
        #expect(ctx.selection.anchors[ids[0]] == [AnchorIndex(subpath: 0, anchor: 0), AnchorIndex(subpath: 0, anchor: 1)])
        g.drag(CGPoint(x: 212, y: 212), CGPoint(x: 190, y: 190), .shift)
        #expect(ctx.selection.anchors[ids[0]]?.count == 3)
        g.click(CGPoint(x: 100, y: 200), .shift)
        #expect(ctx.selection.anchors[ids[0]]?.count == 4)
        #expect(ctx.commits.isEmpty)
    }

    @Test func deleteRemovesSelectedAnchorsKeepingThePathConnected() {
        let (doc, ids) = Fixture.rects([square])
        let ctx = Fixture.context(doc)
        let g = Gesture(.directSelection, ctx)
        g.click(CGPoint(x: 200, y: 200))
        #expect(g.key(.delete))
        let path = ctx.document.node(ids[0])!.path!
        #expect(path.subpaths.count == 1 && path.subpaths[0].anchors.count == 3 && path.subpaths[0].isClosed)
        #expect(ctx.commits == ["Delete"])
    }

    @Test func clickingTheFillSelectsTheWholePathAndDragMovesItLive() {
        let (doc, ids) = Fixture.rects([square])
        let ctx = Fixture.context(doc)
        let g = Gesture(.directSelection, ctx)
        g.drag(CGPoint(x: 150, y: 150), CGPoint(x: 160, y: 150), release: false)
        #expect(ctx.selection.anchors[ids[0]]?.count == 4)
        #expect(ctx.liveTransforms[ids[0]] == CGAffineTransform(translationX: 10, y: 0))
        g.tool.pointerUp(ctx.event(at: CGPoint(x: 160, y: 150)), ctx)
        #expect(ctx.document.node(ids[0])?.geometryBounds.minX == 110)
        #expect(ctx.document.node(ids[0])?.pathContent?.liveShape != nil) // a whole move keeps the shape live
    }

    @Test func draggingACurveSegmentReshapesIt() {
        var doc = Document(size: CGSize(width: 800, height: 600))
        let curve = VectorPath(Subpath(anchors: [
            Anchor(point: CGPoint(x: 100, y: 300), handleIn: CGPoint(x: 100, y: 300), handleOut: CGPoint(x: 150, y: 250)),
            Anchor(point: CGPoint(x: 300, y: 300), handleIn: CGPoint(x: 250, y: 250), handleOut: CGPoint(x: 300, y: 300)),
        ]))
        let node = Node.path(curve, appearance: Appearance(fill: nil, stroke: Stroke(.solid(.black))))
        doc.layers[0].children = [node]
        let ctx = Fixture.context(doc)
        let mid = curve.subpaths[0].segment(at: 0).point(at: 0.5)
        Gesture(.directSelection, ctx).drag(mid, mid + CGPoint(x: 0, y: -40))
        let reshaped = ctx.document.node(node.id)!.path!.subpaths[0].segment(at: 0)
        #expect(approx(reshaped.point(at: 0.5), mid + CGPoint(x: 0, y: -40), 1e-6))
        #expect(reshaped.p0 == CGPoint(x: 100, y: 300) && reshaped.p3 == CGPoint(x: 300, y: 300))
        #expect(ctx.commits == ["Reshape"])
    }

    @Test func draggingAStraightSegmentMovesBothAnchors() {
        let (doc, ids) = Fixture.rects([square])
        let ctx = Fixture.context(doc)
        Gesture(.directSelection, ctx).drag(CGPoint(x: 150, y: 100), CGPoint(x: 150, y: 80))
        let a = ctx.document.node(ids[0])!.path!.subpaths[0].anchors
        #expect(a[0].point == CGPoint(x: 100, y: 80) && a[1].point == CGPoint(x: 200, y: 80) && a[2].point == CGPoint(x: 200, y: 200))
    }

    @Test func handleDragKeepsSmoothUnlessOptionBreaksIt() {
        var doc = Document(size: CGSize(width: 800, height: 600))
        let ellipse = Node.shape(.ellipse(frame: CGRect(x: 100, y: 100, width: 200, height: 200), rotation: 0))
        doc.layers[0].children = [ellipse]
        let ctx = Fixture.context(doc)
        let g = Gesture(.directSelection, ctx)
        g.click(CGPoint(x: 200, y: 100)) // top anchor
        let top = ctx.document.node(ellipse.id)!.path!.subpaths[0].anchors[0]
        g.drag(top.handleOut, top.handleOut + CGPoint(x: 0, y: -30))
        var moved = ctx.document.node(ellipse.id)!.path!.subpaths[0].anchors[0]
        let v1 = moved.handleOut - moved.point, v2 = moved.handleIn - moved.point
        #expect(abs(v1.x * v2.y - v1.y * v2.x) < 1e-6) // still collinear
        #expect(ctx.commits == ["Move Handle"])
        g.drag(moved.handleOut, moved.handleOut + CGPoint(x: 0, y: 40), .option)
        moved = ctx.document.node(ellipse.id)!.path!.subpaths[0].anchors[0]
        #expect(moved.kind == .corner)
        #expect(approx(moved.handleIn, ctx.committedDocument.node(ellipse.id)!.path!.subpaths[0].anchors[0].handleIn))
    }

    @Test func cornerWidgetChangesTheRadiusOfALiveRectangle() {
        let (doc, ids) = Fixture.rects([square])
        let ctx = Fixture.context(doc)
        ctx.selection.set([ids[0]])
        let g = Gesture(.directSelection, ctx)
        let widget = g.tool.overlay(ctx).compactMap { item -> [CGPoint]? in
            if case .handles(let pts, .widget, _) = item { return pts } else { return nil }
        }.first
        #expect(widget?.first == CGPoint(x: 116, y: 116))
        g.drag(CGPoint(x: 116, y: 116), CGPoint(x: 120, y: 120))
        guard case .rectangle(_, let radii, _)? = ctx.document.node(ids[0])?.pathContent?.liveShape else {
            Issue.record("shape no longer live"); return
        }
        #expect(radii == [20, 20, 20, 20])
        #expect(ctx.commits == ["Corner Radius"])
    }

    @Test func picksThroughGroupsAndEscapeRevertsADrag() {
        var (doc, ids) = Fixture.rects([square])
        doc.layers[0].children = [Node.group(doc.layers[0].children)]
        let ctx = Fixture.context(doc)
        let g = Gesture(.directSelection, ctx)
        g.drag(CGPoint(x: 100, y: 100), CGPoint(x: 50, y: 50), release: false)
        #expect(ctx.selection.nodes == [ids[0]])
        #expect(ctx.document.node(ids[0])!.path!.subpaths[0].anchors[0].point == CGPoint(x: 50, y: 50))
        #expect(g.key(.escape))
        #expect(ctx.document.node(ids[0])!.path!.subpaths[0].anchors[0].point == CGPoint(x: 100, y: 100))
        #expect(ctx.commits.isEmpty)
    }

    @Test func arrowKeysNudgeSelectedAnchors() {
        let (doc, ids) = Fixture.rects([square])
        let ctx = Fixture.context(doc)
        let g = Gesture(.directSelection, ctx)
        g.click(CGPoint(x: 100, y: 100))
        #expect(g.key(.right, .shift))
        #expect(ctx.document.node(ids[0])!.path!.subpaths[0].anchors[0].point == CGPoint(x: 110, y: 100))
        #expect(ctx.commits == ["Move"])
    }
}
