// Colour in the menus and window title, the app icon, and app-wide tool preferences.
import AppKit
import Testing
import VectaCore
import VectaTools
@testable import VectaUI

@MainActor @Suite struct ShellColorAndPreferencesTests {
    @Test func windowTitlesReadLikeIllustrators() {
        #expect(EditorSession.windowTitle(name: "Untitled", zoom: 1.18, mode: .cmyk, outline: false) == "Untitled @ 118% (CMYK/Preview)")
        #expect(EditorSession.windowTitle(name: "Poster", zoom: 0.0625, mode: .rgb, outline: true) == "Poster @ 6.25% (RGB/Outline)")
        #expect(EditorSession.zoomPercent(32) == "3200%")
        #expect(EditorSession.zoomPercent(0.05) == "5%")
    }

    @Test func titleFollowsModeAndOutlineAtOnceAndZoomOnceItSettles() async throws {
        let (doc, _, _) = ShellTestSupport.document()
        let session = ShellTestSupport.session(doc)
        session.setZoom(1)
        session.startShellTracking()
        #expect(session.shell.windowTitle == "Untitled @ 100% (RGB/Preview)")
        #expect(session.convertColorMode(to: .cmyk))
        try await Task.sleep(for: .milliseconds(20))
        #expect(session.shell.windowTitle == "Untitled @ 100% (CMYK/Preview)")
        session.toggleOutlineMode()
        try await Task.sleep(for: .milliseconds(20))
        #expect(session.shell.windowTitle == "Untitled @ 100% (CMYK/Outline)")
        session.setZoom(2)
        try await Task.sleep(for: .milliseconds(20))
        #expect(session.shell.windowTitle == "Untitled @ 100% (CMYK/Outline)", "zooming doesn't retitle the window every frame")
        try await Task.sleep(for: .milliseconds(250))
        #expect(session.shell.windowTitle == "Untitled @ 200% (CMYK/Outline)")
    }

    @Test func colourMenusFollowTheDocumentsMode() async throws {
        let (doc, _, _) = ShellTestSupport.document()
        let session = ShellTestSupport.session(doc)
        session.refreshMenuFacts()
        #expect(session.shell.menuFacts.colorMode == .rgb)
        #expect(session.shell.menuFacts.convertReason(to: .rgb) == "The document is already RGB.")
        #expect(session.shell.menuFacts.convertReason(to: .cmyk) == nil)
        #expect(session.convertColorMode(to: .cmyk))
        #expect(session.undoName == "Convert to CMYK")
        session.refreshMenuFacts()
        #expect(session.shell.menuFacts.colorMode == .cmyk)
        #expect(session.shell.menuFacts.convertReason(to: .cmyk) == "The document is already CMYK.")
        // Inks are set on every colour, and the conversion is one undo step.
        let fill = try #require(session.document.layers[0].children[0].appearance.fill?.paint)
        if case .solid(let colour) = fill { #expect(colour.inks != nil) } else { Issue.record("expected a solid fill") }
        session.undo()
        #expect(session.colorMode == .rgb)
        #expect(MenuFacts().convertReason(to: .cmyk) == "Open a document first.")
    }

    @Test func appIconLoadsFromTheUIResources() {
        #expect(AppIcon.resourceBundle != nil)
        #expect(AppIcon.image.size == NSSize(width: 128, height: 128))
        #expect(AppIcon.image.representations.first?.pixelsWide == 256)
    }

    @Test func toolOptionsPersistAndApplyToOpenAndNewDocuments() async throws {
        let store = MemorySettingsStore()
        let app = AppModel()
        let prefs = ToolPreferences(defaults: store, app: app)
        #expect(!prefs.usesUserDefaults)
        let (doc, _, _) = ShellTestSupport.document()
        var scaled = doc
        scaled.settings.scaleStrokes = true
        let first = app.open(doc)
        let second = app.open(scaled)
        prefs.adopt(first)
        prefs.adopt(second)
        #expect(second.options.scaleStrokes)

        first.options.keyboardIncrement = 5
        first.options.constrainAngle = 30
        first.options.snapToGrid = true
        first.options.starPoints = 7
        try await Task.sleep(for: .milliseconds(20))
        // The other open document follows, keeping its own Scale Strokes.
        #expect(second.options.keyboardIncrement == 5 && second.options.constrainAngle == 30)
        #expect(second.options.snapToGrid && second.options.starPoints == 7)
        #expect(second.options.scaleStrokes && !first.options.scaleStrokes)
        #expect(store.data(forKey: ToolPreferences.key) != nil)

        // A document opened later, and the next launch, start from the saved options.
        let third = app.open(doc)
        prefs.adopt(third)
        #expect(third.options.keyboardIncrement == 5 && third.options.snapToGrid)
        let relaunched = ToolPreferences(defaults: store, app: AppModel())
        #expect(relaunched.saved?.constrainAngle == 30 && relaunched.saved?.scaleStrokes == false)

        // Changing Scale Strokes (a document setting) is not an app preference.
        let saved = store.data(forKey: ToolPreferences.key)
        second.options.scaleStrokes = false
        try await Task.sleep(for: .milliseconds(20))
        #expect(store.data(forKey: ToolPreferences.key) == saved)
    }

    @Test func testsAndScriptedRunsKeepPreferencesInMemory() {
        let (doc, _, _) = ShellTestSupport.document()
        _ = ShellTestSupport.session(doc)
        #expect(!ToolPreferences.shared.usesUserDefaults)
    }
}
