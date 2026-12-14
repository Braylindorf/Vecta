import Testing
import VectaCore
@testable import VectaTools

/// Colours the tools make up or copy land as the document's own colours: ink values in a CMYK document.
@MainActor @Suite struct ToolColourTests {
    func cmykContext(_ nodes: [Node] = []) -> MockToolContext {
        var doc = Document(size: CGSize(width: 800, height: 600))
        doc.colorSettings.mode = .cmyk
        doc.layers[0].children = nodes
        return Fixture.context(doc)
    }

    @Test func firstGradientInACMYKDocumentRunsFromNoInkToSolidBlack() throws {
        let rect = Node.path(.rect(CGRect(x: 100, y: 100, width: 200, height: 100)), appearance: Appearance(fills: []))
        let ctx = cmykContext([rect])
        ctx.selection.set([rect.id])
        Gesture(.gradient, ctx).drag(CGPoint(x: 100, y: 150), CGPoint(x: 300, y: 150))
        let gradient = try #require(ctx.document.node(rect.id)?.appearance.fill?.paint.gradient)
        #expect(gradient.stops.first?.color.inks == .cmyk(c: 0, m: 0, y: 0, k: 0))
        #expect(gradient.stops.last?.color.inks == .gray(k: 1))
        #expect(gradient.stops.allSatisfy { $0.color.inks != nil })
    }

    @Test func lineFallbackStrokeIsSolidBlackInk() throws {
        let ctx = cmykContext()
        ctx.currentAppearance = Appearance(fills: [Fill(.solid(.white))], strokes: [])
        Gesture(.line, ctx).drag(CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 100))
        let stroke = try #require(ctx.document.layers[0].children.first?.appearance.strokes.first)
        #expect(stroke.paint.solidColor?.inks == .gray(k: 1))
        // An RGB document keeps plain RGB black.
        let rgb = Fixture.context(Document(size: CGSize(width: 800, height: 600)))
        rgb.currentAppearance = Appearance(fills: [], strokes: [])
        Gesture(.line, rgb).drag(CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 100))
        #expect(rgb.document.layers[0].children.first?.appearance.strokes.first?.paint == .solid(.black))
    }

    @Test func eyedropperSeparatesAnRGBColourIntoTheCMYKDocument() throws {
        // An object that arrived with an RGB colour (pasted from an RGB document).
        let orange = RGBAColor(r: 1, g: 0.5, b: 0)
        let source = Node.path(.rect(CGRect(x: 100, y: 100, width: 50, height: 50)), appearance: Appearance(fill: .solid(orange)))
        let target = Node.path(.rect(CGRect(x: 300, y: 100, width: 50, height: 50)), appearance: Appearance(fill: .solid(.white)))
        let ctx = cmykContext([source, target])
        ctx.selection.set([target.id])
        Gesture(.eyedropper, ctx).click(CGPoint(x: 125, y: 125))
        let copied = try #require(ctx.document.node(target.id)?.appearance.fill?.paint.solidColor)
        let expected = try ColorEngine(settings: ctx.document.colorSettings).documentColor(orange)
        #expect(copied.inks != nil && copied.inks == expected.inks)
        #expect(ctx.currentAppearance.fill?.paint.solidColor?.inks == expected.inks)
        #expect(ctx.commits == ["Eyedropper"])
    }
}
