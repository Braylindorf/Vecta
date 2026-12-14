import Testing
import VectaCore
@testable import VectaTools

/// Shape Builder over everything selected: open paths divide regions, areas closed off by lines are regions, and gap
/// detection closes small gaps.
@MainActor @Suite struct ToolShapeBuilderRoundTwoTests {
    static let red = RGBAColor(hex: 0xFF0000)

    func line(_ a: CGPoint, _ b: CGPoint) -> Node {
        Node.path(.line(from: a, to: b), appearance: Appearance(fills: [], strokes: [Stroke(.solid(.black))]))
    }

    func highlighted(_ g: Gesture, at p: CGPoint) -> VectorPath? {
        g.move(p)
        return g.tool.overlay(g.context).compactMap { item -> VectorPath? in
            if case .path(let path, let style) = item, style.role == .preview { return path } else { return nil }
        }.first
    }

    @Test func openLineDividesASquareAndOptionDeletesOneSide() throws {
        var doc = Document(size: CGSize(width: 800, height: 600))
        let square = Node.path(.rect(CGRect(x: 100, y: 100, width: 200, height: 200)), appearance: Appearance(fill: .solid(Self.red)))
        let cut = line(CGPoint(x: 200, y: 50), CGPoint(x: 200, y: 350))
        doc.layers[0].children = [square, cut]
        let ctx = Fixture.context(doc)
        ctx.selection.set([square.id, cut.id])
        let g = Gesture(.shapeBuilder, ctx)
        let left = try #require(highlighted(g, at: CGPoint(x: 150, y: 200)))
        #expect(approx(left.bounds, CGRect(x: 100, y: 100, width: 100, height: 200), 1e-6))
        g.click(CGPoint(x: 150, y: 200), .option)
        #expect(ctx.commits == ["Shape Builder"])
        #expect(approx(ctx.document.node(square.id)!.geometryBounds, CGRect(x: 200, y: 100, width: 100, height: 200), 1e-6))
        #expect(ctx.document.contains(cut.id))
    }

    @Test func areaClosedOffByLinesBecomesAFilledShape() throws {
        var doc = Document(size: CGSize(width: 800, height: 600))
        let lines = [line(CGPoint(x: 90, y: 300), CGPoint(x: 310, y: 300)),
                     line(CGPoint(x: 100, y: 310), CGPoint(x: 210, y: 90)),
                     line(CGPoint(x: 190, y: 90), CGPoint(x: 300, y: 310))]
        doc.layers[0].children = lines
        let ctx = Fixture.context(doc)
        ctx.currentAppearance = Appearance(fill: .solid(Self.red))
        ctx.selection.set(lines.map(\.id))
        let g = Gesture(.shapeBuilder, ctx)
        g.click(CGPoint(x: 200, y: 250))
        #expect(ctx.commits == ["Shape Builder"])
        let made = try #require(ctx.document.layers[0].children.first { !lines.map(\.id).contains($0.id) })
        #expect(made.appearance.fill?.paint == .solid(Self.red))
        #expect(made.path?.contains(CGPoint(x: 200, y: 250)) == true)
        #expect(made.path?.contains(CGPoint(x: 120, y: 250)) == false)
        #expect(lines.allSatisfy { ctx.document.contains($0.id) })
    }

    @Test func gapDetectionLetsAShortLineDivide() throws {
        var doc = Document(size: CGSize(width: 800, height: 600))
        let square = Node.path(.rect(CGRect(x: 100, y: 100, width: 200, height: 200)), appearance: Appearance(fill: .solid(Self.red)))
        // Stops 2 pt short of both edges.
        let cut = line(CGPoint(x: 200, y: 102), CGPoint(x: 200, y: 298))
        doc.layers[0].children = [square, cut]
        let ctx = Fixture.context(doc)
        ctx.selection.set([square.id, cut.id])
        let g = Gesture(.shapeBuilder, ctx)
        let whole = try #require(highlighted(g, at: CGPoint(x: 150, y: 200)))
        #expect(approx(whole.bounds, CGRect(x: 100, y: 100, width: 200, height: 200), 1e-6))
        ctx.options.shapeBuilderGapDetection = true
        ctx.options.shapeBuilderGapLength = 3
        let half = try #require(highlighted(g, at: CGPoint(x: 150, y: 200)))
        #expect(approx(half.bounds, CGRect(x: 100, y: 100, width: 100, height: 200), 1e-6))
    }
}
