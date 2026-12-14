// View commands (zoom, fit, actual size), artboard navigation and artboard fitting, guides and view toggles.
import AppKit
import VectaCore
import VectaTools

public extension EditorSession {
    // MARK: Viewport

    /// Moves the view, animated through the canvas when one is showing this document (and motion is allowed).
    func setViewport(_ target: Viewport, animated: Bool = true) {
        if animated, let canvas = shell.canvas { canvas.animateViewport(to: target) } else { viewport = target }
    }

    /// The view centre, in view coordinates.
    private var viewCenter: CGPoint { CGPoint(x: viewSize.width / 2, y: viewSize.height / 2) }

    /// Sets the zoom keeping `anchor` (view coordinates; the centre when nil) fixed.
    func setZoom(_ zoom: Double, anchor: CGPoint? = nil, animated: Bool = false) {
        var v = viewport
        v.zoom(to: zoom, anchor: anchor ?? viewCenter, viewSize: viewSize)
        setViewport(v, animated: animated)
    }

    var canZoomIn: Bool { viewport.zoom < Viewport.maxZoom * 0.999 }
    var canZoomOut: Bool { viewport.zoom > Viewport.minZoom * 1.001 }

    /// View ▸ Zoom In: the next of Illustrator's zoom steps.
    func zoomIn(at anchor: CGPoint? = nil) { setZoom(viewport.nextZoomStep(up: true), anchor: anchor, animated: true) }
    func zoomOut(at anchor: CGPoint? = nil) { setZoom(viewport.nextZoomStep(up: false), anchor: anchor, animated: true) }

    /// View ▸ Fit Artboard in Window: the current artboard.
    func fitArtboardInWindow() {
        guard let board = currentArtboardFrame else { fitAllInWindow(); return }
        setViewport(.fit(board, in: viewSize), animated: true)
    }

    /// View ▸ Fit All in Window: every artboard and all artwork.
    func fitAllInWindow() {
        let rect = document.artboardBounds.unionIgnoringNull(document.artworkBounds)
        guard !rect.isNull else { return }
        setViewport(.fit(rect, in: viewSize), animated: true)
    }

    /// View ▸ Actual Size: 100%, centred on the current artboard.
    func actualSize() {
        let center = currentArtboardFrame?.center ?? viewport.center
        setViewport(Viewport(zoom: 1, center: center), animated: true)
    }

    // MARK: Artboards

    var currentArtboardFrame: CGRect? {
        let boards = document.artboards
        guard !boards.isEmpty else { return nil }
        return boards[clamp(shell.currentArtboard, 0, boards.count - 1)].frame
    }

    /// Shows artboard `index` filling the window.
    func goToArtboard(_ index: Int) {
        let boards = document.artboards
        guard boards.indices.contains(index) else { return }
        if shell.currentArtboard != index { shell.currentArtboard = index }
        setViewport(.fit(boards[index].frame, in: viewSize), animated: true)
    }

    func goToNextArtboard() { goToArtboard(min(shell.currentArtboard + 1, document.artboards.count - 1)) }
    func goToPreviousArtboard() { goToArtboard(max(shell.currentArtboard - 1, 0)) }

    /// Keeps the current artboard in step with the view: the artboard under the view centre, when there is one.
    /// Writes the observed index only when it changes.
    func updateCurrentArtboardFromView() {
        let boards = document.artboards
        guard !boards.isEmpty else { return }
        let center = viewport.center
        var index = boards.lastIndex { $0.frame.contains(center) }
        if index == nil, shell.currentArtboard >= boards.count { index = boards.count - 1 }
        if let index, index != shell.currentArtboard { shell.currentArtboard = index }
    }

    /// Why Object ▸ Artboards ▸ Fit to Artwork Bounds can't run, or nil.
    var fitArtboardToArtworkReason: String? {
        guard !document.artboards.isEmpty else { return "The document has no artboards." }
        return document.artworkBounds.isNull ? "There is no visible artwork." : nil
    }
    var fitArtboardToSelectionReason: String? {
        guard !document.artboards.isEmpty else { return "The document has no artboards." }
        return selection.isEmpty ? "Select some artwork first." : nil
    }

    /// Object ▸ Artboards ▸ Fit to Artwork Bounds.
    @discardableResult
    func fitArtboardToArtwork() -> Bool {
        guard fitArtboardToArtworkReason == nil else { return false }
        return resizeCurrentArtboard(to: document.artworkBounds, name: "Fit Artboard to Artwork Bounds")
    }

    /// Object ▸ Artboards ▸ Fit to Selected Art.
    @discardableResult
    func fitArtboardToSelection() -> Bool {
        guard fitArtboardToSelectionReason == nil else { return false }
        return resizeCurrentArtboard(to: document.visualBounds(of: selection.nodes), name: "Fit Artboard to Selected Art")
    }

    private func resizeCurrentArtboard(to rect: CGRect, name: String) -> Bool {
        guard !rect.isNull, rect.width > 0, rect.height > 0 else { return false }
        let index = clamp(shell.currentArtboard, 0, document.artboards.count - 1)
        return perform(name) { doc, _ in
            guard doc.artboards[index].frame != rect else { return false }
            doc.artboards[index].frame = rect
            return true
        }
    }

    // MARK: Guides

    /// Adds a ruler guide as one history step.
    @discardableResult
    func addGuide(_ axis: Guide.Axis, at position: Double) -> NodeID {
        let guide = Guide(axis: axis, position: position)
        perform("Add Guide") { doc, _ in doc.guides.append(guide); return true }
        return guide.id
    }

    /// Moves a guide. While dragging (`commit` false) it edits the live document; the drop records one step.
    func moveGuide(_ id: NodeID, to position: Double, commit: Bool) {
        guard let i = document.guides.firstIndex(where: { $0.id == id }) else { return }
        if document.guides[i].position != position { document.guides[i].position = position }
        if commit, committedDocument.guides != document.guides { self.commit("Move Guide") }
    }

    /// Removes a guide (dragged back onto a ruler) as one history step.
    func removeGuide(_ id: NodeID) {
        perform("Delete Guide") { doc, _ in
            let before = doc.guides.count
            doc.guides.removeAll { $0.id == id }
            return doc.guides.count != before
        }
    }

    /// View ▸ Guides ▸ Clear Guides.
    func clearGuides() {
        perform("Clear Guides") { doc, _ in
            guard !doc.guides.isEmpty else { return false }
            doc.guides.removeAll()
            return true
        }
    }

    /// The guide within `tolerance` view points of a view location, when guides are shown and unlocked.
    func guide(atView point: CGPoint, tolerance: Double = 3) -> Guide? {
        guard showGuides, !shell.guidesLocked else { return nil }
        let d = viewport.viewToDocument(point, viewSize: viewSize)
        let reach = tolerance / viewport.zoom
        return document.guides.last { g in
            switch g.axis {
            case .horizontal: abs(g.position - d.y) <= reach
            case .vertical: abs(g.position - d.x) <= reach
            }
        }
    }

    // MARK: View toggles

    func toggleOutlineMode() { outlineMode.toggle() }
    func toggleSmartGuides() { options.smartGuides.toggle() }
    func toggleSnapToGrid() { options.snapToGrid.toggle() }
    func toggleSnapToPoint() { options.snapToPoint.toggle() }
    func toggleBoundingBox() { options.showBoundingBox.toggle() }
}
