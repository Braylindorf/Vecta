import Testing
import VectaCore
import VectaIO
import VectaTools
@testable import VectaUI

@MainActor @Suite struct DialogSettingsTests {
    @Test func exportOptionsUseTheChosenScopeAndRasterAndVectorSettings() throws {
        let (session, id) = makePanelSession()
        _ = session.addPanelArtboard()
        var settings = ExportDialogSettings(scope: .selection, scale: 2, usesBackground: true,
                                            background: .black, quality: 0.75, outlineText: true, precision: 6)
        let options = try #require(settings.options(in: session.document, selection: session.selection))
        #expect(options.scope == .selection([id]))
        #expect(options.scale == 2)
        #expect(options.background == .black)
        #expect(options.quality == 0.75)
        #expect(options.outlineText && options.precision == 6)
        #expect(settings.options(in: session.document, selection: .empty) == nil)

        settings.scope = .artboards
        settings.artboards = [1, 5]
        #expect(settings.options(in: session.document, selection: .empty)?.scope == .artboards([1]))
        settings.artboards = []
        #expect(settings.options(in: session.document, selection: .empty) == nil)
    }

    @Test func newDocumentUsesA4LandscapeAndGridSpacing() throws {
        var settings = NewDocumentSettings()
        settings.apply(.a4)
        settings.orientation = .landscape
        settings.layout = .grid
        settings.count = 5
        settings.spacing = 20
        let document = try #require(settings.document())
        #expect(document.settings.units == .millimeters)
        #expect(document.artboards.count == 5)
        #expect(document.artboards[0].frame.size == CGSize(width: BoardPreset.a4.size.height, height: BoardPreset.a4.size.width))
        #expect(document.artboards[3].frame.origin == CGPoint(x: 0, y: settings.height + 20))
        settings.name = "   "
        #expect(settings.document() == nil)
    }

    @Test func commandDialogPreviewsFromItsOriginalAndCopiesOnce() {
        let (session, id) = makePanelSession()
        let preview = CommandDialogPreview()
        let original = session.document
        preview.open(session, countAnchors: true)
        preview.update(session, command: .move(dx: 10, dy: 2, copy: false), enabled: true)
        #expect(session.document.node(id)?.geometryBounds.minX == 20)
        #expect(session.history.entries.count == 1)
        preview.update(session, command: .move(dx: 5, dy: 1, copy: false), enabled: true)
        #expect(session.document.node(id)?.geometryBounds.minX == 15)
        #expect(preview.initialAnchors == 4 && preview.previewAnchors == 4)
        preview.reset(session)
        #expect(session.document == original && session.selection.nodes == [id])
        preview.apply(session, command: .move(dx: 15, dy: 1, copy: true))
        #expect(session.history.entries.count == 2)
        #expect(session.document.nodeCount == 2)
        #expect(session.document.node(session.selection.nodes[0])?.geometryBounds.minX == 25)
    }
}
