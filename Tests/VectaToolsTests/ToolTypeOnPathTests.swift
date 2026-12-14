import Testing
import VectaCore
@testable import VectaTools

/// The Type tool on paths: type along open paths (and closed ones with Option), area type in rectangles.
@MainActor @Suite struct ToolTypeOnPathTests {
    func context(_ nodes: [Node]) -> MockToolContext {
        var doc = Document(size: CGSize(width: 800, height: 600))
        doc.layers[0].children = nodes
        return Fixture.context(doc)
    }

    func newText(_ ctx: MockToolContext, excluding: [NodeID]) -> Node? {
        ctx.document.layers[0].children.first { !excluding.contains($0.id) && $0.text != nil }
    }

    @Test func clickOnAnOpenPathSetsTypeAlongItFromTheClick() throws {
        let curve = Node.path(.line(from: CGPoint(x: 100, y: 300), to: CGPoint(x: 500, y: 300)))
        let ctx = context([curve])
        Gesture(.type, ctx).click(CGPoint(x: 160, y: 301))
        let node = try #require(newText(ctx, excluding: [curve.id]))
        guard case .onPath(let path, let offset)? = node.text?.frame else { Issue.record("not on a path"); return }
        #expect(path == curve.path)
        #expect(abs(offset - 60) < 1e-6)
        #expect(ctx.document.contains(curve.id))
        #expect(ctx.textEditingRequests.last?.0 == node.id)
        #expect(ctx.commits.isEmpty)
    }

    @Test func clickOnARectangleMakesAreaTypeFillingIt() throws {
        let angle = 0.3
        let box = Node.shape(.rectangle(frame: CGRect(x: 200, y: 200, width: 240, height: 120), cornerRadii: [0, 0, 0, 0], rotation: angle))
        let ctx = context([box])
        let topLeft = CGPoint(x: 200, y: 200).applying(CGAffineTransform(rotationAngle: angle).around(CGPoint(x: 320, y: 260)))
        let topRight = CGPoint(x: 440, y: 200).applying(CGAffineTransform(rotationAngle: angle).around(CGPoint(x: 320, y: 260)))
        Gesture(.type, ctx).click(topLeft.mixed(with: topRight, 0.5))
        let text = try #require(newText(ctx, excluding: [box.id])?.text)
        #expect(text.frame == .area(CGSize(width: 240, height: 120)))
        #expect(approx(CGPoint.zero.applying(text.transform), topLeft, 1e-9))
        #expect(approx(CGPoint(x: 240, y: 0).applying(text.transform), topRight, 1e-9))
    }

    @Test func otherClosedShapesTakeTypeAlongTheirOutline() throws {
        let circle = Node.path(.ellipse(in: CGRect(x: 200, y: 200, width: 200, height: 200)))
        let ctx = context([circle])
        Gesture(.type, ctx).click(CGPoint(x: 400, y: 300))
        let text = try #require(newText(ctx, excluding: [circle.id])?.text)
        guard case .onPath = text.frame else { Issue.record("not on a path"); return }
        #expect(ctx.messages.count == 1)
        // Option asks for type along the outline outright, even on a rectangle.
        let rect = Node.path(.rect(CGRect(x: 500, y: 100, width: 100, height: 50)))
        let ctx2 = context([rect])
        Gesture(.type, ctx2).click(CGPoint(x: 550, y: 100), .option)
        guard case .onPath? = newText(ctx2, excluding: [rect.id])?.text?.frame else { Issue.record("not on a path"); return }
        #expect(ctx2.messages.isEmpty)
    }

    @Test func newTextUsesTheDocumentsBlack() throws {
        var doc = Document(size: CGSize(width: 800, height: 600))
        doc.colorSettings.mode = .cmyk
        let ctx = Fixture.context(doc)
        Gesture(.type, ctx).click(CGPoint(x: 100, y: 100))
        let fill = try #require(ctx.document.layers[0].children.first?.appearance.fill?.paint.solidColor)
        #expect(fill.inks == .gray(k: 1))
    }
}
