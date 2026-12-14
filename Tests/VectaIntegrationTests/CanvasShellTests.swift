import AppKit
import Observation
import Testing
import VectaCore
import VectaTools
@testable import VectaUI

@MainActor @Suite struct CanvasShellTests {
    @Test func everyToolCursorMapsToARealCursor() {
        let all: [ToolCursor] = [
            .arrow, .directArrow, .crosshair, .hand, .closedHand, .move, .text, .eyedropper, .zoomIn, .zoomOut, .notAllowed,
            .pen, .penAdd, .penRemove, .penClose, .penContinue, .penConvert,
            .resizeHorizontal, .resizeVertical, .resizeDiagonalDown, .resizeDiagonalUp, .rotate,
            .pencil, .scissors, .eraser,
        ]
        var drawn = Set<ObjectIdentifier>()
        for request in all {
            let cursor = CanvasCursors.cursor(for: request)
            #expect(cursor.image.size.width > 0, "\(request)")
            // Drawn cursors render something and keep their hot spot inside the image.
            if cursor.image.size == CanvasCursors.size {
                #expect(cursor.image.cgImage(forProposedRect: nil, context: nil, hints: nil) != nil, "\(request)")
                #expect(CGRect(origin: .zero, size: cursor.image.size).contains(cursor.hotSpot), "\(request)")
                drawn.insert(ObjectIdentifier(cursor))
            }
        }
        // Each Pen variant is its own cursor.
        let pens: [ToolCursor] = [.pen, .penAdd, .penRemove, .penClose, .penContinue, .penConvert]
        #expect(Set(pens.map { ObjectIdentifier(CanvasCursors.cursor(for: $0)) }).count == pens.count)
        #expect(drawn.count >= 12)
    }

    @Test func canvasAppearanceFollowsTheTheme() {
        let dark = CanvasStyle.canvasAppearance(for: NSAppearance(named: .darkAqua)!)
        let light = CanvasStyle.canvasAppearance(for: NSAppearance(named: .aqua)!)
        #expect(dark.isDark && !light.isDark)
        #expect(dark.pasteboard != light.pasteboard)
        #expect(light.pasteboard.r > dark.pasteboard.r)
        var accent = RGBAColor(white: 0)
        NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance { accent = CanvasStyle.rgba(Theme.NS.accent) }
        #expect(light.accent == accent)
    }

    /// Panels read these; pointer moves and pans must not write any of them.
    private func panelObservables(_ s: EditorSession) {
        _ = s.commitRevision
        _ = s.selectionRevision
        _ = s.selectionSummary
        _ = s.zoom
        _ = s.message
        _ = s.canUndo
        _ = s.isDirty
        _ = s.activeToolID
        _ = s.shell.menuFacts
        _ = s.shell.currentArtboard
        _ = s.shell.textEditorRevision
        _ = s.shell.isWindowVisible
    }

    @Test func pointerMovesAndPansDoNotWritePanelObservables() async {
        let (doc, _, _) = ShellTestSupport.document()
        let session = ShellTestSupport.session(doc)
        let container = CanvasContainerView(session: session)
        container.frame = CGRect(origin: .zero, size: session.viewSize)
        container.layout()
        let canvas = container.canvas
        // Let the opening fit and layout settle.
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(30))
        let changed = ObservedFlag()
        withObservationTracking { panelObservables(session) } onChange: { changed.set() }
        var fed = 0
        session.shell.pointerFeed.onChange = { fed += 1 }
        for i in 0..<50 {
            canvas.pointerMoved(toView: CGPoint(x: 300 + i, y: 200 + i / 2))
            var v = session.viewport
            v.pan(by: CGPoint(x: 1, y: 0.5))
            session.viewport = v
        }
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(30))
        #expect(!changed.value)
        #expect(fed > 0, "the unobserved pointer feed carries every move")
        #expect(session.shell.pointerFeed.location != nil)
        canvas.clearPointer()
        #expect(session.shell.pointerFeed.location == nil)
        canvas.detachFromSession()
    }

    @Test func canvasFramesCarryTheTemporaryToolsOverlayAndGuidePreview() {
        let (doc, _, _) = ShellTestSupport.document()
        let session = ShellTestSupport.session(doc)
        let canvas = CanvasNSView(session: session)
        canvas.frame = CGRect(origin: .zero, size: session.viewSize)
        #expect(canvas.effectiveToolID == session.activeToolID)
        canvas.pendingGuide = (.vertical, 120)
        let frame = canvas.makeFrame(backingScale: 2)
        let hasGuide = frame.overlay.contains { item in
            if case .line(let a, let b, let style) = item { return style.role == .guide && a.x == 120 && b.x == 120 }
            return false
        }
        #expect(hasGuide)
        #expect(frame.viewSize == session.viewSize)
        canvas.detachFromSession()
    }

    @Test func viewCommandsZoomFitAndNavigateArtboards() {
        let (doc, _, _) = ShellTestSupport.document()
        let session = ShellTestSupport.session(doc)
        session.setZoom(1)
        session.zoomIn()
        #expect(session.viewport.zoom == 1.5)
        session.zoomOut()
        #expect(session.viewport.zoom == 1)
        session.goToArtboard(1)
        #expect(session.shell.currentArtboard == 1)
        #expect(session.viewport.center == doc.artboards[1].frame.center)
        session.goToPreviousArtboard()
        #expect(session.shell.currentArtboard == 0)
        session.actualSize()
        #expect(session.viewport.zoom == 1 && session.viewport.center == doc.artboards[0].frame.center)
        session.fitAllInWindow()
        let visible = session.viewport.visibleRect(viewSize: session.viewSize)
        #expect(visible.contains(doc.artboardBounds))
        // Panning onto the second artboard makes it current.
        session.viewport = Viewport(zoom: 1, center: CGPoint(x: 600, y: 100))
        session.updateCurrentArtboardFromView()
        #expect(session.shell.currentArtboard == 1)
    }

    @Test func artboardFittingIsUndoable() {
        let (doc, rect, _) = ShellTestSupport.document()
        let session = ShellTestSupport.session(doc)
        #expect(session.fitArtboardToSelectionReason != nil)
        session.selection.set([rect.id])
        #expect(session.fitArtboardToSelection())
        #expect(session.document.artboards[0].frame == session.document.visualBounds(of: [rect.id]))
        #expect(session.undoName == "Fit Artboard to Selected Art")
        #expect(session.fitArtboardToArtwork())
        #expect(session.document.artboards[0].frame == session.document.artworkBounds)
        session.undo(); session.undo()
        #expect(session.document.artboards[0].frame == doc.artboards[0].frame)
    }

    @Test func guidesAreAddedMovedAndRemovedAsSteps() throws {
        let (doc, _, _) = ShellTestSupport.document()
        let session = ShellTestSupport.session(doc)
        let id = session.addGuide(.vertical, at: 100)
        #expect(session.undoName == "Add Guide")
        // A drag moves it live, then commits once.
        session.moveGuide(id, to: 110, commit: false)
        session.moveGuide(id, to: 120, commit: false)
        session.moveGuide(id, to: 130, commit: true)
        #expect(session.document.guides.first?.position == 130)
        #expect(session.undoName == "Move Guide")
        // Hit testing in view space.
        let view = session.viewport.documentToView(CGPoint(x: 130, y: 50), viewSize: session.viewSize)
        #expect(session.guide(atView: view)?.id == id)
        session.shell.guidesLocked = true
        #expect(session.guide(atView: view) == nil)
        session.shell.guidesLocked = false
        session.removeGuide(id)
        #expect(session.document.guides.isEmpty)
        session.undo()
        #expect(session.document.guides.count == 1)
        session.clearGuides()
        #expect(session.document.guides.isEmpty && session.undoName == "Clear Guides")
    }
}
