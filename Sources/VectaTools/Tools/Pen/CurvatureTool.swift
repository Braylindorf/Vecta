// The Curvature tool (Shift-~): click points and the curve flows smoothly through them; double-click makes a
// corner; drag a point to move it with the curve following; click a segment of the selected path to add a point.
import VectaCore

@MainActor
final class CurvatureTool: Tool {
    let id = ToolID.curvature

    private struct Drawing {
        var node: NodeID
        var points: [CGPoint]
        var corners: Set<Int> = []
    }

    private enum Press {
        case none
        /// Dragging a point of the path being drawn.
        case drawingPoint(Int)
        /// Dragging an anchor of a selected path.
        case editing(node: NodeID, index: AnchorIndex, original: VectorPath, dragged: Bool)
    }

    private var drawing: Drawing?
    private var press = Press.none
    private var down: ToolEvent?
    private var pointer: CGPoint?
    private let snapper = Snapper()

    var hasPendingEdit: Bool { drawing != nil }

    // MARK: The curve rule

    /// Anchors for a curve through `points`: smooth anchors take handles along the line joining their neighbours,
    /// a third of each neighbouring chord long; corners have no handles; open ends aim at their neighbour's handle.
    static func subpath(through points: [CGPoint], corners: Set<Int>, closed: Bool) -> Subpath {
        var anchors = points.map { Anchor($0) }
        let n = points.count
        guard n >= 2 else { return Subpath(anchors: anchors, isClosed: closed) }
        for i in 0..<n where !corners.contains(i) {
            guard closed || (i > 0 && i < n - 1) else { continue }
            smooth(&anchors, at: i, closed: closed)
        }
        if !closed, n >= 3 {
            if !corners.contains(0) {
                anchors[0].handleOut = anchors[0].point.mixed(with: anchors[1].handleIn, 0.5)
            }
            if !corners.contains(n - 1) {
                anchors[n - 1].handleIn = anchors[n - 1].point.mixed(with: anchors[n - 2].handleOut, 0.5)
            }
        }
        return Subpath(anchors: anchors, isClosed: closed)
    }

    /// Gives anchor `i` smooth handles from its neighbours' positions.
    static func smooth(_ anchors: inout [Anchor], at i: Int, closed: Bool) {
        let n = anchors.count
        guard n >= 3 || (closed && n >= 2) else { return }
        guard closed || (i > 0 && i < n - 1) else { return }
        let p = anchors[i].point, prev = anchors[(i - 1 + n) % n].point, next = anchors[(i + 1) % n].point
        let dir = next - prev
        let length = Double(dir.length)
        guard length > 1e-9 else { return }
        let unit = dir / length
        anchors[i].handleIn = p - unit * (ToolMath.distance(p, prev) / 3)
        anchors[i].handleOut = p + unit * (ToolMath.distance(p, next) / 3)
        anchors[i].kind = .smooth
    }

    // MARK: Pointer

    func pointerDown(_ e: ToolEvent, _ context: any ToolContext) {
        down = e
        press = .none
        let radius = ToolSupport.handleTolerance(context)
        if var d = drawing {
            if let i = d.points.indices.min(by: { ToolMath.distance(d.points[$0], e.location) < ToolMath.distance(d.points[$1], e.location) }),
               ToolMath.distance(d.points[i], e.location) <= radius {
                if e.clickCount >= 2 {
                    if d.corners.contains(i) { d.corners.remove(i) } else { d.corners.insert(i) }
                    drawing = d
                    rebuild(context)
                } else if i == 0, d.points.count >= 3 {
                    finish(context, closed: true)
                } else {
                    press = .drawingPoint(i)
                }
                return
            }
            d.points.append(snapper.isActive ? snapper.snap(e.location).point : e.location)
            drawing = d
            rebuild(context)
            press = .drawingPoint(d.points.count - 1)
            return
        }
        let selected = PathPicking.selectedPaths(context)
        if let a = PathPicking.anchor(at: e.location, radius: radius, among: selected), let path = context.document.node(a.node)?.path {
            if e.clickCount >= 2 {
                toggleCorner(a, path: path, context)
            } else {
                press = .editing(node: a.node, index: a.index, original: path, dragged: false)
            }
            return
        }
        if let s = PathPicking.segment(at: e.location, radius: ToolSupport.hitTolerance(context), among: selected),
           var path = context.document.node(s.node)?.path {
            let index = path.insertAnchor(at: s.location)
            var anchors = path.subpaths[index.subpath].anchors
            Self.smooth(&anchors, at: index.anchor, closed: path.subpaths[index.subpath].isClosed)
            path.subpaths[index.subpath].anchors = anchors
            let original = context.document.node(s.node)!.path!
            context.document.updateNode(s.node) { n in n.pathContent?.path = path; ToolSupport.dropLiveShape(&n) }
            context.selection = Selection(nodes: [s.node], anchors: [s.node: [index]])
            press = .editing(node: s.node, index: index, original: original, dragged: true)
            return
        }
        // Start a new curve.
        snapper.begin(context, near: e.location)
        let start = snapper.snap(e.location).point
        let node = Node.path(VectorPath(Subpath(anchors: [Anchor(start)])), appearance: context.currentAppearance)
        guard context.insertOnTop(node) else { return }
        drawing = Drawing(node: node.id, points: [start])
        press = .drawingPoint(0)
        context.invalidateOverlay()
    }

    func pointerDragged(_ e: ToolEvent, _ context: any ToolContext) {
        guard let down else { return }
        let isDrag = ToolMath.isDrag(from: down.viewLocation, to: e.viewLocation)
        switch press {
        case .drawingPoint(let i):
            guard isDrag, var d = drawing else { return }
            d.points[i] = snapper.isActive ? snapper.snap(e.location).point : e.location
            drawing = d
            rebuild(context)
        case .editing(let node, let index, let original, let dragged):
            guard dragged || isDrag else { return }
            press = .editing(node: node, index: index, original: original, dragged: true)
            var path = original
            let delta = e.location - down.location
            var anchors = path.subpaths[index.subpath].anchors
            let closed = path.subpaths[index.subpath].isClosed
            PathEdit.translate(&anchors[index.anchor], by: delta)
            let n = anchors.count
            for j in [index.anchor - 1, index.anchor, index.anchor + 1] {
                let k = closed ? (j + n) % n : j
                guard k >= 0, k < n, anchors[k].kind == .smooth else { continue }
                Self.smooth(&anchors, at: k, closed: closed)
            }
            path.subpaths[index.subpath].anchors = anchors
            context.document.updateNode(node) { n in n.pathContent?.path = path; ToolSupport.dropLiveShape(&n) }
        case .none:
            return
        }
        context.invalidateOverlay()
    }

    func pointerUp(_ e: ToolEvent, _ context: any ToolContext) {
        defer { down = nil; press = .none; context.invalidateOverlay() }
        if case .editing(let node, _, let original, _) = press, context.document.node(node)?.path != original {
            context.commit("Curvature")
        }
    }

    func pointerMoved(_ e: ToolEvent, _ context: any ToolContext) {
        guard drawing != nil else { return }
        pointer = snapper.isActive ? snapper.snap(e.location).point : e.location
        context.invalidateOverlay()
    }

    private func toggleCorner(_ a: AnchorHit, path: VectorPath, _ context: any ToolContext) {
        var p = path
        var anchors = p.subpaths[a.index.subpath].anchors
        if anchors[a.index.anchor].kind == .smooth {
            anchors[a.index.anchor].kind = .corner
            anchors[a.index.anchor].handleIn = anchors[a.index.anchor].point
            anchors[a.index.anchor].handleOut = anchors[a.index.anchor].point
        } else {
            Self.smooth(&anchors, at: a.index.anchor, closed: p.subpaths[a.index.subpath].isClosed)
        }
        p.subpaths[a.index.subpath].anchors = anchors
        context.document.updateNode(a.node) { n in n.pathContent?.path = p; ToolSupport.dropLiveShape(&n) }
        context.commit("Curvature")
    }

    // MARK: Keys and lifecycle

    func keyDown(_ key: ToolKey, modifiers: ToolModifiers, _ context: any ToolContext) -> Bool {
        switch key {
        case .return, .escape:
            guard drawing != nil else { return false }
            finish(context, closed: false)
            return true
        case .delete:
            guard var d = drawing, down == nil else { return false }
            d.points.removeLast()
            if d.points.isEmpty { cancel(context); return true }
            d.corners = d.corners.filter { $0 < d.points.count }
            drawing = d
            rebuild(context)
            return true
        default:
            return false
        }
    }

    private func rebuild(_ context: any ToolContext, closed: Bool = false) {
        guard let d = drawing else { return }
        let sub = Self.subpath(through: d.points, corners: d.corners, closed: closed)
        context.document.updateNode(d.node) { $0.pathContent?.path = VectorPath(sub) }
        context.invalidateOverlay()
    }

    private func finish(_ context: any ToolContext, closed: Bool) {
        guard let d = drawing else { return }
        if closed { rebuild(context, closed: true) }
        drawing = nil
        pointer = nil
        snapper.end()
        if d.points.count < 2 {
            context.document.removeNodes([d.node])
            ToolSupport.revert(context, keeping: Selection())
        } else {
            context.selection = Selection(nodes: [d.node])
            context.commit("Curvature")
        }
        context.invalidateOverlay()
    }

    func finishPendingEdit(_ context: any ToolContext) { finish(context, closed: false) }

    func cancel(_ context: any ToolContext) {
        let editing: Bool = if case .editing = press { true } else { false }
        guard drawing != nil || editing else { return }
        drawing = nil
        press = .none
        down = nil
        pointer = nil
        snapper.end()
        ToolSupport.revert(context, keeping: context.selection)
        context.invalidateOverlay()
    }

    // MARK: Feedback

    func overlay(_ context: any ToolContext) -> [OverlayItem] {
        let document = context.document
        var items: [OverlayItem] = []
        for node in PathPicking.selectedPaths(context).prefix(OverlayKit.outlineLimit) where node.id != drawing?.node {
            guard let path = node.path else { continue }
            let color = OverlayKit.layerColor(of: node.id, in: document)
            items.append(.path(path, OverlayStyle(.selection, color: color)))
            items += OverlayKit.anchors(of: path, selected: context.selection.anchors[node.id] ?? [], color: color)
        }
        if let d = drawing {
            let color = OverlayKit.layerColor(of: d.node, in: document)
            if down == nil, let p = pointer {
                items.append(.path(VectorPath(Self.subpath(through: d.points + [p], corners: d.corners, closed: false)), .preview))
            }
            if let path = document.node(d.node)?.path {
                items.append(.path(path, OverlayStyle(.selection, color: color)))
                items.append(.handles(d.points, .anchor, color: color))
            }
        }
        items += snapper.overlay
        return items
    }

    func cursor(_ context: any ToolContext) -> ToolCursor { .pen }
}
