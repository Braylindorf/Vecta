import AppKit
import Testing
import VectaCore
import VectaIO
@testable import VectaUI

@MainActor @Suite struct SessionClipboardTests {
    @Test(arguments: [false, true])
    func copyBetweenWorkingSpacesPreservesAppearance(embedded: Bool) throws {
        let board = ShellTestSupport.pasteboard()
        defer { board.releaseGlobally() }
        var (doc, rect, _) = ShellTestSupport.document()
        doc.colorSettings.rgbProfile = embedded
            ? ColorProfile(name: "Embedded P3", iccData: try ColorProfile.displayP3.resolved().data)
            : .displayP3
        rect.appearance.fill = Fill(.solid(RGBAColor(hex: 0xB27258)))
        doc.layers[0].children = [rect]
        let source = ShellTestSupport.session(doc)
        source.selection.set([rect.id])
        try #require(source.copySelection(to: board))
        let destination = ShellTestSupport.session(Document(size: CGSize(width: 100, height: 100)))
        let pasted = try #require(destination.paste(.inPlace, from: board).first)
        let expected = try doc.convertedToRGBProfile(.sRGB).node(rect.id)?.appearance
        #expect(destination.document.node(pasted)?.appearance == expected)
        destination.undo()
        #expect(destination.document.layers[0].children.isEmpty && !destination.canUndo)
    }

    @Test func finderPasteConvertsEachFileFromItsOwnProfile() throws {
        let dir = try ShellTestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let board = ShellTestSupport.pasteboard()
        defer { board.releaseGlobally() }
        var urls = [NSURL]()
        var expected = [Appearance]()
        for profile in [ColorProfile(.adobeRGB), .displayP3, .sRGB] {
            var (doc, rect, _) = ShellTestSupport.document()
            doc.colorSettings.rgbProfile = profile
            rect.appearance.fill = Fill(.solid(RGBAColor(hex: 0xB27258)))
            doc.layers[0].children = [rect]
            let file = dir.appendingPathComponent("\(urls.count).vecta")
            try DocumentIO.write(doc, to: file, format: .vecta)
            urls.append(file as NSURL)
            expected.append(try doc.convertedToRGBProfile(.sRGB).layers[0].children[0].appearance)
        }
        board.clearContents()
        try #require(board.writeObjects(urls))
        let session = ShellTestSupport.session(Document(size: CGSize(width: 100, height: 100)))
        let ids = session.paste(.inPlace, from: board)
        #expect(ids.compactMap { session.document.node($0)?.appearance } == expected)
        session.undo()
        #expect(session.document.layers[0].children.isEmpty && !session.canUndo)
    }

    @Test func failedClipboardWriteKeepsArtworkSelected() {
        let (doc, rect, _) = ShellTestSupport.document()
        let session = ShellTestSupport.session(doc)
        session.selection.set([rect.id])
        let cut = session.cutSelection { item in
            #expect(item.data(forType: .vectaFragment) != nil)
            return false
        }
        #expect(!cut && !session.canUndo)
        #expect(session.document.contains(rect.id))
        #expect(session.selection.nodes == [rect.id])
        #expect(session.message?.contains("copied") == true)
    }

    @Test func nativeFragmentUsesReceivingWorkingSpace() throws {
        let pb = ShellTestSupport.pasteboard()
        defer { pb.releaseGlobally() }
        var (doc, rect, _) = ShellTestSupport.document()
        doc.colorSettings.rgbProfile = .displayP3
        let stale = RGBAColor(inks: .gray(k: 0.6), preview: .white, a: 0.3)
        rect.appearance.fill = Fill(.solid(stale))
        pb.clearContents()
        pb.setData(try DocumentFragment(nodes: [rect]).encoded(), forType: .vectaFragment)
        let session = ShellTestSupport.session(doc)
        let id = try #require(session.paste(.inPlace, from: pb).first)
        let expected = try doc.colorEngine().refreshed(stale)
        #expect(expected != stale)
        #expect(session.document.node(id)?.appearance.fill?.paint.solidColor == expected)
    }

    @Test func copyThenPasteInsertsCopiesWithNewIDsAtTheViewCentre() throws {
        let pb = ShellTestSupport.pasteboard()
        defer { pb.releaseGlobally() }
        let (doc, rect, _) = ShellTestSupport.document()
        let session = ShellTestSupport.session(doc)
        session.selection.set([rect.id])
        #expect(session.copySelection(to: pb))
        #expect(pb.data(forType: .vectaFragment) != nil)

        let pasted = session.paste(.paste, from: pb)
        #expect(pasted.count == 1)
        #expect(pasted[0] != rect.id)
        let copy = try #require(session.document.node(pasted[0]))
        #expect(copy.name == "Box")
        #expect(abs(copy.geometryBounds.midX - session.viewport.center.x) < 0.001)
        #expect(abs(copy.geometryBounds.midY - session.viewport.center.y) < 0.001)
        #expect(session.selection.nodes == pasted)
        #expect(session.undoName == "Paste")
        // Every node in the paste is new, groups included.
        let ids = Set(session.document.layers[0].children.map(\.id))
        #expect(ids.count == 3)
    }

    @Test func pasteVariantsKeepCoordinatesAndStackRelativeToTheSelection() throws {
        let pb = ShellTestSupport.pasteboard()
        defer { pb.releaseGlobally() }
        let (doc, rect, ellipse) = ShellTestSupport.document()
        let session = ShellTestSupport.session(doc)
        session.selection.set([ellipse.id])
        session.copySelection(to: pb)

        // In front of the rectangle (the back object), same coordinates.
        session.selection.set([rect.id])
        let front = session.paste(.front, from: pb)
        var order = session.document.layers[0].children.map(\.id)
        #expect(order == [rect.id, front[0], ellipse.id])
        #expect(session.document.node(front[0])?.geometryBounds == ellipse.geometryBounds)
        #expect(session.undoName == "Paste in Front")

        // Behind the rectangle.
        session.selection.set([rect.id])
        let back = session.paste(.back, from: pb)
        order = session.document.layers[0].children.map(\.id)
        #expect(order.first == back[0])
        #expect(session.undoName == "Paste in Back")

        // In place: on top, same coordinates.
        let inPlace = session.paste(.inPlace, from: pb)
        #expect(session.document.layers[0].children.last?.id == inPlace[0])
        #expect(session.document.node(inPlace[0])?.geometryBounds == ellipse.geometryBounds)
    }

    @Test func cutIsOneStepAndPasteRestoresTheArtwork() {
        let pb = ShellTestSupport.pasteboard()
        defer { pb.releaseGlobally() }
        let (doc, rect, _) = ShellTestSupport.document()
        let session = ShellTestSupport.session(doc)
        session.selection.set([rect.id])
        #expect(session.cutSelection(to: pb))
        #expect(session.document.node(rect.id) == nil)
        #expect(session.undoName == "Cut")
        session.undo()
        #expect(session.document.node(rect.id) != nil)
    }

    @Test func plainTextPastesAsATextObject() throws {
        let pb = ShellTestSupport.pasteboard()
        defer { pb.releaseGlobally() }
        pb.clearContents()
        pb.setString("Hello Vecta", forType: .string)
        let (doc, _, _) = ShellTestSupport.document()
        let session = ShellTestSupport.session(doc)
        let ids = session.paste(.paste, from: pb)
        let node = try #require(ids.first.flatMap { session.document.node($0) })
        #expect(node.text?.string == "Hello Vecta")
        #expect(session.undoName == "Paste")
    }

    @Test func imageDataFromAnotherAppPastesAsAnEmbeddedImage() throws {
        let pb = ShellTestSupport.pasteboard()
        defer { pb.releaseGlobally() }
        pb.clearContents()
        let png = try #require(SessionFileTests.pngData())
        pb.setData(png, forType: .png)
        let (doc, _, _) = ShellTestSupport.document()
        let session = ShellTestSupport.session(doc)
        let ids = session.paste(.paste, from: pb)
        let node = try #require(ids.first.flatMap { session.document.node($0) })
        #expect(node.image != nil)
        #expect(session.document.assets[node.image!.asset] != nil)
    }

    @Test func emptyClipboardPastesNothingAndSaysSo() {
        let pb = ShellTestSupport.pasteboard()
        defer { pb.releaseGlobally() }
        pb.clearContents()
        let (doc, _, _) = ShellTestSupport.document()
        let session = ShellTestSupport.session(doc)
        #expect(session.paste(.paste, from: pb).isEmpty)
        #expect(!session.canUndo)
        #expect(session.message != nil)
    }

    @Test func copyPutsTheFragmentPDFSVGAndPNGOnThePasteboardAndEachDecodes() throws {
        let pb = ShellTestSupport.pasteboard()
        defer { pb.releaseGlobally() }
        let (doc, rect, _) = ShellTestSupport.document()
        let session = ShellTestSupport.session(doc)
        session.selection.set([rect.id])
        #expect(session.copySelection(to: pb))
        let types = Set(pb.types ?? [])
        for type in [NSPasteboard.PasteboardType.vectaFragment, .pdf, .svgImage, .png] { #expect(types.contains(type), "\(type.rawValue)") }

        // Vecta's own fragment: the same object.
        let fragment = try DocumentFragment(decoding: try #require(pb.data(forType: .vectaFragment)))
        #expect(fragment.nodes.map(\.id) == [rect.id])

        // PDF and SVG decode to the rectangle's shape and size.
        for (type, format) in [(NSPasteboard.PasteboardType.pdf, DocumentFormat.pdf), (.svgImage, .svg)] {
            let data = try #require(pb.data(forType: type), "\(format)")
            let imported = try DocumentIO.read(data, format: format)
            let sizes = Self.pathSizes(imported.document.layers.flatMap(\.children))
            #expect(sizes.contains { abs($0.width - 50) < 0.5 && abs($0.height - 40) < 0.5 }, "\(format) \(sizes)")
        }

        // PNG of the selection's visual bounds at twice the point size, so it stays sharp on Retina displays.
        let png = try #require(pb.data(forType: .png))
        let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let region = doc.visualBounds(of: [rect.id]).integral
        #expect(image.width == Int(region.width * 2) && image.height == Int(region.height * 2), "\(image.width)×\(image.height)")
    }

    /// The sizes of every path in `nodes` and their groups.
    static func pathSizes(_ nodes: [Node]) -> [CGSize] {
        nodes.flatMap { node -> [CGSize] in
            if let group = node.group { return pathSizes(group.children) }
            return node.path != nil ? [node.geometryBounds.size] : []
        }
    }

    @Test func svgFromAnotherAppPastesAsArtwork() throws {
        let pb = ShellTestSupport.pasteboard()
        defer { pb.releaseGlobally() }
        pb.clearContents()
        let svg = ##"<svg xmlns="http://www.w3.org/2000/svg" width="100" height="100"><rect x="10" y="10" width="30" height="20" fill="#ff0000"/><circle cx="70" cy="70" r="10"/></svg>"##
        pb.setData(Data(svg.utf8), forType: .svgImage)
        let (doc, _, _) = ShellTestSupport.document()
        let session = ShellTestSupport.session(doc)
        let ids = session.paste(.paste, from: pb)
        let node = try #require(ids.first.flatMap { session.document.node($0) })
        // Two objects arrive grouped, centred in the view.
        #expect(node.group?.children.count == 2)
        #expect(abs(node.geometryBounds.midX - session.viewport.center.x) < 0.01)
    }

    @Test func pdfFromAnotherAppPastesAsArtwork() throws {
        let pb = ShellTestSupport.pasteboard()
        defer { pb.releaseGlobally() }
        var source = Document(size: CGSize(width: 200, height: 200))
        source.layers[0].children = [Node.path(.ellipse(in: CGRect(x: 20, y: 20, width: 80, height: 60)),
                                               appearance: Appearance(fill: .solid(RGBAColor(hex: 0x2F63C7))))]
        let pdf = try #require(DocumentIO.data(for: source, format: .pdf).first)
        pb.clearContents()
        pb.setData(pdf, forType: .pdf)
        let (doc, _, _) = ShellTestSupport.document()
        let session = ShellTestSupport.session(doc)
        let ids = session.paste(.paste, from: pb)
        let node = try #require(ids.first.flatMap { session.document.node($0) })
        let sizes = Self.pathSizes([node])
        #expect(sizes.contains { abs($0.width - 80) < 0.5 && abs($0.height - 60) < 0.5 }, "\(sizes)")
    }

    @Test func filesCopiedInFinderPasteAsArtwork() throws {
        let pb = ShellTestSupport.pasteboard()
        defer { pb.releaseGlobally() }
        let dir = try ShellTestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let svgURL = dir.appendingPathComponent("Mark.svg")
        try Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="40" height="40"><rect width="40" height="40"/></svg>"#.utf8).write(to: svgURL)
        let pngURL = dir.appendingPathComponent("Photo.png")
        try #require(SessionFileTests.pngData()).write(to: pngURL)
        pb.clearContents()
        pb.writeObjects([svgURL as NSURL, pngURL as NSURL])
        let (doc, _, _) = ShellTestSupport.document()
        let session = ShellTestSupport.session(doc)
        let ids = session.paste(.paste, from: pb)
        #expect(ids.count == 2)
        #expect(ids.compactMap { session.document.node($0)?.image }.count == 1)
        #expect(session.undoName == "Paste")
    }
}
