import Foundation
import Testing
import VectaCore
@testable import VectaTools

/// The Selection tool's bounding box turns with rotated objects and scales along its own axes.
@MainActor @Suite struct ToolSelectionFrameTests {
    func boxCorners(_ tool: any Tool, _ ctx: MockToolContext) -> [CGPoint]? {
        tool.overlay(ctx).compactMap { item -> [CGPoint]? in
            if case .handles(let points, .bounds, _) = item { return points } else { return nil }
        }.first
    }

    @Test func liveRectangleKeepsARotatedBoxAndScalesAlongIt() throws {
        var doc = Document(size: CGSize(width: 800, height: 600))
        let angle = Double.pi / 6
        let rect = Node.shape(.rectangle(frame: CGRect(x: 200, y: 200, width: 200, height: 100), cornerRadii: [0, 0, 0, 0], rotation: angle))
        doc.layers[0].children = [rect]
        let ctx = Fixture.context(doc)
        ctx.selection.set([rect.id])
        let g = Gesture(.selection, ctx)
        let handles = try #require(boxCorners(g.tool, ctx))
        // The top-left handle is the rectangle's own (rotated) corner.
        let corner = CGPoint(x: 200, y: 200).applying(CGAffineTransform(rotationAngle: angle).around(CGPoint(x: 300, y: 250)))
        #expect(approx(handles[0], corner, 1e-6))
        // Drag the right handle out by 50 pt along the box's own axis.
        let right = handles[BoxHandle.right.rawValue]
        let out = CGPoint(x: right.x + 50 * cos(angle), y: right.y + 50 * sin(angle))
        g.drag(right, out)
        #expect(ctx.commits == ["Scale"])
        guard case .rectangle(let frame, _, let rotation)? = ctx.document.node(rect.id)?.pathContent?.liveShape else {
            Issue.record("the rectangle stopped being live"); return
        }
        #expect(abs(rotation - angle) < 1e-9)
        #expect(abs(frame.width - 250) < 1e-6 && abs(frame.height - 100) < 1e-6)
    }

    @Test func boxKeepsTheAngleARotationLeftAGroupAt() throws {
        let (doc, ids) = Fixture.rects([CGRect(x: 100, y: 100, width: 100, height: 50), CGRect(x: 250, y: 100, width: 50, height: 50)])
        let ctx = Fixture.context(doc)
        ctx.selection.set(ids)
        let rotate = Gesture(.rotate, ctx)
        // An eighth of a turn about the selection's centre (200, 125).
        let eighth = Double.pi / 4
        rotate.drag(CGPoint(x: 300, y: 125), CGPoint(x: 200 + 100 * cos(eighth), y: 125 + 100 * sin(eighth)))
        #expect(ctx.commits == ["Rotate"])
        let select = Gesture(.selection, ctx)
        let handles = try #require(boxCorners(select.tool, ctx))
        let edge = handles[BoxHandle.topRight.rawValue] - handles[BoxHandle.topLeft.rawValue]
        #expect(abs(atan2(Double(edge.y), Double(edge.x)) - .pi / 4) < 1e-9)
        // The box is the group's own upright box, turned: 200 by 50.
        #expect(abs(Double(edge.length) - 200) < 1e-6)

        // Editing the objects another way drops the angle.
        ctx.document.updateNode(ids[0]) { $0.pathContent?.path.subpaths[0].anchors[0].point.x += 1 }
        let upright = try #require(boxCorners(select.tool, ctx))
        #expect(approx(upright[BoxHandle.topLeft.rawValue].y, upright[BoxHandle.topRight.rawValue].y))
    }

    @Test func rotatedTextShowsARotatedBox() throws {
        var doc = Document(size: CGSize(width: 800, height: 600))
        var content = TextContent("Rotated", style: CharacterStyle(size: 30), at: CGPoint(x: 200, y: 300))
        content.transform = CGAffineTransform(rotationAngle: -.pi / 8).concatenating(content.transform)
        let text = Node(content: .text(content), appearance: Appearance(fill: .solid(.black)))
        doc.layers[0].children = [text]
        let ctx = Fixture.context(doc)
        ctx.selection.set([text.id])
        let handles = try #require(boxCorners(Gesture(.selection, ctx).tool, ctx))
        let edge = handles[BoxHandle.topRight.rawValue] - handles[BoxHandle.topLeft.rawValue]
        #expect(abs(atan2(Double(edge.y), Double(edge.x)) + .pi / 8) < 1e-9)
    }
}
