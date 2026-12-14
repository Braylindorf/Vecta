// Overlay building blocks shared by the tools: selection outlines in layer colours, anchors and handles,
// bounding boxes.
import VectaCore

@MainActor
enum OverlayKit {
    /// Outlines drawn for at most this many selected objects; past it only the bounding box shows.
    static let outlineLimit = 2000

    static func layerColor(of id: NodeID, in document: Document) -> RGBAColor? {
        document.layer(containing: id)?.color
    }

    static func selectionStyle(for id: NodeID, in document: Document, width: Double = 1) -> OverlayStyle {
        OverlayStyle(.selection, color: layerColor(of: id, in: document), width: width)
    }

    /// The outline drawn for a selected or hovered object: a path's geometry, a text object's box, an image's
    /// frame, a group's members.
    static func outline(of node: Node) -> VectorPath {
        switch node.content {
        case .path(let p): return p.path
        case .group(let g):
            if g.isClipGroup, let clip = g.children.last { return outline(of: clip) }
            return g.children.filter(\.isVisible).reduce(VectorPath()) { $0 + outline(of: $1) }
        case .text(let t):
            // Type on a path shows its path.
            if case .onPath(let path, _) = t.frame { return path.applying(t.transform) }
            let layout = TextLayout.cached(for: t)
            // The box in the text's own space, placed by its transform, so rotated text shows a rotated box.
            var box = VectorPath.rect(layout.localBounds).applying(t.transform)
            if case .point = t.frame, let first = layout.lines.first {
                let a = first.origin.applying(t.transform)
                let b = CGPoint(x: first.origin.x + max(first.width, 1), y: first.origin.y).applying(t.transform)
                box = box + .line(from: a, to: b)
            }
            return box
        case .image(let i): return VectorPath.rect(CGRect(origin: .zero, size: i.size)).applying(i.transform)
        }
    }

    /// Outlines of the selected objects in their layer colours, with each one's live transform applied.
    static func selectionOutlines(_ ids: [NodeID], in document: Document,
                                  transform: ((NodeID) -> CGAffineTransform?)? = nil) -> [OverlayItem] {
        var out: [OverlayItem] = []
        for id in ids.prefix(outlineLimit) {
            guard let node = document.node(id) else { continue }
            var path = outline(of: node)
            if let t = transform?(id) { path = path.applying(t) }
            out.append(.path(path, selectionStyle(for: id, in: document)))
        }
        return out
    }

    /// The hover highlight: the object's outline, thicker.
    static func hover(_ id: NodeID?, in document: Document) -> [OverlayItem] {
        guard let id, let node = document.node(id) else { return [] }
        return [.path(outline(of: node), selectionStyle(for: id, in: document, width: 2))]
    }

    /// Anchors of a path (selected ones filled) and the handles of selected anchors and of the segments next to
    /// them.
    static func anchors(of path: VectorPath, selected: Set<AnchorIndex>, color: RGBAColor?,
                        showAllHandles: Bool = false) -> [OverlayItem] {
        var hollow: [CGPoint] = [], filled: [CGPoint] = [], controls: [CGPoint] = []
        var stems: [OverlayItem] = []
        for (s, sub) in path.subpaths.enumerated() {
            let n = sub.anchors.count
            for (a, anchor) in sub.anchors.enumerated() {
                let index = AnchorIndex(subpath: s, anchor: a)
                let isSelected = selected.contains(index)
                if isSelected { filled.append(anchor.point) } else { hollow.append(anchor.point) }
                // Handles show for selected anchors, and for the near side of their neighbours.
                let prevSelected = sub.isClosed || a > 0 ? selected.contains(AnchorIndex(subpath: s, anchor: (a - 1 + n) % n)) : false
                let nextSelected = sub.isClosed || a < n - 1 ? selected.contains(AnchorIndex(subpath: s, anchor: (a + 1) % n)) : false
                let showIn = showAllHandles || isSelected || prevSelected
                let showOut = showAllHandles || isSelected || nextSelected
                if showIn, anchor.hasHandleIn, sub.isClosed || a > 0 {
                    controls.append(anchor.handleIn)
                    stems.append(.line(from: anchor.point, to: anchor.handleIn, OverlayStyle(.handleLine, color: color)))
                }
                if showOut, anchor.hasHandleOut, sub.isClosed || a < n - 1 {
                    controls.append(anchor.handleOut)
                    stems.append(.line(from: anchor.point, to: anchor.handleOut, OverlayStyle(.handleLine, color: color)))
                }
            }
        }
        var out = stems
        if !controls.isEmpty { out.append(.handles(controls, .control, color: color)) }
        if !hollow.isEmpty { out.append(.handles(hollow, .anchor, color: color)) }
        if !filled.isEmpty { out.append(.handles(filled, .anchorSelected, color: color)) }
        return out
    }

    /// A bounding box with its eight handles.
    static func boundingBox(_ rect: CGRect, color: RGBAColor?, handles: Bool = true) -> [OverlayItem] {
        var out: [OverlayItem] = [.rect(rect, OverlayStyle(.selection, color: color))]
        if handles { out.append(.handles(BoxHandle.allCases.map { $0.point(in: rect) }, .bounds, color: color)) }
        return out
    }
}

/// The eight handles of a bounding box, clockwise from the top-left (y down).
@MainActor
enum BoxHandle: Int, CaseIterable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left

    func point(in r: CGRect) -> CGPoint {
        switch self {
        case .topLeft: CGPoint(x: r.minX, y: r.minY)
        case .top: CGPoint(x: r.midX, y: r.minY)
        case .topRight: CGPoint(x: r.maxX, y: r.minY)
        case .right: CGPoint(x: r.maxX, y: r.midY)
        case .bottomRight: CGPoint(x: r.maxX, y: r.maxY)
        case .bottom: CGPoint(x: r.midX, y: r.maxY)
        case .bottomLeft: CGPoint(x: r.minX, y: r.maxY)
        case .left: CGPoint(x: r.minX, y: r.midY)
        }
    }

    var opposite: BoxHandle { BoxHandle(rawValue: (rawValue + 4) % 8)! }
    var isCorner: Bool { rawValue.isMultiple(of: 2) }
    var affectsX: Bool { self != .top && self != .bottom }
    var affectsY: Bool { self != .left && self != .right }

    var cursor: ToolCursor {
        switch self {
        case .topLeft, .bottomRight: .resizeDiagonalDown
        case .topRight, .bottomLeft: .resizeDiagonalUp
        case .top, .bottom: .resizeVertical
        case .left, .right: .resizeHorizontal
        }
    }

    /// The handle under a view-space point, given the box in document space.
    static func hit(_ viewPoint: CGPoint, box: CGRect, context: any ToolContext) -> BoxHandle? {
        hit(viewPoint, frame: SelectionFrame(box: box, angle: 0), context: context)
    }

    /// The handle under a view-space point on a (possibly rotated) selection frame.
    static func hit(_ viewPoint: CGPoint, frame: SelectionFrame, context: any ToolContext) -> BoxHandle? {
        let toView = context.viewport.transform(viewSize: context.viewSize)
        let scale = Double(hypot(toView.a, toView.b))
        let width = frame.box.width * scale, height = frame.box.height * scale
        // Tiny objects drag by their body: their handles would cover it.
        guard hypot(width, height) >= 16 else { return nil }
        var best: (BoxHandle, Double)?
        for h in allCases {
            // Edge handles crowd the corners on a short edge.
            if !h.isCorner, (h.affectsX ? height : width) < 16 { continue }
            let d = ToolMath.distance(frame.point(h).applying(toView), viewPoint)
            if d <= ToolMath.handleRadius + 1, d < (best?.1 ?? .infinity) { best = (h, d) }
        }
        return best?.0
    }

    /// Whether a view point is in the rotation zone just outside a corner of the box.
    static func isRotateZone(_ viewPoint: CGPoint, box: CGRect, context: any ToolContext) -> Bool {
        isRotateZone(viewPoint, frame: SelectionFrame(box: box, angle: 0), context: context)
    }

    /// Whether a view point is in the rotation zone just outside a corner of a (possibly rotated) frame.
    static func isRotateZone(_ viewPoint: CGPoint, frame: SelectionFrame, context: any ToolContext) -> Bool {
        let toView = context.viewport.transform(viewSize: context.viewSize)
        let scale = Double(hypot(toView.a, toView.b))
        guard scale > 0 else { return false }
        // Inside the box (with a 2 view-point margin) is not the rotation zone.
        let local = viewPoint.applying(toView.inverted()).applying(frame.toLocal)
        let margin = 2 / scale
        guard !frame.box.insetBy(dx: -margin, dy: -margin).contains(local) else { return false }
        return frame.corners.contains { ToolMath.distance($0.applying(toView), viewPoint) <= 18 }
    }

    /// The scale that drags this handle (grabbed at `grab`) to `pointer`. Option scales about the centre, Shift
    /// keeps proportions.
    func scale(box: CGRect, grab: CGPoint, pointer: CGPoint, proportional: Bool, fromCenter: Bool) -> CGAffineTransform {
        let origin = fromCenter ? box.center : opposite.point(in: box)
        let handle = point(in: box)
        let p = pointer + (handle - grab)
        var sx = 1.0, sy = 1.0
        if affectsX, abs(handle.x - origin.x) > 1e-9 { sx = Double((p.x - origin.x) / (handle.x - origin.x)) }
        if affectsY, abs(handle.y - origin.y) > 1e-9 { sy = Double((p.y - origin.y) / (handle.y - origin.y)) }
        if proportional {
            if isCorner {
                let s = abs(sx) > abs(sy) ? sx : sy
                sx = s; sy = s
            } else if affectsX { sy = abs(sx) } else { sx = abs(sy) }
        }
        // Never collapse to zero: a flat object cannot be scaled back.
        if abs(sx) < 1e-4 { sx = sx < 0 ? -1e-4 : 1e-4 }
        if abs(sy) < 1e-4 { sy = sy < 0 ? -1e-4 : 1e-4 }
        return CGAffineTransform(scaleX: sx, y: sy).around(origin)
    }
}
