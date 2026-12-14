import Foundation
import Testing
import VectaCore
@testable import VectaTools

/// The Pencil on hand-drawn input, redrawing selected paths and joining into another path's end.
@MainActor @Suite struct ToolPencilRoundTwoTests {
    func context(_ nodes: [Node] = [], selected: Bool = true) -> MockToolContext {
        var doc = Document(size: CGSize(width: 1000, height: 800))
        doc.layers[0].children = nodes
        let ctx = Fixture.context(doc)
        if selected { ctx.selection.set(nodes.map(\.id)) }
        return ctx
    }

    func line(_ a: CGPoint, _ b: CGPoint) -> Node {
        Node.path(.line(from: a, to: b), appearance: Appearance(fills: [], strokes: [Stroke(.solid(.black))]))
    }

    /// The lead's reproduction: a sine drawn from samples 2 pt apart with alternating ±0.6 pt jitter at 100% zoom.
    @Test func jitteredSineDrawsSmoothly() throws {
        let ctx = context()
        #expect(ctx.options.pencilFidelity == 2.5 && ctx.viewport.zoom == 1)
        let points = stride(from: 0.0, through: 480, by: 2).enumerated().map { i, x in
            CGPoint(x: 100 + x, y: 300 + 40 * sin(x * 2 * .pi / 160) + (i.isMultiple(of: 2) ? 0.6 : -0.6))
        }
        Gesture(.pencil, ctx).stroke(points)
        let sub = try #require(ctx.document.layers[0].children.first?.path?.subpaths.first)
        #expect(sub.anchors.dropFirst().dropLast().allSatisfy { $0.kind == .smooth })
        #expect(sub.anchors.count <= 14)
    }

    @Test func strokeStartingOnAnOpenPathRedrawsTheStretchItSpans() throws {
        let original = line(CGPoint(x: 100, y: 100), CGPoint(x: 400, y: 100))
        let ctx = context([original])
        let dip = (0...50).map { i -> CGPoint in
            let x = 200 + Double(i) * 2
            return CGPoint(x: x, y: 101 + 50 * sin(Double(i) / 50 * .pi))
        }
        Gesture(.pencil, ctx).stroke(dip)
        #expect(ctx.commits == ["Pencil"])
        #expect(ctx.document.layers[0].children.count == 1)
        let path = try #require(ctx.document.node(original.id)?.path)
        #expect(path.subpaths.count == 1)
        let sub = path.subpaths[0]
        #expect(sub.anchors.first?.point == CGPoint(x: 100, y: 100) && sub.anchors.last?.point == CGPoint(x: 400, y: 100))
        #expect((path.nearestLocation(to: CGPoint(x: 250, y: 151))?.distance ?? 9) < 2.5)
        #expect((path.nearestLocation(to: CGPoint(x: 250, y: 100))?.distance ?? 0) > 40)
    }

    @Test func strokeAcrossAClosedPathReplacesTheArcItRunsBeside() throws {
        let square = Node.path(.rect(CGRect(x: 100, y: 100, width: 200, height: 200)))
        let ctx = context([square])
        // From the middle of the top edge, inside the top-right corner, to the middle of the right edge.
        let arc = (0...40).map { i -> CGPoint in
            let a = -Double.pi / 2 + Double(i) / 40 * Double.pi / 2
            let r = 100 - 30 * sin(Double(i) / 40 * .pi)
            return CGPoint(x: 200 + r * cos(a), y: 200 + r * sin(a))
        }
        Gesture(.pencil, ctx).stroke(arc)
        let path = try #require(ctx.document.node(square.id)?.path)
        #expect(path.subpaths.count == 1 && path.subpaths[0].isClosed)
        // The far corners stay; the near corner is gone.
        #expect(path.subpaths[0].anchors.contains { $0.point == CGPoint(x: 100, y: 300) })
        #expect(!path.subpaths[0].anchors.contains { $0.point == CGPoint(x: 300, y: 100) })
        #expect(path.contains(CGPoint(x: 290, y: 290)) && path.contains(CGPoint(x: 240, y: 160)))
        #expect(!path.contains(CGPoint(x: 295, y: 105)))
    }

    @Test func strokeFromOneEndpointToAnotherJoinsThePaths() throws {
        let a = line(CGPoint(x: 100, y: 100), CGPoint(x: 200, y: 100))
        let b = line(CGPoint(x: 300, y: 100), CGPoint(x: 400, y: 100))
        let ctx = context([a, b])
        Gesture(.pencil, ctx).stroke((0...50).map { CGPoint(x: 201 + Double($0) * 1.96, y: 100 + 20 * sin(Double($0) / 50 * .pi)) })
        #expect(ctx.commits == ["Pencil"])
        #expect(ctx.document.layers[0].children.count == 1)
        let path = try #require(ctx.document.layers[0].children[0].path)
        #expect(path.subpaths.count == 1)
        let ends = [path.subpaths[0].anchors.first!.point, path.subpaths[0].anchors.last!.point]
        #expect(Set(ends.map(\.x)) == [100, 400])
    }

    @Test func newStrokeEndingOnASelectedEndpointContinuesThatPath() throws {
        let a = line(CGPoint(x: 300, y: 100), CGPoint(x: 400, y: 100))
        let ctx = context([a])
        Gesture(.pencil, ctx).stroke((0...40).map { CGPoint(x: 100 + Double($0) * 5, y: 200 - Double($0) * 2.5) })
        #expect(ctx.document.layers[0].children.count == 1)
        let sub = try #require(ctx.document.node(a.id)?.path?.subpaths.first)
        #expect(sub.anchors.first?.point == CGPoint(x: 100, y: 200) && sub.anchors.last?.point == CGPoint(x: 400, y: 100))
    }
}
