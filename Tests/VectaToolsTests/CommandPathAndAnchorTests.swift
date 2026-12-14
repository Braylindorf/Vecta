import CoreGraphics
import Foundation
import Testing
import VectaCore
@testable import VectaTools

@Suite struct CommandPathAndAnchorTests {
    @Test func joinClosesSingleOpenPathAndMergesTwoPathsAtNearestOrDirectEndpoints() {
        var doc = Document(size: CGSize(width: 400, height: 400))
        let p1 = Node.path(.polygon([CGPoint(x: 0, y: 0), CGPoint(x: 50, y: 0)], closed: false))
        let p2 = Node.path(.polygon([CGPoint(x: 100, y: 10), CGPoint(x: 52, y: 0)], closed: false)) // reversed so nearest to p1.end is p2.end
        doc.layers[0].children = [p1, p2]

        // Object selection: joins nearest pair (p1.end (50,0) to p2.end (52,0)), producing 1 open 4-anchor path.
        var sel = Selection(nodes: [p1.id, p2.id])
        #expect(DocumentCommands.perform(.join, document: &doc, selection: &sel) == "Join")
        #expect(doc.layers[0].children.count == 1)
        let joinedID = sel.nodes[0]
        let joinedPath = doc.node(joinedID)!.path!
        #expect(joinedPath.subpaths.count == 1)
        #expect(!joinedPath.subpaths[0].isClosed)
        #expect(joinedPath.subpaths[0].anchors.count == 4)
        #expect(joinedPath.subpaths[0].anchors[1].point == CGPoint(x: 50, y: 0))
        #expect(joinedPath.subpaths[0].anchors[2].point == CGPoint(x: 52, y: 0))

        // Joining again on that single open path closes it.
        #expect(DocumentCommands.perform(.join, document: &doc, selection: &sel) == "Join")
        #expect(doc.node(joinedID)!.path!.subpaths[0].isClosed)
        #expect(!DocumentCommands.availability(of: .join, document: doc, selection: sel).enabled)

        // Direct-selected endpoints honour user choice (even if not the nearest pair).
        let q1 = Node.path(.polygon([CGPoint(x: 0, y: 100), CGPoint(x: 50, y: 100)], closed: false))
        let q2 = Node.path(.polygon([CGPoint(x: 55, y: 100), CGPoint(x: 120, y: 100)], closed: false))
        doc.layers[0].children = [q1, q2]
        // Choose the FAR pair: q1[0] (0,100) and q2[1] (120,100).
        var directSel = Selection(
            nodes: [q1.id, q2.id],
            anchors: [q1.id: [AnchorIndex(subpath: 0, anchor: 0)], q2.id: [AnchorIndex(subpath: 0, anchor: 1)]]
        )
        #expect(DocumentCommands.perform(.join, document: &doc, selection: &directSel) == "Join")
        #expect(doc.layers[0].children.count == 1)
        let pts = doc.node(directSel.nodes[0])!.path!.subpaths[0].anchors.map(\.point)
        // Far pair (0,100) and (120,100) must be adjacent in the merged path!
        let hasChosenEdge = zip(pts, pts.dropFirst()).contains { a, b in
            (a == CGPoint(x: 0, y: 100) && b == CGPoint(x: 120, y: 100))
                || (a == CGPoint(x: 120, y: 100) && b == CGPoint(x: 0, y: 100))
        }
        #expect(hasChosenEdge)
    }

    @Test func averageReverseCloseAddAnchorPointsSimplifyOffset() {
        var doc = Document(size: CGSize(width: 400, height: 400))
        let open = Node.path(.polygon([CGPoint(x: 0, y: 0), CGPoint(x: 30, y: 10), CGPoint(x: 60, y: 20)], closed: false))
        let circle = Node.shape(.ellipse(frame: CGRect(x: 100, y: 100, width: 80, height: 80), rotation: 0))
        doc.layers[0].children = [open, circle]

        // Average anchors 0 and 2 of `open` -> both move to (30, 10).
        var sel = Selection(
            nodes: [open.id],
            anchors: [open.id: [AnchorIndex(subpath: 0, anchor: 0), AnchorIndex(subpath: 0, anchor: 2)]]
        )
        #expect(DocumentCommands.perform(.average, document: &doc, selection: &sel) == "Average")
        #expect(doc.node(open.id)!.path!.subpaths[0].anchors[0].point == CGPoint(x: 30, y: 10))
        #expect(doc.node(open.id)!.path!.subpaths[0].anchors[2].point == CGPoint(x: 30, y: 10))
        // Already at same point -> disabled.
        #expect(!DocumentCommands.availability(of: .average, document: doc, selection: sel).enabled)

        // Reverse path direction.
        let line = Node.path(.line(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 90, y: 10)))
        doc.layers[0].children.append(line)
        sel.set([line.id])
        #expect(DocumentCommands.perform(.reversePath, document: &doc, selection: &sel) == "Reverse Path Direction")
        #expect(doc.node(line.id)!.path!.subpaths[0].anchors[0].point == CGPoint(x: 90, y: 10))
        #expect(doc.node(line.id)!.path!.subpaths[0].anchors[1].point == CGPoint(x: 10, y: 10))

        // Close path.
        #expect(DocumentCommands.perform(.closePath, document: &doc, selection: &sel) == "Close Path")
        #expect(doc.node(line.id)!.path!.subpaths[0].isClosed)
        #expect(!DocumentCommands.availability(of: .closePath, document: doc, selection: sel).enabled)

        // Add anchor points on circle: 4 -> 8 anchors, shape & bounds unchanged, liveShape cleared.
        sel.set([circle.id])
        let beforeBounds = doc.node(circle.id)!.geometryBounds
        #expect(DocumentCommands.perform(.addAnchorPoints, document: &doc, selection: &sel) == "Add Anchor Points")
        let afterCircle = doc.node(circle.id)!
        #expect(afterCircle.pathContent?.liveShape == nil)
        #expect(afterCircle.path!.subpaths[0].anchors.count == 8)
        let afterBounds = afterCircle.geometryBounds
        #expect(abs(afterBounds.minX - beforeBounds.minX) < 1e-4 && abs(afterBounds.width - beforeBounds.width) < 1e-4)
        #expect(afterCircle.path!.contains(CGPoint(x: 140, y: 140)))
        #expect(!afterCircle.path!.contains(CGPoint(x: 101, y: 101)))

        // Simplify reduces anchor count on dense polygon.
        let densePts = (0..<40).map { i -> CGPoint in
            let a = Double(i) / 40.0 * 2 * .pi
            return CGPoint(x: 200 + cos(a) * 50, y: 200 + sin(a) * 50)
        }
        let dense = Node.path(.polygon(densePts))
        doc.layers[0].children.append(dense)
        sel.set([dense.id])
        #expect(DocumentCommands.perform(.simplify(tolerance: 2.0), document: &doc, selection: &sel) == "Simplify")
        #expect(doc.node(dense.id)!.path!.anchorCount < 40)

        // Offset path (+10 expands rect from 40x40 to 60x60, placed behind original).
        let sq = Node.path(.rect(CGRect(x: 20, y: 20, width: 40, height: 40)))
        doc.layers[0].children = [sq]
        sel.set([sq.id])
        #expect(DocumentCommands.perform(.offsetPath(distance: 10, join: .miter, miterLimit: 4), document: &doc, selection: &sel) == "Offset Path")
        #expect(doc.layers[0].children.count == 2)
        let offsetID = sel.nodes[0]
        #expect(doc.layers[0].children[0].id == offsetID) // behind original for positive offset
        let ob = doc.node(offsetID)!.geometryBounds
        #expect(abs(ob.width - 60) < 0.5 && abs(ob.height - 60) < 0.5)
    }

    @Test func outlineStrokeHonoursFillGroupingAlignmentAndDashes() {
        var doc = Document(size: CGSize(width: 400, height: 400))
        let red = RGBAColor(hex: 0xE5342B)
        let blue = RGBAColor(hex: 0x2F63C7)

        // Path with BOTH fill and outside-aligned stroke -> grouped [fillOnly, strokeOutline].
        let filledAndStroked = Node.path(
            .rect(CGRect(x: 50, y: 50, width: 100, height: 100)),
            appearance: Appearance(
                fill: .solid(blue),
                stroke: Stroke(.solid(red), width: 10, alignment: .outside)
            )
        )
        // Stroke-only dashed line -> single filled path (no extra group).
        let strokeOnly = Node.path(
            .line(from: CGPoint(x: 0, y: 10), to: CGPoint(x: 100, y: 10)),
            appearance: Appearance(
                fill: nil,
                stroke: Stroke(.solid(red), width: 8, cap: .round, dashes: [20, 10])
            )
        )
        doc.layers[0].children = [filledAndStroked, strokeOnly]

        var sel = Selection(nodes: [filledAndStroked.id])
        #expect(DocumentCommands.perform(.outlineStroke, document: &doc, selection: &sel) == "Outline Stroke")
        let group = doc.node(sel.nodes[0])!
        #expect(group.isGroup && group.children.count == 2)
        #expect(group.children[0].appearance.strokes.isEmpty && group.children[0].appearance.fills.count == 1)
        let strokeOutlineNode = group.children[1]
        #expect(strokeOutlineNode.appearance.strokes.isEmpty)
        #expect(strokeOutlineNode.appearance.fills[0].paint == .solid(red))
        // Outside stroke of width 10 around [50..150] covers (45, 100) and NOT interior (55, 100).
        #expect(strokeOutlineNode.path!.contains(CGPoint(x: 45, y: 100)))
        #expect(!strokeOutlineNode.path!.contains(CGPoint(x: 55, y: 100)))

        // Stroke-only path becomes a single filled path with dashes honoured (gap at x=25 is empty).
        sel.set([strokeOnly.id])
        #expect(DocumentCommands.perform(.outlineStroke, document: &doc, selection: &sel) == "Outline Stroke")
        let outlinedLine = doc.node(sel.nodes[0])!
        #expect(!outlinedLine.isGroup && outlinedLine.pathContent != nil)
        #expect(outlinedLine.appearance.strokes.isEmpty && outlinedLine.appearance.fills[0].paint == .solid(red))
        #expect(outlinedLine.path!.contains(CGPoint(x: 10, y: 10)))
        #expect(!outlinedLine.path!.contains(CGPoint(x: 25, y: 10)))
    }

    @Test func cleanUpRemovesGarbageAndPreservesValidArtworkAndClipShapes() {
        var doc = Document(size: CGSize(width: 400, height: 400))
        let good = Node.path(.rect(CGRect(x: 0, y: 0, width: 40, height: 40)))
        let stray = Node.path(VectorPath(Subpath(anchors: [Anchor(CGPoint(x: 10, y: 10))], isClosed: false)))
        let unpainted = Node.path(.rect(CGRect(x: 50, y: 0, width: 20, height: 20)), appearance: Appearance())
        let emptyText = Node(content: .text(TextContent("   \n", at: .zero)), appearance: .standard)
        let emptyGroup = Node.group([])
        var lockedUnpainted = Node.path(.rect(CGRect(x: 80, y: 0, width: 20, height: 20)), appearance: Appearance())
        lockedUnpainted.isLocked = true
        // Clip group whose clipping shape is unpainted MUST survive!
        let clippedChild = Node.path(.rect(CGRect(x: 0, y: 0, width: 100, height: 100)))
        let unpaintedClipShape = Node.path(.ellipse(in: CGRect(x: 10, y: 10, width: 50, height: 50)), appearance: Appearance())
        let clipGroup = Node.group([clippedChild, unpaintedClipShape], isClipGroup: true)

        doc.layers[0].children = [good, stray, unpainted, emptyText, emptyGroup, lockedUnpainted, clipGroup]

        var sel = Selection(nodes: [stray.id, good.id])
        #expect(DocumentCommands.availability(of: .cleanUp, document: doc, selection: sel).enabled)
        #expect(DocumentCommands.perform(.cleanUp, document: &doc, selection: &sel) == "Clean Up")
        #expect(doc.layers[0].children.map(\.id) == [good.id, lockedUnpainted.id, clipGroup.id])
        #expect(doc.node(clipGroup.id)?.children.count == 2)
        #expect(sel.nodes == [good.id])

        // Nothing left to clean up -> disabled and returns nil.
        #expect(!DocumentCommands.availability(of: .cleanUp, document: doc, selection: sel).enabled)
        #expect(DocumentCommands.perform(.cleanUp, document: &doc, selection: &sel) == nil)
    }

    @Test func anchorCommandsConvertDeleteAndCut() {
        var doc = Document(size: CGSize(width: 400, height: 400))
        let liveRect = Node.shape(.rectangle(frame: CGRect(x: 0, y: 0, width: 100, height: 100), cornerRadii: [0], rotation: 0))
        doc.layers[0].children = [liveRect]

        // Convert top-right corner (index 1) to smooth.
        let idx1 = AnchorIndex(subpath: 0, anchor: 1)
        var sel = Selection(nodes: [liveRect.id], anchors: [liveRect.id: [idx1]])
        #expect(DocumentCommands.perform(.convertAnchorsToSmooth, document: &doc, selection: &sel) == "Convert to Smooth")
        let smoothed = doc.node(liveRect.id)!.path![idx1]
        #expect(smoothed.kind == .smooth && smoothed.hasHandleIn && smoothed.hasHandleOut)
        // Handles must be collinear opposite directions through anchor.point.
        let vin = smoothed.handleIn - smoothed.point
        let vout = smoothed.handleOut - smoothed.point
        let cross = vin.x * vout.y - vin.y * vout.x
        let dot = vin.x * vout.x + vin.y * vout.y
        #expect(abs(cross) < 1e-6 && dot < 0)
        #expect(doc.node(liveRect.id)!.pathContent?.liveShape == nil)

        // Convert back to corner retracts handles.
        #expect(DocumentCommands.perform(.convertAnchorsToCorner, document: &doc, selection: &sel) == "Convert to Corner")
        let cornered = doc.node(liveRect.id)!.path![idx1]
        #expect(cornered.kind == .corner && !cornered.hasHandleIn && !cornered.hasHandleOut)
        #expect(!DocumentCommands.availability(of: .convertAnchorsToCorner, document: doc, selection: sel).enabled)

        // Delete selected anchor keeps path connected (4 -> 3 anchors, triangle).
        #expect(DocumentCommands.perform(.deleteSelectedAnchors, document: &doc, selection: &sel) == "Delete Anchor Points")
        #expect(doc.node(liveRect.id)!.path!.subpaths[0].anchors.count == 3)
        #expect(doc.node(liveRect.id)!.path!.subpaths[0].isClosed)
        #expect(!sel.hasAnchors && sel.nodes == [liveRect.id])

        // Cut closed 3-anchor path at 1 anchor -> 1 open 4-anchor path.
        sel = Selection(nodes: [liveRect.id], anchors: [liveRect.id: [AnchorIndex(subpath: 0, anchor: 0)]])
        #expect(DocumentCommands.perform(.cutPathAtSelectedAnchors, document: &doc, selection: &sel) == "Cut Path at Anchor Points")
        #expect(doc.layers[0].children.count == 1)
        let opened = doc.node(liveRect.id)!.path!.subpaths[0]
        #expect(!opened.isClosed && opened.anchors.count == 4)

        // Cutting an open path at its endpoint is disabled.
        sel = Selection(nodes: [liveRect.id], anchors: [liveRect.id: [AnchorIndex(subpath: 0, anchor: 0)]])
        #expect(!DocumentCommands.availability(of: .cutPathAtSelectedAnchors, document: doc, selection: sel).enabled)

        // Cutting an open path at an interior anchor splits into 2 separate path nodes.
        sel = Selection(nodes: [liveRect.id], anchors: [liveRect.id: [AnchorIndex(subpath: 0, anchor: 1)]])
        #expect(DocumentCommands.perform(.cutPathAtSelectedAnchors, document: &doc, selection: &sel) == "Cut Path at Anchor Points")
        #expect(doc.layers[0].children.count == 2 && sel.count == 2)
        #expect(doc.layers[0].children.allSatisfy { $0.path?.subpaths[0].isClosed == false })

        // Cutting a closed 4-anchor rectangle at 2 opposite anchors splits it into 2 open path nodes.
        let rect2 = Node.path(.rect(CGRect(x: 0, y: 0, width: 60, height: 60)))
        doc.layers[0].children = [rect2]
        sel = Selection(
            nodes: [rect2.id],
            anchors: [rect2.id: [AnchorIndex(subpath: 0, anchor: 0), AnchorIndex(subpath: 0, anchor: 2)]]
        )
        #expect(DocumentCommands.perform(.cutPathAtSelectedAnchors, document: &doc, selection: &sel) == "Cut Path at Anchor Points")
        #expect(doc.layers[0].children.count == 2 && sel.count == 2)

        // Deleting an anchor on a 2-anchor line leaves < 2 anchors, removing the node and pruning selection.
        let shortLine = Node.path(.line(from: .zero, to: CGPoint(x: 40, y: 0)))
        doc.layers[0].children = [shortLine]
        sel = Selection(nodes: [shortLine.id], anchors: [shortLine.id: [AnchorIndex(subpath: 0, anchor: 0)]])
        #expect(DocumentCommands.perform(.deleteSelectedAnchors, document: &doc, selection: &sel) == "Delete Anchor Points")
        #expect(doc.layers[0].children.isEmpty && sel.isEmpty)
    }

    @Test func outlineStrokeInsideAlignmentAndNegativeOffsetAndCoincidentJoin() {
        var doc = Document(size: CGSize(width: 400, height: 400))
        let red = RGBAColor(hex: 0xE5342B)

        // Inside-aligned stroke covers interior border (55, 100) and NOT outside (45, 100).
        let insideStroked = Node.path(
            .rect(CGRect(x: 50, y: 50, width: 100, height: 100)),
            appearance: Appearance(fill: nil, stroke: Stroke(.solid(red), width: 10, alignment: .inside))
        )
        doc.layers[0].children = [insideStroked]
        var sel = Selection(nodes: [insideStroked.id])
        #expect(DocumentCommands.perform(.outlineStroke, document: &doc, selection: &sel) == "Outline Stroke")
        let insideNode = doc.node(sel.nodes[0])!
        #expect(insideNode.path!.contains(CGPoint(x: 55, y: 100)))
        #expect(!insideNode.path!.contains(CGPoint(x: 45, y: 100)))

        // Negative offset places smaller inset path ABOVE original; excessive negative offset leaves doc untouched.
        let sq = Node.path(.rect(CGRect(x: 0, y: 0, width: 40, height: 40)))
        doc.layers[0].children = [sq]
        sel.set([sq.id])
        #expect(DocumentCommands.perform(.offsetPath(distance: -5, join: .miter, miterLimit: 4), document: &doc, selection: &sel) == "Offset Path")
        #expect(doc.layers[0].children.count == 2)
        #expect(doc.layers[0].children[1].id == sel.nodes[0]) // above original for negative offset
        #expect(abs(doc.node(sel.nodes[0])!.geometryBounds.width - 30) < 0.5)

        let snap = doc
        let selBefore = sel
        #expect(DocumentCommands.perform(.offsetPath(distance: -50, join: .miter, miterLimit: 4), document: &doc, selection: &sel) == nil)
        #expect(doc == snap && sel == selBefore)

        // Joining two open paths with coincident endpoints merges the shared endpoint into 1 anchor (3 total).
        let s1 = Node.path(.polygon([CGPoint(x: 0, y: 0), CGPoint(x: 50, y: 0)], closed: false))
        let s2 = Node.path(.polygon([CGPoint(x: 50, y: 0), CGPoint(x: 50, y: 50)], closed: false))
        doc.layers[0].children = [s1, s2]
        sel.set([s1.id, s2.id])
        #expect(DocumentCommands.perform(.join, document: &doc, selection: &sel) == "Join")
        #expect(doc.node(sel.nodes[0])!.path!.subpaths[0].anchors.count == 3)
    }
}
