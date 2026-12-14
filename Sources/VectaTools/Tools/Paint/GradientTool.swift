// The Gradient tool (G): drag across the selection to place its gradient (a solid fill becomes the last-used
// gradient, white to black at first, in the document's colours: no ink to 100% K in a CMYK document). The annotator on the key object's gradient has draggable start and end
// handles and stops: drag a stop along the line to move it, off the line to delete it, click the line to add one.
import VectaCore

@MainActor
final class GradientTool: Tool {
    let id = ToolID.gradient

    private enum Mode {
        case idle
        case placing(from: CGPoint, dragged: Bool)
        case endpoint(node: NodeID, isStart: Bool)
        case stop(node: NodeID, stops: [GradientStop], index: Int, added: Bool, removed: Bool)
    }

    private var mode = Mode.idle
    private var down: ToolEvent?
    /// The stops a solid fill converts to: the last gradient edited.
    private var lastStops = [GradientStop(offset: 0, color: .white), GradientStop(offset: 1, color: .black)]

    /// How far (view points) a stop must be dragged off the line to delete it.
    static let removeDistance = 30.0

    // MARK: Annotator

    /// The key selected object with a gradient top fill.
    private func annotated(_ context: any ToolContext) -> (node: NodeID, gradient: Gradient)? {
        for id in context.selection.nodes.reversed() {
            if let g = context.document.node(id)?.appearance.fill?.paint.gradient { return (id, g) }
        }
        return nil
    }

    private func stopPoint(_ g: Gradient, _ stop: GradientStop) -> CGPoint { g.start.mixed(with: g.end, stop.offset) }

    // MARK: Pointer

    func pointerDown(_ e: ToolEvent, _ context: any ToolContext) {
        down = e
        let radius = ToolSupport.handleTolerance(context)
        if let (node, g) = annotated(context) {
            if ToolMath.distance(g.start, e.location) <= radius { mode = .endpoint(node: node, isStart: true); return }
            if ToolMath.distance(g.end, e.location) <= radius { mode = .endpoint(node: node, isStart: false); return }
            if let i = g.stops.indices.min(by: { ToolMath.distance(stopPoint(g, g.stops[$0]), e.location) < ToolMath.distance(stopPoint(g, g.stops[$1]), e.location) }),
               ToolMath.distance(stopPoint(g, g.stops[i]), e.location) <= radius {
                mode = .stop(node: node, stops: g.stops, index: i, added: false, removed: false)
                return
            }
            let seg = CubicSegment(p0: g.start, c1: g.start, c2: g.end, p3: g.end).nearest(to: e.location)
            if seg.distance <= ToolSupport.hitTolerance(context), seg.t > 0, seg.t < 1 {
                var stops = g.stops
                // A blend of two ink colours needs its preview recomputed for this document.
                let stop = GradientStop(offset: seg.t, color: ToolSupport.conformed(g.color(at: seg.t), context))
                stops.append(stop)
                stops.sort { $0.offset < $1.offset }
                let index = stops.firstIndex(of: stop) ?? 0
                setGradient(node, context) { $0.stops = stops }
                mode = .stop(node: node, stops: stops, index: index, added: true, removed: false)
                return
            }
        }
        mode = .placing(from: e.location, dragged: false)
    }

    func pointerDragged(_ e: ToolEvent, _ context: any ToolContext) {
        guard let down else { return }
        switch mode {
        case .idle:
            return
        case .placing(let from, let dragged):
            guard dragged || ToolMath.isDrag(from: down.viewLocation, to: e.viewLocation) else { return }
            mode = .placing(from: from, dragged: true)
            var end = e.location
            if e.modifiers.contains(.shift) { end = ToolMath.constrain(end, from: from, stepDegrees: ToolMath.constrainStep(context.options)) }
            place(from: from, to: end, context)
        case .endpoint(let node, let isStart):
            var p = e.location
            if e.modifiers.contains(.shift), let g = context.document.node(node)?.appearance.fill?.paint.gradient {
                p = ToolMath.constrain(p, from: isStart ? g.end : g.start, stepDegrees: ToolMath.constrainStep(context.options))
            }
            setGradient(node, context) { g in if isStart { g.start = p } else { g.end = p } }
        case .stop(let node, let original, let index, let added, _):
            guard let g = context.document.node(node)?.appearance.fill?.paint.gradient, index < original.count else { return }
            let line = CubicSegment(p0: g.start, c1: g.start, c2: g.end, p3: g.end).nearest(to: e.location)
            let off = line.distance * context.viewport.zoom > Self.removeDistance && original.count > 2
            var stops = original
            var moving = stops.remove(at: index)
            if !off {
                moving.offset = clamp(line.t, 0, 1)
                stops.append(moving)
                stops.sort { $0.offset < $1.offset }
            }
            setGradient(node, context) { $0.stops = stops }
            mode = .stop(node: node, stops: original, index: index, added: added, removed: off)
        }
        context.invalidateOverlay()
    }

    func pointerUp(_ e: ToolEvent, _ context: any ToolContext) {
        defer { mode = .idle; down = nil; context.invalidateOverlay() }
        switch mode {
        case .placing(_, true):
            context.commit("Gradient")
        case .endpoint(let node, _):
            if context.document.node(node) != context.committedDocument.node(node) { context.commit("Gradient") }
        case .stop(let node, _, _, let added, let removed):
            if let g = context.document.node(node)?.appearance.fill?.paint.gradient { lastStops = g.stops }
            if removed { context.commit("Delete Gradient Stop") } else if added { context.commit("Add Gradient Stop") } else if context.document.node(node) != context.committedDocument.node(node) {
                context.commit("Move Gradient Stop")
            }
        default:
            break
        }
    }

    /// Gives every selected path and text object a gradient from `a` to `b`.
    private func place(from a: CGPoint, to b: CGPoint, _ context: any ToolContext) {
        var targets: [NodeID] = []
        func visit(_ node: Node) {
            switch node.content {
            case .group(let g): g.children.forEach(visit)
            case .path, .text: targets.append(node.id)
            case .image: break
            }
        }
        for id in context.selection.nodes where context.document.isEditable(id) {
            if let node = context.document.node(id) { visit(node) }
        }
        let fallback = lastStops.map { stop in
            var copy = stop
            copy.color = ToolSupport.conformed(stop.color, context)
            return copy
        }
        let white = Fill(.solid(ToolSupport.documentColor(.white, context)))
        context.document.updateNodes(targets) { node in
            var fill = node.appearance.fill ?? white
            var gradient = fill.paint.gradient ?? Gradient(stops: fallback, start: a, end: b)
            gradient.start = a
            gradient.end = b
            fill.paint = .gradient(gradient)
            node.appearance.fill = fill
        }
    }

    private func setGradient(_ node: NodeID, _ context: any ToolContext, _ body: (inout Gradient) -> Void) {
        context.document.updateNode(node) { n in
            guard var fill = n.appearance.fill, var g = fill.paint.gradient else { return }
            body(&g)
            fill.paint = .gradient(g)
            n.appearance.fill = fill
        }
    }

    func cancel(_ context: any ToolContext) {
        if case .idle = mode { return }
        mode = .idle
        down = nil
        ToolSupport.revert(context, keeping: context.selection)
        context.invalidateOverlay()
    }

    func keyDown(_ key: ToolKey, modifiers: ToolModifiers, _ context: any ToolContext) -> Bool {
        guard key == .escape, down != nil else { return false }
        cancel(context)
        return true
    }

    // MARK: Feedback

    func overlay(_ context: any ToolContext) -> [OverlayItem] {
        var items = OverlayKit.selectionOutlines(context.document.topLevel(context.selection.nodes), in: context.document)
        guard let (_, g) = annotated(context) else { return items }
        items.append(.line(from: g.start, to: g.end, OverlayStyle(.preview, width: 2)))
        if g.kind == .radial {
            let r = ToolMath.distance(g.start, g.end)
            items.append(.path(.ellipse(in: CGRect(x: g.start.x - r, y: g.start.y - r * g.aspectRatio, width: r * 2, height: r * 2 * g.aspectRatio)), OverlayStyle(.preview, isDashed: true)))
        }
        items.append(.handles([g.start], .pivot, color: nil))
        items.append(.handles([g.end], .bounds, color: nil))
        for stop in g.stops { items.append(.handles([stopPoint(g, stop)], .gradientStop, color: stop.color)) }
        return items
    }

    func cursor(_ context: any ToolContext) -> ToolCursor { .crosshair }
}
