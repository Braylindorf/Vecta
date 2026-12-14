// The Direct Selection tool (A): anchors, handles and segments of paths, through groups; corner-radius widgets
// on live rectangles (a drag sets all four corners; with Option, only the corner dragged).
import VectaCore

@MainActor
final class DirectSelectionTool: Tool {
    let id = ToolID.directSelection

    private enum Mode {
        case idle
        /// Pressed on an anchor (or a fill, which selects every anchor); a drag moves the selected anchors.
        case anchors(grab: CGPoint)
        case movingAnchors(originals: [NodeID: VectorPath], grab: CGPoint)
        case movingNodes(TransformDrag, bounds: CGRect)
        case handle(HandleHit, original: Anchor, dragging: Bool)
        case segment(node: NodeID, location: PathLocation, original: VectorPath, dragging: Bool)
        case widget(node: NodeID, frame: CGRect, rotation: Double, corner: Int, radii: [Double], dragging: Bool)
        case marquee(CGRect)
    }

    private var mode = Mode.idle
    private var down: ToolEvent?
    private var lastDrag: ToolEvent?
    private var selectionAtPress = Selection()
    private var hovered: NodeID?
    private var label: (text: String, at: CGPoint)?
    private let snapper = Snapper()

    // MARK: Pointer

    func pointerDown(_ e: ToolEvent, _ context: any ToolContext) {
        down = e
        lastDrag = nil
        label = nil
        hovered = nil
        selectionAtPress = context.selection
        let shift = e.modifiers.contains(.shift)
        let radius = ToolSupport.handleTolerance(context)
        let selectedPaths = PathPicking.selectedPaths(context)

        if let w = widgetHit(e.location, context) {
            mode = .widget(node: w.node, frame: w.frame, rotation: w.rotation, corner: w.corner, radii: w.radii, dragging: false)
            return
        }
        if let h = PathPicking.handle(at: e.location, radius: radius, among: selectedPaths, selection: context.selection),
           let anchor = context.document.node(h.node)?.path?[h.index] {
            mode = .handle(h, original: anchor, dragging: false)
            return
        }
        let nearby = PathPicking.paths(near: e.location, radius: radius, context)
        if let a = PathPicking.anchor(at: e.location, radius: radius, among: selectedPaths)
            ?? PathPicking.anchor(at: e.location, radius: radius, among: nearby) {
            var anchors = context.selection.anchors[a.node] ?? []
            if shift {
                if anchors.contains(a.index) { anchors.remove(a.index) } else { anchors.insert(a.index) }
                context.selection.add(a.node)
                context.selection.anchors[a.node] = anchors
            } else if !anchors.contains(a.index) {
                context.selection = Selection(nodes: [a.node], anchors: [a.node: [a.index]])
            }
            mode = .anchors(grab: context.document.node(a.node)?.path?[a.index].point ?? e.location)
            context.invalidateOverlay()
            return
        }
        if let s = PathPicking.segment(at: e.location, radius: ToolSupport.hitTolerance(context), among: nearby),
           let path = context.document.node(s.node)?.path {
            if shift { context.selection.add(s.node) } else if !context.selection.contains(s.node) || context.selection.hasAnchors {
                context.selection.set([s.node])
            }
            mode = .segment(node: s.node, location: s.location, original: path, dragging: false)
            context.invalidateOverlay()
            return
        }
        let index = SceneIndex.shared(for: context)
        if let hit = index.pick(at: e.location, tolerance: ToolSupport.hitTolerance(context), deep: true, in: context.document) {
            let all = context.document.node(hit)?.path.map { Set($0.anchorIndices) }
            if shift {
                if context.selection.contains(hit) { context.selection.remove(hit) } else {
                    context.selection.add(hit)
                    context.selection.anchors[hit] = all
                }
            } else if !context.selection.contains(hit) || context.selection.anchors[hit] != all {
                context.selection = Selection(nodes: [hit], anchors: all.map { [hit: $0] } ?? [:])
            }
            mode = context.selection.contains(hit) ? .anchors(grab: e.location) : .idle
            context.invalidateOverlay()
            return
        }
        if !shift { context.selection.clear() }
        mode = .marquee(CGRect(origin: e.location, size: .zero))
        context.invalidateOverlay()
    }

    func pointerDragged(_ e: ToolEvent, _ context: any ToolContext) {
        guard let down else { return }
        lastDrag = e
        let isDrag = ToolMath.isDrag(from: down.viewLocation, to: e.viewLocation)
        let shift = e.modifiers.contains(.shift)
        switch mode {
        case .idle:
            return
        case .anchors(let grab):
            guard isDrag else { return }
            startMovingAnchors(grab: grab, context)
            pointerDragged(e, context)
            return
        case .movingNodes(let drag, let bounds):
            var delta = e.location - down.location
            if shift { delta = ToolMath.constrain(delta, from: .zero, stepDegrees: ToolMath.constrainStep(context.options)) } else {
                delta = snapper.snapMove(bounds: bounds, grab: down.location, delta: delta)
            }
            drag.update(CGAffineTransform(translationX: delta.x, y: delta.y), context)
            label = (ToolMath.offsetLabel(delta, context.document.settings.units), e.location)
        case .movingAnchors(let originals, let grab):
            var target = grab + (e.location - down.location)
            if shift { target = ToolMath.constrain(target, from: grab, stepDegrees: ToolMath.constrainStep(context.options)) } else {
                target = snapper.snap(target, from: grab).point
            }
            let delta = target - grab
            for (id, original) in originals {
                let indices = context.selection.anchors[id] ?? []
                context.document.updateNode(id) { node in
                    var path = original
                    for i in indices where i.subpath < path.subpaths.count && i.anchor < path.subpaths[i.subpath].anchors.count {
                        PathEdit.translate(&path[i], by: delta)
                    }
                    node.pathContent?.path = path
                    ToolSupport.dropLiveShape(&node)
                }
            }
            label = (ToolMath.offsetLabel(delta, context.document.settings.units), e.location)
        case .handle(let h, let original, let dragging):
            guard dragging || isDrag else { return }
            if !dragging {
                snapper.begin(context, excluding: [h.node], near: down.location)
                mode = .handle(h, original: original, dragging: true)
            }
            var p = e.location
            if shift { p = ToolMath.constrain(p, from: original.point, stepDegrees: ToolMath.constrainStep(context.options)) } else {
                p = snapper.snap(p).point
            }
            var anchor = original
            PathEdit.moveHandle(&anchor, side: h.side, to: p, breakLink: e.modifiers.contains(.option))
            context.document.updateNode(h.node) { node in
                node.pathContent?.path[h.index] = anchor
                ToolSupport.dropLiveShape(&node)
            }
        case .segment(let node, let location, let original, let dragging):
            guard dragging || isDrag else { return }
            if !dragging { mode = .segment(node: node, location: location, original: original, dragging: true) }
            var path = original
            PathEdit.bend(&path, subpath: location.subpath, segment: location.segment, t: location.t, by: e.location - down.location)
            context.document.updateNode(node) { n in
                n.pathContent?.path = path
                ToolSupport.dropLiveShape(&n)
            }
        case .widget(let node, let frame, let rotation, let corner, let original, let dragging):
            guard dragging || isDrag else { return }
            if !dragging {
                mode = .widget(node: node, frame: frame, rotation: rotation, corner: corner, radii: original, dragging: true)
            }
            let local = e.location.applying(CGAffineTransform(rotationAngle: -rotation).around(frame.center))
            let c = Self.corners(frame)[corner], inward = Self.inward[corner]
            let r = clamp(Double((local.x - c.x) * inward.x + (local.y - c.y) * inward.y) / 2, 0, Double(min(frame.width, frame.height)) / 2)
            var radii = [r, r, r, r]
            if e.modifiers.contains(.option) {
                // Option: just this corner; the others keep the radii they had when the drag began.
                radii = (0..<4).map { $0 < original.count ? original[$0] : (original.first ?? 0) }
                radii[corner] = r
            }
            let shape = LiveShape.rectangle(frame: frame, cornerRadii: radii, rotation: rotation)
            context.document.updateNode(node) { n in
                n.pathContent?.path = shape.path
                n.pathContent?.liveShape = shape
            }
            label = ("Radius: \(ToolMath.format(r, context.document.settings.units))", e.location)
        case .marquee:
            mode = .marquee(CGRect(from: down.location, to: e.location))
        }
        context.invalidateOverlay()
    }

    private func startMovingAnchors(grab: CGPoint, _ context: any ToolContext) {
        let ids = context.selection.nodes.filter { context.document.isEditable($0) }
        // When every anchor of every affected path is selected the objects move whole, with a live transform.
        let whole = ids.allSatisfy { id in
            guard let path = context.document.node(id)?.path else { return true }
            return (context.selection.anchors[id] ?? []).count == path.anchorCount
        }
        if whole {
            let drag = TransformDrag(selection: ids, in: context.document)
            let bounds = drag.originals.reduce(CGRect.null) {
                $0.unionIgnoringNull(context.document.node($1).map { SceneIndex.bounds(of: $0).geometry } ?? .null)
            }
            snapper.begin(context, excluding: Set(drag.originals), near: grab)
            mode = .movingNodes(drag, bounds: bounds)
        } else {
            var originals: [NodeID: VectorPath] = [:]
            for id in ids where !(context.selection.anchors[id] ?? []).isEmpty {
                originals[id] = context.document.node(id)?.path
            }
            snapper.begin(context, excluding: Set(originals.keys), near: grab)
            mode = .movingAnchors(originals: originals, grab: grab)
        }
    }

    func pointerUp(_ e: ToolEvent, _ context: any ToolContext) {
        defer {
            mode = .idle; down = nil; lastDrag = nil; label = nil
            snapper.end()
            context.invalidateOverlay()
        }
        guard let down else { return }
        switch mode {
        case .movingNodes(let drag, _):
            if drag.bake(context, scaleStrokes: context.options.scaleStrokes) { context.commit("Move") }
        case .movingAnchors(let originals, _):
            if originals.contains(where: { context.document.node($0.key)?.path != $0.value }) { context.commit("Move") }
        case .handle(let h, let original, true):
            if context.document.node(h.node)?.path?[h.index] != original { context.commit("Move Handle") }
        case .segment(let node, _, let original, true):
            if context.document.node(node)?.path != original { context.commit("Reshape") }
        case .widget(let node, _, _, _, _, true):
            context.selection.add(node)
            context.commit("Corner Radius")
        case .marquee(let rect):
            guard ToolMath.isDrag(from: down.viewLocation, to: e.viewLocation) else { return }
            marqueeSelect(rect, add: e.modifiers.contains(.shift), context)
        default:
            break
        }
    }

    private func marqueeSelect(_ rect: CGRect, add: Bool, _ context: any ToolContext) {
        var selection = add ? selectionAtPress : Selection()
        for id in SceneIndex.shared(for: context).nodes(in: rect, deep: true, in: context.document) {
            guard let node = context.document.node(id) else { continue }
            if let path = node.path {
                let inside = Set(path.anchorIndices.filter { rect.contains(path[$0].point) })
                guard !inside.isEmpty else { continue }
                var anchors = selection.anchors[id] ?? []
                if add { anchors.formSymmetricDifference(inside) } else { anchors = inside }
                selection.add(id)
                selection.anchors[id] = anchors
            } else if rect.contains(SceneIndex.bounds(of: node).geometry) {
                if add { selection.toggle(id) } else { selection.add(id) }
            }
        }
        context.selection = selection
    }

    func pointerMoved(_ e: ToolEvent, _ context: any ToolContext) {
        let hit = SceneIndex.shared(for: context).pick(at: e.location, tolerance: ToolSupport.hitTolerance(context),
                                                      deep: true, in: context.document)
        let hover = hit.flatMap { context.selection.contains($0) ? nil : $0 }
        if hover != hovered { hovered = hover; context.invalidateOverlay() }
    }

    func modifiersChanged(_ modifiers: ToolModifiers, _ context: any ToolContext) {
        if let last = lastDrag { pointerDragged(ToolSupport.event(last, modifiers: modifiers), context) }
    }

    // MARK: Keys

    func keyDown(_ key: ToolKey, modifiers: ToolModifiers, _ context: any ToolContext) -> Bool {
        switch key {
        case .delete:
            guard case .idle = mode, context.selection.hasAnchors else { return false }
            deleteAnchors(context)
            return true
        case .up, .down, .left, .right:
            guard case .idle = mode, !context.selection.isEmpty else { return false }
            nudge(key, modifiers: modifiers, context)
            return true
        case .escape:
            if case .idle = mode { return false }
            cancel(context)
            return true
        default:
            return false
        }
    }

    /// Delete removes the selected anchors and keeps each path connected through its remaining anchors.
    private func deleteAnchors(_ context: any ToolContext) {
        var emptied: [NodeID] = []
        for (id, indices) in context.selection.anchors where !indices.isEmpty && context.document.isEditable(id) {
            guard let path = context.document.node(id)?.path else { continue }
            var kept = path
            kept.removeAnchors(indices)
            if !kept.isEmpty {
                context.document.updateNode(id) { n in n.pathContent?.path = kept; ToolSupport.dropLiveShape(&n) }
                context.selection.anchors[id] = []
            } else {
                emptied.append(id)
            }
        }
        context.document.removeNodes(emptied)
        for id in emptied { context.selection.remove(id) }
        context.commit("Delete")
        context.invalidateOverlay()
    }

    private func nudge(_ key: ToolKey, modifiers: ToolModifiers, _ context: any ToolContext) {
        let step = context.options.keyboardIncrement * (modifiers.contains(.shift) ? 10 : 1)
        let d: CGPoint = switch key {
        case .up: CGPoint(x: 0, y: -step)
        case .down: CGPoint(x: 0, y: step)
        case .left: CGPoint(x: -step, y: 0)
        default: CGPoint(x: step, y: 0)
        }
        for id in context.selection.nodes where context.document.isEditable(id) {
            let indices = context.selection.anchors[id] ?? []
            guard let node = context.document.node(id) else { continue }
            if let path = node.path, !indices.isEmpty, indices.count < path.anchorCount {
                var moved = path
                for i in indices { PathEdit.translate(&moved[i], by: d) }
                context.document.updateNode(id) { n in
                    n.pathContent?.path = moved
                    ToolSupport.dropLiveShape(&n)
                }
            } else {
                context.document.updateNode(id) { $0.apply(CGAffineTransform(translationX: d.x, y: d.y)) }
            }
        }
        context.commit("Move")
        context.invalidateOverlay()
    }

    func cancel(_ context: any ToolContext) {
        switch mode {
        case .movingNodes(let drag, _):
            drag.discard(context)
            ToolSupport.revert(context, keeping: selectionAtPress)
        case .movingAnchors, .handle(_, _, true), .segment(_, _, _, true), .widget(_, _, _, _, _, true):
            ToolSupport.revert(context, keeping: context.selection)
        case .marquee:
            context.selection = selectionAtPress
        default:
            break
        }
        mode = .idle; down = nil; lastDrag = nil; label = nil
        snapper.end()
        context.invalidateOverlay()
    }

    func deactivate(_ context: any ToolContext) {
        if case .idle = mode {} else { cancel(context) }
        hovered = nil
    }

    // MARK: Corner widgets

    private static let inward = [CGPoint(x: 1, y: 1), CGPoint(x: -1, y: 1), CGPoint(x: -1, y: -1), CGPoint(x: 1, y: -1)]
    private static func corners(_ r: CGRect) -> [CGPoint] {
        [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
    }

    /// Widget positions on the single selected live rectangle, if it is large enough on screen to show them.
    private func widgets(_ context: any ToolContext) -> (node: NodeID, frame: CGRect, rotation: Double, radii: [Double], points: [CGPoint])? {
        guard context.selection.count == 1, let id = context.selection.nodes.first, context.document.isEditable(id),
              case .rectangle(let frame, let radii, let rotation)? = context.document.node(id)?.pathContent?.liveShape,
              min(frame.width, frame.height) * context.viewport.zoom >= 40 else { return nil }
        let limit = Double(min(frame.width, frame.height)) / 2
        let minimum = min(16 * context.pointsPerPixel, limit)
        let t = CGAffineTransform(rotationAngle: rotation).around(frame.center)
        let points = Self.corners(frame).enumerated().map { i, c in
            let inset = clamp(max(i < radii.count ? radii[i] : 0, minimum), 0, limit)
            return (c + Self.inward[i] * inset).applying(t)
        }
        return (id, frame, rotation, radii, points)
    }

    private func widgetHit(_ p: CGPoint, _ context: any ToolContext) -> (node: NodeID, frame: CGRect, rotation: Double, radii: [Double], corner: Int)? {
        guard let w = widgets(context) else { return nil }
        let radius = ToolSupport.handleTolerance(context)
        guard let i = w.points.indices.min(by: { ToolMath.distance(w.points[$0], p) < ToolMath.distance(w.points[$1], p) }),
              ToolMath.distance(w.points[i], p) <= radius else { return nil }
        return (w.node, w.frame, w.rotation, w.radii, i)
    }

    // MARK: Feedback

    func overlay(_ context: any ToolContext) -> [OverlayItem] {
        let document = context.document
        var items = OverlayKit.hover(hovered, in: document)
        if case .movingNodes(let drag, _) = mode {
            let t = drag.transform
            items += OverlayKit.selectionOutlines(drag.targets, in: document) { _ in t }
        } else {
            for id in context.selection.nodes.prefix(OverlayKit.outlineLimit) {
                guard let node = document.node(id) else { continue }
                let color = OverlayKit.layerColor(of: id, in: document)
                items.append(.path(OverlayKit.outline(of: node), OverlayStyle(.selection, color: color)))
                func anchors(_ n: Node) {
                    if let path = n.path {
                        items += OverlayKit.anchors(of: path, selected: context.selection.anchors[n.id] ?? [], color: color)
                    } else { n.children.forEach(anchors) }
                }
                anchors(node)
            }
        }
        if let w = widgets(context) {
            items.append(.handles(w.points, .widget, color: OverlayKit.layerColor(of: w.node, in: document)))
        }
        if case .marquee(let rect) = mode, rect.width > 0 || rect.height > 0 { items.append(.rect(rect, .marquee)) }
        items += snapper.overlay
        if let label { items.append(.label(label.text, at: label.at)) }
        return items
    }

    func cursor(_ context: any ToolContext) -> ToolCursor { .directArrow }
}
