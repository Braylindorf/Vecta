// Hand (H) and Zoom (Z): navigation only, never history.
import VectaCore

@MainActor
final class HandTool: Tool {
    let id = ToolID.hand
    private var last: CGPoint?

    func pointerDown(_ e: ToolEvent, _ context: any ToolContext) { last = e.viewLocation }

    func pointerDragged(_ e: ToolEvent, _ context: any ToolContext) {
        guard let last else { return }
        var viewport = context.viewport
        viewport.pan(by: e.viewLocation - last)
        context.viewport = viewport
        self.last = e.viewLocation
    }

    func pointerUp(_ e: ToolEvent, _ context: any ToolContext) { last = nil }
    func cancel(_ context: any ToolContext) { last = nil }
    func cursor(_ context: any ToolContext) -> ToolCursor { last == nil ? .hand : .closedHand }
}

@MainActor
final class ZoomTool: Tool {
    let id = ToolID.zoom
    private var down: ToolEvent?
    private var rect: CGRect?
    private var modifiers: ToolModifiers = []

    func pointerDown(_ e: ToolEvent, _ context: any ToolContext) {
        down = e
        rect = nil
        modifiers = e.modifiers
    }

    func pointerDragged(_ e: ToolEvent, _ context: any ToolContext) {
        guard let down else { return }
        modifiers = e.modifiers
        guard rect != nil || ToolMath.isDrag(from: down.viewLocation, to: e.viewLocation) else { return }
        rect = CGRect(from: down.location, to: e.location)
        context.invalidateOverlay()
    }

    func pointerUp(_ e: ToolEvent, _ context: any ToolContext) {
        defer { down = nil; rect = nil; context.invalidateOverlay() }
        guard let down else { return }
        var viewport = context.viewport
        if let rect, rect.width > 0, rect.height > 0 {
            // The marquee fills the window.
            viewport = Viewport.fit(rect, in: context.viewSize, padding: 0, maxZoom: Viewport.maxZoom)
        } else {
            let zoomIn = !e.modifiers.contains(.option)
            viewport.zoom(to: viewport.nextZoomStep(up: zoomIn), anchor: down.viewLocation, viewSize: context.viewSize)
        }
        context.viewport = viewport
    }

    func modifiersChanged(_ modifiers: ToolModifiers, _ context: any ToolContext) { self.modifiers = modifiers }
    func pointerMoved(_ e: ToolEvent, _ context: any ToolContext) { modifiers = e.modifiers }
    func cancel(_ context: any ToolContext) { down = nil; rect = nil; context.invalidateOverlay() }

    func overlay(_ context: any ToolContext) -> [OverlayItem] { rect.map { [.rect($0, .marquee)] } ?? [] }
    func cursor(_ context: any ToolContext) -> ToolCursor { modifiers.contains(.option) ? .zoomOut : .zoomIn }
}
