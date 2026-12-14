// Finding anchors, handles and segments of paths under the pointer, for the path-editing tools.
import VectaCore

enum HandleSide: Sendable, Equatable { case handleIn, handleOut }

struct AnchorHit: Equatable {
    var node: NodeID
    var index: AnchorIndex
}

struct HandleHit: Equatable {
    var node: NodeID
    var index: AnchorIndex
    var side: HandleSide
}

struct SegmentHit {
    var node: NodeID
    var location: PathLocation
}

@MainActor
enum PathPicking {
    /// Editable path nodes (descending into groups) whose outline might be within `radius` of `point`,
    /// front to back.
    static func paths(near point: CGPoint, radius: Double, _ context: any ToolContext) -> [Node] {
        let index = SceneIndex.shared(for: context)
        var out: [Node] = []
        func visit(_ node: Node) {
            guard node.isVisible, !node.isLocked else { return }
            switch node.content {
            case .group(let g):
                for child in g.children.reversed() { visit(child) }
            case .path(let p):
                let reach = radius + node.appearance.outset
                if p.path.controlBounds.insetBy(dx: -reach, dy: -reach).contains(point) { out.append(node) }
            default: break
            }
        }
        for i in index.candidates(near: point, radius: radius) {
            if let node = context.document.node(index.entries[i].id) { visit(node) }
        }
        return out
    }

    /// Editable path nodes (descending into groups) whose control bounds meet `rect`, back to front.
    static func paths(intersecting rect: CGRect, _ context: any ToolContext) -> [Node] {
        let index = SceneIndex.shared(for: context)
        var out: [Node] = []
        func visit(_ node: Node) {
            guard node.isVisible, !node.isLocked else { return }
            switch node.content {
            case .group(let g): g.children.forEach(visit)
            case .path(let p): if p.path.controlBounds.insetBy(dx: -0.5, dy: -0.5).intersects(rect) { out.append(node) }
            default: break
            }
        }
        for i in index.candidates(in: rect) {
            if let node = context.document.node(index.entries[i].id) { visit(node) }
        }
        return out
    }

    /// The path nodes among `ids` (descending into selected groups) that can be edited.
    static func selectedPaths(_ context: any ToolContext) -> [Node] {
        var out: [Node] = []
        func visit(_ node: Node) {
            guard node.isVisible, !node.isLocked else { return }
            if case .group(let g) = node.content { g.children.forEach(visit) } else if node.pathContent != nil { out.append(node) }
        }
        for id in context.selection.nodes where context.document.isEditable(id) {
            if let node = context.document.node(id) { visit(node) }
        }
        return out
    }

    /// The anchor nearest `point` within `radius` among `nodes`.
    static func anchor(at point: CGPoint, radius: Double, among nodes: [Node]) -> AnchorHit? {
        var best: (AnchorHit, Double)?
        for node in nodes {
            guard let path = node.path else { continue }
            for (s, sub) in path.subpaths.enumerated() {
                for (a, anchor) in sub.anchors.enumerated() {
                    let d = ToolMath.distance(anchor.point, point)
                    if d <= radius, d < (best?.1 ?? .infinity) {
                        best = (AnchorHit(node: node.id, index: AnchorIndex(subpath: s, anchor: a)), d)
                    }
                }
            }
        }
        return best?.0
    }

    /// The visible handle nearest `point` within `radius`: handles of selected anchors and of their neighbours'
    /// near sides (what the overlay draws).
    static func handle(at point: CGPoint, radius: Double, among nodes: [Node], selection: Selection,
                       allHandles: Bool = false) -> HandleHit? {
        var best: (HandleHit, Double)?
        for node in nodes {
            guard let path = node.path else { continue }
            let selected = selection.anchors[node.id] ?? []
            for (s, sub) in path.subpaths.enumerated() {
                let n = sub.anchors.count
                for (a, anchor) in sub.anchors.enumerated() {
                    let index = AnchorIndex(subpath: s, anchor: a)
                    let isSelected = selected.contains(index)
                    let prev = (sub.isClosed || a > 0) && selected.contains(AnchorIndex(subpath: s, anchor: (a - 1 + n) % n))
                    let next = (sub.isClosed || a < n - 1) && selected.contains(AnchorIndex(subpath: s, anchor: (a + 1) % n))
                    if allHandles || isSelected || prev, anchor.hasHandleIn, sub.isClosed || a > 0 {
                        let d = ToolMath.distance(anchor.handleIn, point)
                        if d <= radius, d < (best?.1 ?? .infinity) { best = (HandleHit(node: node.id, index: index, side: .handleIn), d) }
                    }
                    if allHandles || isSelected || next, anchor.hasHandleOut, sub.isClosed || a < n - 1 {
                        let d = ToolMath.distance(anchor.handleOut, point)
                        if d <= radius, d < (best?.1 ?? .infinity) { best = (HandleHit(node: node.id, index: index, side: .handleOut), d) }
                    }
                }
            }
        }
        return best?.0
    }

    /// The outline location nearest `point` within `radius` among `nodes`.
    static func segment(at point: CGPoint, radius: Double, among nodes: [Node]) -> SegmentHit? {
        var best: SegmentHit?
        for node in nodes {
            guard let path = node.path, path.controlBounds.insetBy(dx: -radius, dy: -radius).contains(point),
                  let location = path.nearestLocation(to: point), location.distance <= radius,
                  path.subpaths[location.subpath].segmentCount > 0 else { continue }
            if best == nil || location.distance < best!.location.distance { best = SegmentHit(node: node.id, location: location) }
        }
        return best
    }

    /// An endpoint of an open subpath within `radius` of `point`.
    static func endpoint(at point: CGPoint, radius: Double, among nodes: [Node]) -> AnchorHit? {
        var best: (AnchorHit, Double)?
        for node in nodes {
            guard let path = node.path else { continue }
            for (s, sub) in path.subpaths.enumerated() where !sub.isClosed && !sub.anchors.isEmpty {
                for a in Set([0, sub.anchors.count - 1]) {
                    let d = ToolMath.distance(sub.anchors[a].point, point)
                    if d <= radius, d < (best?.1 ?? .infinity) { best = (AnchorHit(node: node.id, index: AnchorIndex(subpath: s, anchor: a)), d) }
                }
            }
        }
        return best?.0
    }
}

/// Path edits the tools share.
enum PathEdit {
    /// Moves a handle; a smooth anchor turns its opposite handle to stay collinear (keeping that handle's length)
    /// unless `breakLink`, which makes the anchor a corner.
    static func moveHandle(_ anchor: inout Anchor, side: HandleSide, to p: CGPoint, breakLink: Bool) {
        if breakLink { anchor.kind = .corner }
        switch side {
        case .handleIn:
            anchor.handleIn = p
            if anchor.kind == .smooth, anchor.hasHandleOut {
                anchor.handleOut = ToolMath.opposite(of: p, around: anchor.point, length: ToolMath.distance(anchor.handleOut, anchor.point))
            }
        case .handleOut:
            anchor.handleOut = p
            if anchor.kind == .smooth, anchor.hasHandleIn {
                anchor.handleIn = ToolMath.opposite(of: p, around: anchor.point, length: ToolMath.distance(anchor.handleIn, anchor.point))
            }
        }
    }

    /// Moves an anchor and both its handles.
    static func translate(_ anchor: inout Anchor, by d: CGPoint) {
        anchor.point = anchor.point + d
        anchor.handleIn = anchor.handleIn + d
        anchor.handleOut = anchor.handleOut + d
    }

    /// Reshapes a curved segment so the point at parameter `t` moves by `d`, by moving both control points.
    /// A straight segment moves both of its anchors instead.
    static func bend(_ path: inout VectorPath, subpath s: Int, segment i: Int, t: Double, by d: CGPoint) {
        let n = path.subpaths[s].anchors.count
        let j = (i + 1) % n
        let seg = path.subpaths[s].segment(at: i)
        if seg.isLine {
            translate(&path.subpaths[s].anchors[i], by: d)
            translate(&path.subpaths[s].anchors[j], by: d)
            return
        }
        // Distribute the move between the control points in proportion to their Bernstein weights so that the
        // grabbed point follows the pointer exactly.
        let u = 1 - t
        let w1 = 3 * u * u * t, w2 = 3 * u * t * t
        let denom = w1 * w1 + w2 * w2
        guard denom > 1e-9 else { return }
        let k1 = w1 / denom, k2 = w2 / denom
        path.subpaths[s].anchors[i].handleOut = path.subpaths[s].anchors[i].handleOut + d * k1
        path.subpaths[s].anchors[j].handleIn = path.subpaths[s].anchors[j].handleIn + d * k2
        // Keep smooth anchors smooth by turning their other handle too.
        for (index, side) in [(i, HandleSide.handleOut), (j, HandleSide.handleIn)] {
            var a = path.subpaths[s].anchors[index]
            guard a.kind == .smooth else { continue }
            let p = side == .handleOut ? a.handleOut : a.handleIn
            moveHandle(&a, side: side, to: p, breakLink: false)
            path.subpaths[s].anchors[index] = a
        }
    }
}
