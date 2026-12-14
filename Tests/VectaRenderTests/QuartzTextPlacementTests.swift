import Testing
import VectaCore
@testable import VectaRender

/// Text whose glyphs TextLayout places one by one must render the same through QuartzRenderer as its outlines.
@Suite struct QuartzTextPlacementTests {
    func coverage(_ node: Node) -> [UInt8] {
        var doc = Document(size: CGSize(width: 240, height: 160))
        doc.layers[0].children = [node]
        let image = QuartzRenderer.image(of: doc, options: ArtworkRenderOptions(region: CGRect(x: 0, y: 0, width: 240, height: 160), background: .white))!
        return Array(image.dataProvider!.data! as Data)
    }

    func expectMatchesOutlines(_ text: TextContent) {
        let black = Appearance(fill: .solid(.black))
        let live = coverage(Node(content: .text(text), appearance: black))
        let outlined = coverage(Node.path(TextLayout.cached(for: text).outlines, appearance: black))
        var difference = 0
        for i in stride(from: 0, to: live.count, by: 4) { difference += abs(Int(live[i]) - Int(outlined[i])) }
        #expect(Double(difference) / Double(live.count / 4) < 0.5)
        #expect(outlined.contains { $0 < 64 })
    }

    @Test func textOnAPathDrawsWhereItsOutlinesAre() {
        let arc = VectorPath.ellipse(in: CGRect(x: 30, y: 30, width: 180, height: 100))
        expectMatchesOutlines(TextContent(runs: [TextRun("Round the bend", style: CharacterStyle(fontName: "Helvetica", size: 18))],
                                          frame: .onPath(arc, offset: 20)))
    }

    @Test func justifiedTextDrawsWhereItsOutlinesAre() {
        expectMatchesOutlines(TextContent(runs: [TextRun("Justified lines fill the whole box except the last one", style: CharacterStyle(fontName: "Helvetica", size: 14))],
                                          paragraph: ParagraphStyle(alignment: .justified), frame: .area(CGSize(width: 200, height: 120)),
                                          transform: CGAffineTransform(translationX: 20, y: 20)))
    }
}
