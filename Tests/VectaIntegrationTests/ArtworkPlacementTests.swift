import AppKit
import Testing
import VectaCore
import VectaIO
import VectaRender
import VectaTools
@testable import VectaUI

@MainActor @Suite(.serialized)
struct ArtworkPlacementTests {
    @Test(arguments: [ColorProfile(.displayP3), ColorProfile(.adobeRGB), .sRGB])
    func placeConvertsToReceivingProfile(profile: ColorProfile) async throws {
        let dir = try ShellTestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        var source = Document(size: CGSize(width: 100, height: 100))
        source.colorSettings.rgbProfile = profile
        let color = RGBAColor(hex: 0xB27258)
        let gradient = Gradient(stops: [.init(offset: 0, color: color), .init(offset: 1, color: .white)],
                                start: CGPoint(x: 50, y: 10), end: CGPoint(x: 90, y: 90))
        source.layers[0].children = [
            .path(.rect(CGRect(x: 10, y: 10, width: 40, height: 80)), appearance: Appearance(fill: .solid(color))),
            .path(.rect(CGRect(x: 50, y: 10, width: 40, height: 80)),
                  appearance: Appearance(fills: [Fill(.gradient(gradient))], strokes: [Stroke(.solid(color), width: 2)]))
        ]
        for format in [DocumentFormat.svg, .vecta] {
            let url = dir.appendingPathComponent("Source." + format.fileExtension)
            try DocumentIO.write(source, to: url, format: format)
            let opened = try DocumentIO.read(from: url).document
            let expected = try opened.convertedToRGBProfile(.sRGB)
            let session = ShellTestSupport.session(Document(size: CGSize(width: 100, height: 100)))
            let ids = await session.placeNow(url, at: CGPoint(x: 50, y: 50), alerts: false)
            try #require(ids.count == 1)
            let bytes = try #require(DocumentIO.data(for: session.document, format: .vecta).first)
            let reopened = try DocumentIO.read(bytes, format: .vecta).document
            let options = ArtworkRenderOptions(region: source.artboards[0].frame)
            let image = try #require(QuartzRenderer.image(of: expected, options: options)?.dataProvider?.data)
            let paints = expected.layers[0].children.map(\.appearance)
            for actual in [session.document, reopened] {
                let group = try #require(actual.node(ids[0]))
                #expect(group.children.map(\.appearance) == paints)
                let rendered = try #require(QuartzRenderer.image(of: actual, options: options)?.dataProvider?.data)
                #expect(CFEqual(image, rendered))
            }
            session.undo()
            #expect(session.document.layers[0].children.isEmpty && !session.canUndo)
        }
    }

    @Test func nativePlacementKeepsInkRecipesAndChangesPreviews() throws {
        var source = Document(size: CGSize(width: 100, height: 100))
        source.colorSettings.rgbProfile = .displayP3
        let inks = InkComponents.spot(name: "Proof", tint: 0.7, c: 0.1, m: 0.7, y: 0.4, k: 0.2)
        let color = try source.colorEngine().color(inks, alpha: 0.6)
        source.layers[0].children = [.path(.rect(source.artboards[0].frame), appearance: Appearance(fill: .solid(color)))]
        let session = ShellTestSupport.session(Document(size: CGSize(width: 100, height: 100)))
        let ids = session.insert(ImportedArtwork(document: source, name: "Proof"), mode: .inPlace, actionName: "Place")
        let placed = try #require(ids.first.flatMap { session.document.node($0)?.appearance.fill?.paint.solidColor })
        #expect(placed.inks == inks && placed.a == color.a)
        #expect(try placed == session.document.colorEngine().refreshed(color))
    }

    private func fixture() -> (Document, Node, Node) {
        var doc = Document(size: CGSize(width: 200, height: 150))
        let art = Node.path(.rect(CGRect(x: 0, y: 0, width: 120, height: 100)),
                            appearance: Appearance(fill: .solid(.black)), name: "Art")
        let mask = Node.path(.rect(CGRect(x: 15, y: 15, width: 65, height: 65)),
                             appearance: Appearance(fill: .solid(.white)), name: "Mask")
        doc.layers[0].children = [Node.group([art, mask], name: "Clip", isClipGroup: true)]
        return (doc, art, mask)
    }

    @Test func drawnObjectKeepsMask() throws {
        let (doc, _, mask) = fixture()
        let h = CanvasHarness(doc)
        defer { h.close() }
        let d = h.driver, s = h.session
        d.click(CGPoint(x: 40, y: 40), clicks: 2)
        try #require(s.isolatedGroup == doc.layers[0].children[0].id)
        s.selectTool(.rectangle)
        d.press(CGPoint(x: 38, y: 38))
        d.drag(CGPoint(x: 65, y: 65))
        d.release(CGPoint(x: 65, y: 65))
        let group = s.document.layers[0].children[0]
        try #require(group.children.count == 3)
        #expect(group.children.last?.id == mask.id)
        s.undo()
        #expect(s.document.layers[0].children[0].children.last?.id == mask.id)
        s.redo()
        let data = try DocumentIO.data(for: s.document, format: .vecta)[0]
        let saved = try DocumentIO.read(data, format: .vecta).document
        #expect(saved.layers[0].children[0].children.last?.id == mask.id)
    }

    @Test(arguments: [PlacementMode.inPlace, .front, .back, .centered(.zero)])
    func pastedObjectKeepsMask(mode: PlacementMode) throws {
        let (doc, _, mask) = fixture()
        let s = ShellTestSupport.session(doc)
        s.isolatedGroup = doc.layers[0].children[0].id
        s.selection.set([mask.id])
        let obj = Node.path(.rect(CGRect(x: 40, y: 40, width: 25, height: 25)), name: "Pasted")
        let ids = s.insert(ImportedArtwork(nodes: [obj]), mode: mode, actionName: "Paste in Place")
        let group = s.document.layers[0].children[0]
        #expect(group.children.count == 3)
        #expect(ids.count == 1)
        #expect(s.selection.nodes.first == ids.first)
        s.undo()
        #expect(s.document.layers[0].children[0].children.map(\.id) == doc.layers[0].children[0].children.map(\.id))
        s.redo()
        #expect(s.document.layers[0].children[0].children.last?.id == mask.id)
        #expect(group.children.last?.id == mask.id)
    }

    @Test func placeLayerOpacity() async throws {
        var doc = Document(size: CGSize(width: 100, height: 100))
        doc.layers[0].children = [Node.path(.rect(CGRect(x: 10, y: 10, width: 50, height: 50)),
                                            appearance: Appearance(fill: .solid(.black)), name: "Logo")]
        doc.layers[0].children.append(.path(.rect(CGRect(x: 20, y: 20, width: 40, height: 40)),
                                            appearance: Appearance(fill: .solid(.white)), name: "Highlight"))
        doc.layers[0].opacity = 0.25
        let dir = try ShellTestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        for format in [DocumentFormat.vecta, .svg] {
            let file = dir.appendingPathComponent("Logo." + format.fileExtension)
            try DocumentIO.write(doc, to: file, format: format)
            let opened = try DocumentIO.read(from: file).document
            let s = ShellTestSupport.session(Document(size: CGSize(width: 100, height: 100)))
            let ids = await s.placeNow(file, at: CGPoint(x: 35, y: 35), alerts: false)
            let n = try #require(ids.first.flatMap { s.document.node($0) })
            let openOpacity = opened.layers[0].opacity * opened.layers[0].children[0].opacity
            let placeOpacity = s.document.layers[0].opacity * n.opacity
            #expect(openOpacity == 0.25)
            #expect(placeOpacity == openOpacity)
            #expect(n.children.map(\.opacity) == [1, 1])
            let options = ArtworkRenderOptions(region: doc.artboards[0].frame)
            let reference = try #require(QuartzRenderer.image(of: opened, options: options))
            let placed = try #require(QuartzRenderer.image(of: s.document, options: options))
            let expected = try #require(reference.dataProvider?.data)
            let actual = try #require(placed.dataProvider?.data)
            #expect(CFEqual(expected, actual))
            s.undo()
            #expect(s.document.layers[0].children.isEmpty)
            s.redo()
            #expect(s.document.layers[0].children.first?.opacity == 0.25)
        }
    }

}
