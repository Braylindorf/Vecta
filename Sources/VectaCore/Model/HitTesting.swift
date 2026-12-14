// OWNER: lead (contract). Picking objects under the pointer. Signatures are fixed; the bodies may be
// replaced by faster ones (spatial index) as long as the results match.
import CoreGraphics
import Foundation

public struct HitOptions: Sendable {
    /// Pick radius in document points (the caller converts from screen pixels through the zoom).
    public var tolerance: Double
    /// Pick the deepest object under the pointer (Direct Selection, Command-click) instead of the outermost
    /// group that contains it.
    public var deep: Bool
    /// Treat unfilled paths as hollow: only their outline is pickable. Illustrator's default behaviour.
    public var hollowUnfilled: Bool
    /// When set, only objects inside this group are pickable and it counts as the outermost level (isolation).
    public var isolatedGroup: NodeID?
    public init(tolerance: Double, deep: Bool = false, hollowUnfilled: Bool = true, isolatedGroup: NodeID? = nil) {
        self.tolerance = tolerance; self.deep = deep; self.hollowUnfilled = hollowUnfilled; self.isolatedGroup = isolatedGroup
    }
}

public extension Node {
    /// Whether a click at `point` lands on this node's painted area (or within `tolerance` of its outline).
    func isHit(at point: CGPoint, options: HitOptions) -> Bool {
        let reach = options.tolerance + appearance.outset
        guard geometryBounds.insetBy(dx: -reach, dy: -reach).contains(point) else { return false }
        switch content {
        case .path(let p):
            let filled = appearance.fills.contains { $0.isVisible } || !options.hollowUnfilled
            if filled, p.path.contains(point, rule: p.fillRule) { return true }
            guard let nearest = p.path.nearestLocation(to: point) else { return false }
            let strokeReach = appearance.strokes.filter(\.isVisible).map { $0.width / 2 }.max() ?? 0
            return nearest.distance <= options.tolerance + strokeReach
        case .group(let g):
            if g.isClipGroup, let clip = g.children.last, !clip.outline.contains(point) { return false }
            return g.children.contains { $0.isVisible && $0.isHit(at: point, options: options) }
        case .text(let t):
            return TextLayout.cached(for: t).bounds.insetBy(dx: -options.tolerance, dy: -options.tolerance).contains(point)
        case .image(let i):
            let local = point.applying(i.transform.inverted())
            return CGRect(origin: .zero, size: i.size).contains(local)
        }
    }
}

public extension Document {
    /// The frontmost editable object at `point`, or nil. Without `deep`, an object inside groups resolves to
    /// its outermost group (or the outermost one inside `isolatedGroup`).
    func hitTest(_ point: CGPoint, options: HitOptions) -> NodeID? {
        func search(_ nodes: [Node], depth: Int) -> NodeID? {
            for node in nodes.reversed() where node.isVisible && !node.isLocked {
                if case .group(let g) = node.content {
                    let enter = options.deep || (options.isolatedGroup != nil && isAncestorOrSelf(node.id, of: options.isolatedGroup!))
                    if enter {
                        if g.isClipGroup, let clip = g.children.last, !clip.outline.contains(point) { continue }
                        if let hit = search(g.children, depth: depth + 1) { return hit }
                        continue
                    }
                }
                if node.isHit(at: point, options: options) { return node.id }
            }
            return nil
        }
        if let isolated = options.isolatedGroup, let group = node(isolated) {
            return search(group.children, depth: 0)
        }
        for layer in layers.reversed() where layer.isVisible && !layer.isLocked {
            if let hit = search(layer.children, depth: 0) { return hit }
        }
        return nil
    }

    /// Every editable leaf-or-group (per `deep`) whose geometry bounds intersect `rect` (marquee selection).
    func nodes(intersecting rect: CGRect, deep: Bool = false, isolatedGroup: NodeID? = nil) -> [NodeID] {
        var out: [NodeID] = []
        func visit(_ nodes: [Node]) {
            for node in nodes where node.isVisible && !node.isLocked {
                if deep, case .group(let g) = node.content { visit(g.children); continue }
                let bounds = node.geometryBounds
                guard !bounds.isNull, bounds.intersects(rect) || rect.contains(bounds) else { continue }
                if rect.contains(bounds) || node.outlineIntersects(rect) { out.append(node.id) }
            }
        }
        if let isolatedGroup, let group = node(isolatedGroup) { visit(group.children); return out }
        for layer in layers where layer.isVisible && !layer.isLocked { visit(layer.children) }
        return out
    }

    private func isAncestorOrSelf(_ candidate: NodeID, of id: NodeID) -> Bool {
        candidate == id || ancestors(of: id).contains(candidate)
    }
}

extension Node {
    /// Whether any part of the node's outline or filled interior touches `rect`.
    func outlineIntersects(_ rect: CGRect) -> Bool {
        if case .image = content { return true }
        if case .text = content { return true }
        let outline = self.outline
        for line in outline.flattened(tolerance: 0.25) {
            let pts = line.points
            guard !pts.isEmpty else { continue }
            let count = line.isClosed ? pts.count : pts.count - 1
            if pts.contains(where: rect.contains) { return true }
            for i in 0..<max(count, 0) where segmentIntersectsRect(pts[i], pts[(i + 1) % pts.count], rect) { return true }
        }
        // The rectangle may sit wholly inside a filled shape.
        return appearance.fills.contains { $0.isVisible } && outline.contains(rect.center)
    }
}

/// Liang–Barsky test: does segment a→b cross the rectangle?
func segmentIntersectsRect(_ a: CGPoint, _ b: CGPoint, _ r: CGRect) -> Bool {
    var t0 = 0.0, t1 = 1.0
    let dx = Double(b.x - a.x), dy = Double(b.y - a.y)
    for (p, q) in [(-dx, Double(a.x - r.minX)), (dx, Double(r.maxX - a.x)), (-dy, Double(a.y - r.minY)), (dy, Double(r.maxY - a.y))] {
        if p == 0 { if q < 0 { return false } } else {
            let t = q / p
            if p < 0 { if t > t1 { return false }; t0 = max(t0, t) } else { if t < t0 { return false }; t1 = min(t1, t) }
        }
    }
    return true
}
