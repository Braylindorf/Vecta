// The Pen tool (P): click for corners, drag for smooth anchors, close, continue and join open paths, add and
// delete anchors on the selected path. The path being drawn lives in the document and is committed as one step
// when it is finished.
import VectaCore

@MainActor
final class PenTool: Tool {
    let id = ToolID.pen

    private struct Drawing {
        var node: NodeID
        var subpath: Int
        /// Whether this session created the node (an unfinished new path is removed if it has a single anchor).
        var isNew: Bool
        var anchorsAdded = 0
        /// Whether anything changed since drawing began or resumed.
        var edited = false
    }

    private enum Press {
        case none
        /// A new anchor was placed; dragging pulls out its handles.
        case placing(anchor: Int)
        /// Pressed on the last anchor: a click retracts its outgoing handle, a drag pulls out a new one.
        case lastAnchor(anchor: Int, dragged: Bool)
        /// Pressed on the first anchor: the path closed; dragging shapes the closing curve.
        case closing
        /// Pressed on the endpoint of another path: joined; dragging shapes the joining curve.
        case joined(anchor: Int)
        /// Option on an anchor of the selected path: Anchor Point behaviour.
        case converting(AnchorConvert)
    }

    private var drawing: Drawing?
    private var press = Press.none
    private var down: ToolEvent?
    private var lastDrag: ToolEvent?
    private var pointer: CGPoint?
    private var modifiers: ToolModifiers = []
    private var hoverCursor = ToolCursor.pen
    private var spaceDown = false
    /// While Space is held: the pointer and the anchor when it was pressed.
    private var spaceGrab: (pointer: CGPoint, anchor: Anchor)?
    private let snapper = Snapper()
    private var snapViewport: Viewport?

    var hasPendingEdit: Bool { drawing != nil }

    // MARK: Pointer

    func pointerDown(_ e: ToolEvent, _ context: any ToolContext) {
        down = e
        lastDrag = nil
        modifiers = e.modifiers
        press = .none
        let radius = ToolSupport.handleTolerance(context)

        if let d = drawing, let path = context.document.node(d.node)?.path, d.subpath < path.subpaths.count {
            if e.modifiers.contains(.command) { finish(context, deselect: true); return }
            let sub = path.subpaths[d.subpath]
            let last = sub.anchors.count - 1
            if sub.anchors.count >= 2, ToolMath.distance(sub.anchors[0].point, e.location) <= radius {
                update(context) { $0.subpaths[d.subpath].isClosed = true }
                press = .closing
                return
            }
            if last >= 0, ToolMath.distance(sub.anchors[last].point, e.location) <= radius {
                update(context) { p in
                    p.subpaths[d.subpath].anchors[last].handleOut = p.subpaths[d.subpath].anchors[last].point
                    p.subpaths[d.subpath].anchors[last].kind = .corner
                }
                press = .lastAnchor(anchor: last, dragged: false)
                return
            }
            if let end = joinableEndpoint(at: e.location, radius: radius, drawing: d, context), join(end, context) {
                return
            }
            let previous = sub.anchors.last?.point ?? e.location
            let p = e.modifiers.contains(.shift)
                ? ToolMath.constrain(e.location, from: previous, stepDegrees: ToolMath.constrainStep(context.options))
                : snapped(e.location, context)
            update(context) { $0.subpaths[d.subpath].anchors.append(Anchor(p)) }
            drawing?.anchorsAdded += 1
            press = .placing(anchor: last + 1)
            snapper.end()
            context.invalidateOverlay()
            return
        }

        // Not drawing: work on the selected paths first.
        let selected = PathPicking.selectedPaths(context)
        if let end = PathPicking.endpoint(at: e.location, radius: radius, among: selected), !e.modifiers.contains(.option) {
            continuePath(from: end, context)
            return
        }
        if let a = PathPicking.anchor(at: e.location, radius: radius, among: selected) {
            if e.modifiers.contains(.option), let path = context.document.node(a.node)?.path {
                press = .converting(AnchorConvert(node: a.node, index: a.index, original: path[a.index], handle: nil))
                return
            }
            deleteAnchor(a, context)
            return
        }
        if let s = PathPicking.segment(at: e.location, radius: ToolSupport.hitTolerance(context), among: selected) {
            addAnchor(s, context)
            return
        }
        startPath(at: e.modifiers.contains(.shift) ? e.location : snapped(e.location, context), context)
    }

    func pointerDragged(_ e: ToolEvent, _ context: any ToolContext) {
        guard let down else { return }
        lastDrag = e
        modifiers = e.modifiers
        pointer = e.location
        let isDrag = ToolMath.isDrag(from: down.viewLocation, to: e.viewLocation)
        guard let d = drawing else {
            if case .converting(var convert) = press, isDrag || convert.dragged {
                convert.drag(to: e.location, breakHandle: false, context)
                press = .converting(convert)
                context.invalidateOverlay()
            }
            return
        }
        guard isDrag || spaceGrab != nil || pressDragged else { return }
        let s = d.subpath
        let option = e.modifiers.contains(.option), shift = e.modifiers.contains(.shift)
        switch press {
        case .placing(let i), .lastAnchor(let i, _):
            if case .lastAnchor(let i, _) = press { press = .lastAnchor(anchor: i, dragged: true) }
            guard let current = context.document.node(d.node)?.path?.subpaths[s].anchors[i] else { return }
            if spaceDown {
                // Space held: move the anchor being placed instead of its handles.
                let grab = spaceGrab ?? (e.location, current)
                spaceGrab = grab
                let delta = e.location - grab.pointer
                update(context) { p in
                    var a = grab.anchor
                    PathEdit.translate(&a, by: delta)
                    p.subpaths[s].anchors[i] = a
                }
            } else {
                spaceGrab = nil
                var q = e.location
                if shift { q = ToolMath.constrain(q, from: current.point, stepDegrees: ToolMath.constrainStep(context.options)) }
                let isLast = { if case .lastAnchor = self.press { return true } else { return false } }()
                update(context) { p in
                    var a = p.subpaths[s].anchors[i]
                    a.handleOut = q
                    if option || isLast {
                        a.kind = .corner
                    } else {
                        a.kind = .smooth
                        a.handleIn = ToolMath.mirror(q, through: a.point)
                    }
                    p.subpaths[s].anchors[i] = a
                }
            }
        case .closing:
            update(context) { p in
                var a = p.subpaths[s].anchors[0]
                var q = e.location
                if shift { q = ToolMath.constrain(q, from: a.point, stepDegrees: ToolMath.constrainStep(context.options)) }
                a.handleIn = ToolMath.mirror(q, through: a.point)
                if !option { a.handleOut = q; a.kind = .smooth } else { a.kind = .corner }
                p.subpaths[s].anchors[0] = a
            }
        case .joined(let i):
            update(context) { p in
                var a = p.subpaths[s].anchors[i]
                a.handleIn = ToolMath.mirror(e.location, through: a.point)
                a.kind = .corner
                p.subpaths[s].anchors[i] = a
            }
        default:
            break
        }
        context.invalidateOverlay()
    }

    private var pressDragged: Bool {
        if case .lastAnchor(_, true) = press { return true }
        return false
    }

    func pointerUp(_ e: ToolEvent, _ context: any ToolContext) {
        defer { down = nil; lastDrag = nil; spaceGrab = nil; context.invalidateOverlay() }
        switch press {
        case .closing, .joined:
            press = .none
            finish(context, deselect: false)
        case .converting(let convert):
            press = .none
            if convert.finish(context) { context.commit("Convert Anchor Point") }
        default:
            press = .none
        }
    }

    func pointerMoved(_ e: ToolEvent, _ context: any ToolContext) {
        modifiers = e.modifiers
        let radius = ToolSupport.handleTolerance(context)
        var cursor = ToolCursor.pen
        if let d = drawing, let sub = context.document.node(d.node)?.path?.subpaths[ifValid: d.subpath] {
            if sub.anchors.count >= 2, ToolMath.distance(sub.anchors[0].point, e.location) <= radius {
                cursor = .penClose
                pointer = sub.anchors[0].point
            } else if let last = sub.anchors.last, ToolMath.distance(last.point, e.location) <= radius {
                cursor = .penConvert
                pointer = nil
            } else {
                if let end = joinableEndpoint(at: e.location, radius: radius, drawing: d, context),
                   let p = context.document.node(end.node)?.path?[end.index] {
                    cursor = .penContinue
                    pointer = p.point
                } else {
                    let previous = sub.anchors.last?.point ?? e.location
                    pointer = e.modifiers.contains(.shift)
                        ? ToolMath.constrain(e.location, from: previous, stepDegrees: ToolMath.constrainStep(context.options))
                        : snapped(e.location, context)
                }
            }
        } else {
            pointer = nil
            let selected = PathPicking.selectedPaths(context)
            if PathPicking.endpoint(at: e.location, radius: radius, among: selected) != nil, !e.modifiers.contains(.option) {
                cursor = .penContinue
            } else if PathPicking.anchor(at: e.location, radius: radius, among: selected) != nil {
                cursor = e.modifiers.contains(.option) ? .penConvert : .penRemove
            } else if PathPicking.segment(at: e.location, radius: ToolSupport.hitTolerance(context), among: selected) != nil {
                cursor = .penAdd
            } else {
                _ = snapped(e.location, context)
            }
        }
        hoverCursor = cursor
        context.invalidateOverlay()
    }

    func modifiersChanged(_ modifiers: ToolModifiers, _ context: any ToolContext) {
        self.modifiers = modifiers
        if let last = lastDrag { pointerDragged(ToolSupport.event(last, modifiers: modifiers), context) }
    }

    // MARK: Keys

    func keyDown(_ key: ToolKey, modifiers: ToolModifiers, _ context: any ToolContext) -> Bool {
        switch key {
        case .return, .escape:
            guard drawing != nil else { return false }
            finish(context, deselect: false)
            return true
        case .space:
            guard let d = drawing else { return false }
            if !spaceDown, spaceGrab == nil, let grab = lastDrag?.location ?? down?.location {
                switch press {
                case .placing(let i), .lastAnchor(let i, _):
                    if let anchor = context.document.node(d.node)?.path?.subpaths[ifValid: d.subpath]?.anchors[ifValid: i] {
                        spaceGrab = (grab, anchor)
                    }
                default: break
                }
            }
            spaceDown = true
            return true
        case .delete:
            guard let d = drawing, down == nil else { return false }
            // Backspace removes the last placed anchor; removing the only one abandons the new path.
            guard let sub = context.document.node(d.node)?.path?.subpaths[ifValid: d.subpath] else { return false }
            if sub.anchors.count <= 1 || d.anchorsAdded == 0 {
                cancel(context)
            } else {
                update(context) { $0.subpaths[d.subpath].anchors.removeLast() }
                drawing?.anchorsAdded -= 1
                if let sub = context.document.node(d.node)?.path?.subpaths[ifValid: d.subpath], let last = sub.anchors.indices.last {
                    update(context) { p in p.subpaths[d.subpath].anchors[last].handleOut = p.subpaths[d.subpath].anchors[last].point }
                }
            }
            context.invalidateOverlay()
            return true
        default:
            return false
        }
    }

    func keyUp(_ key: ToolKey, modifiers: ToolModifiers, _ context: any ToolContext) -> Bool {
        guard key == .space, spaceDown else { return false }
        spaceDown = false
        spaceGrab = nil
        return true
    }

    // MARK: Path lifecycle

    private func startPath(at p: CGPoint, _ context: any ToolContext) {
        let node = Node.path(VectorPath(Subpath(anchors: [Anchor(p)])), appearance: context.currentAppearance)
        guard context.insertOnTop(node) else { return }
        drawing = Drawing(node: node.id, subpath: 0, isNew: true, anchorsAdded: 1)
        press = .placing(anchor: 0)
        snapper.end()
        context.invalidateOverlay()
    }

    /// Makes the clicked endpoint the end of its subpath and keeps drawing from it.
    private func continuePath(from end: AnchorHit, _ context: any ToolContext) {
        guard let path = context.document.node(end.node)?.path else { return }
        if end.index.anchor == 0, path.subpaths[end.index.subpath].anchors.count > 1 {
            context.document.updateNode(end.node) { $0.pathContent?.path.subpaths[end.index.subpath] = path.subpaths[end.index.subpath].reversed() }
        }
        context.document.updateNode(end.node) { ToolSupport.dropLiveShape(&$0) }
        context.selection = Selection(nodes: [end.node])
        drawing = Drawing(node: end.node, subpath: end.index.subpath, isNew: false, anchorsAdded: 0)
        let last = (context.document.node(end.node)?.path?.subpaths[end.index.subpath].anchors.count ?? 1) - 1
        press = .lastAnchor(anchor: last, dragged: false)
        snapper.end()
        context.invalidateOverlay()
    }

    /// An endpoint of an open contour the path being drawn can join: in another object (a compound path too) or
    /// another contour of its own object.
    private func joinableEndpoint(at point: CGPoint, radius: Double, drawing d: Drawing,
                                  _ context: any ToolContext) -> AnchorHit? {
        var candidates = PathPicking.paths(near: point, radius: radius, context).filter { $0.id != d.node }
        if var own = context.document.node(d.node), var path = own.path, path.subpaths.count > 1 {
            // Hide the contour being drawn behind an empty stand-in so indices stay put.
            path.subpaths[d.subpath] = Subpath()
            own.pathContent?.path = path
            candidates.append(own)
        }
        return PathPicking.endpoint(at: point, radius: radius, among: candidates)
    }

    /// Connects the path being drawn to an endpoint of another open contour. Joining another object's only contour
    /// merges that object into the one being drawn; joining a contour of a compound path makes the drawn contour
    /// part of that compound path; joining another contour of the same path links the two.
    private func join(_ end: AnchorHit, _ context: any ToolContext) -> Bool {
        guard let d = drawing, let ours = context.document.node(d.node)?.path,
              let theirs = context.document.node(end.node)?.path,
              theirs.subpaths.indices.contains(end.index.subpath) else { return false }
        var target = theirs.subpaths[end.index.subpath]
        guard !target.isClosed, !target.anchors.isEmpty else { return false }
        if end.index.anchor != 0 { target = target.reversed() }
        // The clicked endpoint joins with its incoming handle retracted (a drag pulls it out) and keeps the
        // outgoing handle that shapes the other path's first segment.
        var meetingAnchor = target.anchors[0]
        meetingAnchor.handleIn = meetingAnchor.point
        meetingAnchor.kind = .corner
        let meeting = ours.subpaths[d.subpath].anchors.count
        let joined = Subpath(anchors: ours.subpaths[d.subpath].anchors + [meetingAnchor] + target.anchors.dropFirst(), isClosed: false)
        if end.node == d.node {
            update(context) { p in
                p.subpaths[d.subpath] = joined
                p.subpaths.remove(at: end.index.subpath)
            }
            if end.index.subpath < d.subpath { drawing?.subpath -= 1 }
        } else if theirs.subpaths.count == 1 {
            update(context) { $0.subpaths[d.subpath] = joined }
            context.document.removeNodes([end.node])
        } else {
            var merged = theirs
            merged.subpaths[end.index.subpath] = joined
            let result = merged
            context.document.updateNode(end.node) { n in n.pathContent?.path = result; ToolSupport.dropLiveShape(&n) }
            if ours.subpaths.count == 1 {
                context.document.removeNodes([d.node])
            } else {
                var rest = ours
                rest.subpaths.remove(at: d.subpath)
                let remaining = rest
                context.document.updateNode(d.node) { n in n.pathContent?.path = remaining; ToolSupport.dropLiveShape(&n) }
            }
            drawing = Drawing(node: end.node, subpath: end.index.subpath, isNew: false,
                              anchorsAdded: d.anchorsAdded, edited: true)
            context.selection = Selection(nodes: [end.node])
        }
        drawing?.anchorsAdded += 1
        press = .joined(anchor: meeting)
        return true
    }

    /// Commits the path being drawn (or drops it when it is a lone new anchor).
    private func finish(_ context: any ToolContext, deselect: Bool) {
        guard let d = drawing else { return }
        drawing = nil
        press = .none
        spaceGrab = nil
        snapper.end()
        let path = context.document.node(d.node)?.path
        let anchors = path?.subpaths[ifValid: d.subpath]?.anchors.count ?? 0
        if d.isNew, anchors < 2, (path?.subpaths.count ?? 0) <= 1 {
            context.document.removeNodes([d.node])
            ToolSupport.revert(context, keeping: deselect ? Selection() : context.selection)
        } else if !d.edited {
            ToolSupport.revert(context, keeping: deselect ? Selection() : Selection(nodes: [d.node]))
        } else {
            context.selection = deselect ? Selection() : Selection(nodes: [d.node])
            context.commit("Pen")
        }
        context.invalidateOverlay()
    }

    func finishPendingEdit(_ context: any ToolContext) { finish(context, deselect: false) }

    func cancel(_ context: any ToolContext) {
        guard drawing != nil || down != nil else { return }
        drawing = nil
        press = .none
        down = nil
        spaceGrab = nil
        snapper.end()
        ToolSupport.revert(context, keeping: context.selection)
        context.invalidateOverlay()
    }

    private func addAnchor(_ s: SegmentHit, _ context: any ToolContext) {
        var index = AnchorIndex(subpath: 0, anchor: 0)
        context.document.updateNode(s.node) { n in
            guard var p = n.path else { return }
            index = p.insertAnchor(at: s.location)
            n.pathContent?.path = p
            ToolSupport.dropLiveShape(&n)
        }
        context.selection.anchors[s.node] = [index]
        context.commit("Add Anchor Point")
        context.invalidateOverlay()
    }

    private func deleteAnchor(_ a: AnchorHit, _ context: any ToolContext) {
        guard let path = context.document.node(a.node)?.path else { return }
        // Deleting an anchor refits the curve across it, so the shape stays close to what it was.
        let kept = path.removingAnchor(at: a.index)
        if !kept.isEmpty {
            context.document.updateNode(a.node) { n in n.pathContent?.path = kept; ToolSupport.dropLiveShape(&n) }
            context.selection.anchors[a.node] = []
        } else {
            context.document.removeNodes([a.node])
            context.selection.remove(a.node)
        }
        context.commit("Delete Anchor Point")
        context.invalidateOverlay()
    }

    // MARK: Helpers

    private func update(_ context: any ToolContext, _ body: (inout VectorPath) -> Void) {
        guard let d = drawing else { return }
        drawing?.edited = true
        context.document.updateNode(d.node) { n in
            guard var p = n.path else { return }
            body(&p)
            n.pathContent?.path = p
            ToolSupport.dropLiveShape(&n)
        }
    }

    private func snapped(_ p: CGPoint, _ context: any ToolContext) -> CGPoint {
        if !snapper.isActive || snapViewport != context.viewport {
            var extra: [CGPoint] = []
            var excluded: Set<NodeID> = []
            if let d = drawing, let path = context.document.node(d.node)?.path {
                excluded.insert(d.node)
                extra = path.subpaths.flatMap { $0.anchors.map(\.point) }
            }
            snapper.begin(context, excluding: excluded, extraPoints: extra, near: p)
            snapViewport = context.viewport
        }
        // Angle guides run from the anchor the next segment starts at.
        let origin = drawing.flatMap { context.document.node($0.node)?.path?.subpaths[ifValid: $0.subpath]?.anchors.last?.point }
        return snapper.snap(p, from: origin).point
    }

    // MARK: Feedback

    func overlay(_ context: any ToolContext) -> [OverlayItem] {
        let document = context.document
        var items: [OverlayItem] = []
        let selected = PathPicking.selectedPaths(context).filter { $0.id != drawing?.node }
        for node in selected.prefix(OverlayKit.outlineLimit) {
            let color = OverlayKit.layerColor(of: node.id, in: document)
            items.append(.path(node.path ?? VectorPath(), OverlayStyle(.selection, color: color)))
            if let path = node.path { items += OverlayKit.anchors(of: path, selected: context.selection.anchors[node.id] ?? [], color: color) }
        }
        if let d = drawing, let path = document.node(d.node)?.path, let sub = path.subpaths[ifValid: d.subpath] {
            let color = OverlayKit.layerColor(of: d.node, in: document)
            items.append(.path(path, OverlayStyle(.selection, color: color)))
            let last = AnchorIndex(subpath: d.subpath, anchor: sub.anchors.count - 1)
            items += OverlayKit.anchors(of: path, selected: [last], color: color)
            if down == nil, !sub.isClosed, let p = pointer, let a = sub.anchors.last {
                let band = VectorPath(Subpath(anchors: [a, Anchor(p)]))
                items.append(.path(band, .preview))
            }
        }
        if case .converting(let convert) = press, let path = document.node(convert.node)?.path {
            items += OverlayKit.anchors(of: path, selected: [convert.index], color: OverlayKit.layerColor(of: convert.node, in: document))
        }
        items += snapper.overlay
        return items
    }

    func cursor(_ context: any ToolContext) -> ToolCursor {
        if down != nil { return drawing == nil ? .penConvert : .pen }
        return hoverCursor
    }
}

/// Anchor Point behaviour shared by the Anchor Point tool and Option with the Pen: a click on an anchor makes it
/// a corner, a drag from an anchor pulls out symmetric smooth handles, a drag on a handle moves just that handle.
struct AnchorConvert {
    var node: NodeID
    var index: AnchorIndex
    var original: Anchor
    /// Set when the press was on a handle rather than the anchor.
    var handle: HandleSide?
    var dragged = false

    @MainActor mutating func drag(to p: CGPoint, breakHandle: Bool, _ context: any ToolContext) {
        dragged = true
        var a = original
        if let side = handle {
            PathEdit.moveHandle(&a, side: side, to: p, breakLink: true)
        } else {
            a.kind = .smooth
            a.handleOut = p
            a.handleIn = ToolMath.mirror(p, through: a.point)
        }
        let i = index
        context.document.updateNode(node) { n in n.pathContent?.path[i] = a; ToolSupport.dropLiveShape(&n) }
    }

    /// Applies a click (retract both handles) when there was no drag. Returns whether the path changed.
    @MainActor func finish(_ context: any ToolContext) -> Bool {
        if !dragged {
            guard handle == nil, original.hasHandleIn || original.hasHandleOut || original.kind != .corner else { return false }
            var a = original
            a.handleIn = a.point; a.handleOut = a.point; a.kind = .corner
            let i = index
            context.document.updateNode(node) { n in n.pathContent?.path[i] = a; ToolSupport.dropLiveShape(&n) }
            return true
        }
        return context.document.node(node)?.path?[index] != original
    }
}

extension Array {
    subscript(ifValid index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
