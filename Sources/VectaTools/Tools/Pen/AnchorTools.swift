// Add Anchor Point (+), Delete Anchor Point (-) and Anchor Point (Shift-C).
import VectaCore

/// Shared hover and overlay behaviour of the single-click anchor tools.
@MainActor
class AnchorEditingTool {
    var hovered: NodeID?

    func updateHover(_ e: ToolEvent, _ context: any ToolContext) {
        let near = PathPicking.paths(near: e.location, radius: ToolSupport.hitTolerance(context), context)
        let hit = PathPicking.segment(at: e.location, radius: ToolSupport.hitTolerance(context), among: near)?.node
            ?? PathPicking.anchor(at: e.location, radius: ToolSupport.handleTolerance(context), among: near)?.node
        if hit != hovered { hovered = hit; context.invalidateOverlay() }
    }

    /// Selected paths with their anchors, plus the hovered path's outline and anchors.
    func pathOverlay(_ context: any ToolContext, allHandles: Bool = false) -> [OverlayItem] {
        let document = context.document
        var items: [OverlayItem] = []
        var shown = PathPicking.selectedPaths(context)
        if let h = hovered, !shown.contains(where: { $0.id == h }), let node = document.node(h) { shown.append(node) }
        for node in shown.prefix(OverlayKit.outlineLimit) {
            guard let path = node.path else { continue }
            let color = OverlayKit.layerColor(of: node.id, in: document)
            items.append(.path(path, OverlayStyle(.selection, color: color, width: node.id == hovered ? 2 : 1)))
            items += OverlayKit.anchors(of: path, selected: context.selection.anchors[node.id] ?? [], color: color,
                                        showAllHandles: allHandles)
        }
        return items
    }
}

@MainActor
final class AddAnchorTool: AnchorEditingTool, Tool {
    let id = ToolID.addAnchor

    func pointerDown(_ e: ToolEvent, _ context: any ToolContext) {
        let radius = ToolSupport.hitTolerance(context)
        let candidates = PathPicking.selectedPaths(context) + PathPicking.paths(near: e.location, radius: radius, context)
        guard let s = PathPicking.segment(at: e.location, radius: radius, among: candidates) else { return }
        var index = AnchorIndex(subpath: 0, anchor: 0)
        context.document.updateNode(s.node) { n in
            guard var p = n.path else { return }
            index = p.insertAnchor(at: s.location)
            n.pathContent?.path = p
            ToolSupport.dropLiveShape(&n)
        }
        context.selection = Selection(nodes: [s.node], anchors: [s.node: [index]])
        context.commit("Add Anchor Point")
        context.invalidateOverlay()
    }

    func pointerMoved(_ e: ToolEvent, _ context: any ToolContext) { updateHover(e, context) }
    func overlay(_ context: any ToolContext) -> [OverlayItem] { pathOverlay(context) }
    func cursor(_ context: any ToolContext) -> ToolCursor { .penAdd }
}

@MainActor
final class DeleteAnchorTool: AnchorEditingTool, Tool {
    let id = ToolID.deleteAnchor

    func pointerDown(_ e: ToolEvent, _ context: any ToolContext) {
        let radius = ToolSupport.handleTolerance(context)
        guard let a = PathPicking.anchor(at: e.location, radius: radius, among: PathPicking.selectedPaths(context))
            ?? PathPicking.anchor(at: e.location, radius: radius, among: PathPicking.paths(near: e.location, radius: radius, context)),
            let path = context.document.node(a.node)?.path else { return }
        // Deleting an anchor refits the curve across it, so the shape stays close to what it was.
        let kept = path.removingAnchor(at: a.index)
        if !kept.isEmpty {
            context.document.updateNode(a.node) { n in n.pathContent?.path = kept; ToolSupport.dropLiveShape(&n) }
            context.selection = Selection(nodes: [a.node])
        } else {
            context.document.removeNodes([a.node])
            context.selection.remove(a.node)
        }
        context.commit("Delete Anchor Point")
        context.invalidateOverlay()
    }

    func pointerMoved(_ e: ToolEvent, _ context: any ToolContext) { updateHover(e, context) }
    func overlay(_ context: any ToolContext) -> [OverlayItem] { pathOverlay(context) }
    func cursor(_ context: any ToolContext) -> ToolCursor { .penRemove }
}

@MainActor
final class AnchorPointTool: AnchorEditingTool, Tool {
    let id = ToolID.anchorPoint
    private var convert: AnchorConvert?
    private var down: ToolEvent?

    func pointerDown(_ e: ToolEvent, _ context: any ToolContext) {
        down = e
        let radius = ToolSupport.handleTolerance(context)
        let selected = PathPicking.selectedPaths(context)
        if let h = PathPicking.handle(at: e.location, radius: radius, among: selected, selection: context.selection, allHandles: true),
           let anchor = context.document.node(h.node)?.path?[h.index] {
            convert = AnchorConvert(node: h.node, index: h.index, original: anchor, handle: h.side)
            return
        }
        let near = PathPicking.paths(near: e.location, radius: radius, context)
        if let a = PathPicking.anchor(at: e.location, radius: radius, among: selected) ?? PathPicking.anchor(at: e.location, radius: radius, among: near),
           let anchor = context.document.node(a.node)?.path?[a.index] {
            convert = AnchorConvert(node: a.node, index: a.index, original: anchor, handle: nil)
            if !context.selection.contains(a.node) { context.selection = Selection(nodes: [a.node]) }
        }
    }

    func pointerDragged(_ e: ToolEvent, _ context: any ToolContext) {
        guard let down, var c = convert, c.dragged || ToolMath.isDrag(from: down.viewLocation, to: e.viewLocation) else { return }
        var p = e.location
        if e.modifiers.contains(.shift) {
            p = ToolMath.constrain(p, from: c.original.point, stepDegrees: ToolMath.constrainStep(context.options))
        }
        c.drag(to: p, breakHandle: true, context)
        convert = c
        context.invalidateOverlay()
    }

    func pointerUp(_ e: ToolEvent, _ context: any ToolContext) {
        defer { convert = nil; down = nil; context.invalidateOverlay() }
        guard let c = convert else { return }
        if c.finish(context) { context.commit("Convert Anchor Point") }
    }

    func cancel(_ context: any ToolContext) {
        guard convert != nil else { return }
        convert = nil
        down = nil
        ToolSupport.revert(context, keeping: context.selection)
    }

    func keyDown(_ key: ToolKey, modifiers: ToolModifiers, _ context: any ToolContext) -> Bool {
        guard key == .escape, convert != nil else { return false }
        cancel(context)
        return true
    }

    func pointerMoved(_ e: ToolEvent, _ context: any ToolContext) { updateHover(e, context) }
    func overlay(_ context: any ToolContext) -> [OverlayItem] { pathOverlay(context, allHandles: true) }
    func cursor(_ context: any ToolContext) -> ToolCursor { .penConvert }
}
