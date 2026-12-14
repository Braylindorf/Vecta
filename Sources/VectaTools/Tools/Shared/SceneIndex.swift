// A spatial index of the pickable objects, so hover, picking, marquee and snapping never walk the whole document
// on a pointer move. Rebuilt only when the document's tree changes; per-node bounds are cached by revision, so a
// rebuild after an edit recomputes just the nodes that changed.
import VectaCore

@MainActor
final class SceneIndex {
    struct Entry {
        let id: NodeID
        /// Geometry bounds (no stroke): what alignment and snapping use.
        let geometry: CGRect
        /// Everything the node paints: what picking uses.
        let visual: CGRect
    }

    /// The top-level pickable nodes (layer children, or the isolated group's children), back to front.
    private(set) var entries: [Entry] = []
    private var grid: [Int64: [Int32]] = [:]
    private var large: [Int32] = []
    private let cellSize = 256.0
    private var layersSnapshot: [Layer]?
    private var groupSnapshot: Node?
    private var isolationSnapshot: NodeID?
    /// How many times the index has been rebuilt (tests check that unchanged documents reuse it).
    private(set) var buildCount = 0

    // MARK: Sharing

    private static var instances: [(key: ObjectIdentifier, index: SceneIndex)] = []

    /// The index for a tool context's document. One per window; rebuilt lazily when the document changes.
    static func shared(for context: any ToolContext) -> SceneIndex {
        let key = ObjectIdentifier(context)
        let index: SceneIndex
        if let found = instances.firstIndex(where: { $0.key == key }) {
            index = instances[found].index
        } else {
            index = SceneIndex()
            instances.append((key, index))
            if instances.count > 8 { instances.removeFirst() }
        }
        index.update(context.document, isolatedGroup: context.isolatedGroup)
        return index
    }

    // MARK: Bounds cache

    private static var boundsCache: [NodeID: (revision: UInt64, geometry: CGRect, visual: CGRect)] = [:]

    /// Geometry and visual bounds of a node, cached by revision.
    static func bounds(of node: Node) -> (geometry: CGRect, visual: CGRect) {
        if let c = boundsCache[node.id], c.revision == node.revision { return (c.geometry, c.visual) }
        let g = node.geometryBounds
        let v = node.visualBounds
        if boundsCache.count > 400_000 { boundsCache.removeAll(keepingCapacity: true) }
        boundsCache[node.id] = (node.revision, g, v)
        return (g, v)
    }

    // MARK: Building

    func update(_ document: Document, isolatedGroup: NodeID?) {
        if let isolatedGroup {
            let group = document.node(isolatedGroup)
            if isolationSnapshot == isolatedGroup, let group, group == groupSnapshot { return }
            isolationSnapshot = isolatedGroup
            groupSnapshot = group
            layersSnapshot = nil
            rebuild(group.map { $0.children.filter { $0.isVisible && !$0.isLocked } } ?? [])
        } else {
            if isolationSnapshot == nil, let snapshot = layersSnapshot, snapshot == document.layers { return }
            isolationSnapshot = nil
            groupSnapshot = nil
            layersSnapshot = document.layers
            var nodes: [Node] = []
            for layer in document.layers where layer.isVisible && !layer.isLocked {
                nodes.append(contentsOf: layer.children.lazy.filter { $0.isVisible && !$0.isLocked })
            }
            rebuild(nodes)
        }
    }

    private func rebuild(_ nodes: [Node]) {
        buildCount += 1
        entries.removeAll(keepingCapacity: true)
        grid.removeAll(keepingCapacity: true)
        large.removeAll(keepingCapacity: true)
        entries.reserveCapacity(nodes.count)
        for node in nodes {
            let b = Self.bounds(of: node)
            guard !b.visual.isNull else { continue }
            let i = Int32(entries.count)
            entries.append(Entry(id: node.id, geometry: b.geometry, visual: b.visual))
            let cells = cellRange(b.visual)
            if cells.x.count * cells.y.count > 256 { large.append(i); continue }
            for x in cells.x { for y in cells.y { grid[key(x, y), default: []].append(i) } }
        }
    }

    private func cellRange(_ r: CGRect) -> (x: ClosedRange<Int>, y: ClosedRange<Int>) {
        func cell(_ v: Double) -> Int { Int((v / cellSize).rounded(.down).clamped(-1e9, 1e9)) }
        return (cell(r.minX)...cell(r.maxX), cell(r.minY)...cell(r.maxY))
    }

    private func key(_ x: Int, _ y: Int) -> Int64 { (Int64(x) << 32) | Int64(UInt32(truncatingIfNeeded: y)) }

    // MARK: Queries

    /// Indices of entries whose visual bounds come within `radius` of `point`, front to back.
    func candidates(near point: CGPoint, radius: Double) -> [Int] {
        candidates(in: CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2))
            .reversed()
    }

    /// Indices of entries whose visual bounds intersect `rect`, back to front.
    func candidates(in rect: CGRect) -> [Int] {
        guard !rect.isNull else { return [] }
        let cells = cellRange(rect)
        if cells.x.count * cells.y.count > max(64, entries.count / 4) {
            return entries.indices.filter { entries[$0].visual.intersects(rect) || rect.contains(entries[$0].visual) }
        }
        var found = Set<Int32>()
        for x in cells.x { for y in cells.y { if let list = grid[key(x, y)] { found.formUnion(list) } } }
        found.formUnion(large)
        return found.map(Int.init).filter {
            let v = entries[$0].visual
            return v.intersects(rect) || rect.contains(v) || (v.width == 0 || v.height == 0) && rect.insetBy(dx: -0.001, dy: -0.001).intersects(v)
        }.sorted()
    }

    /// Every pickable object at `point`, front to back. Without `deep`, objects inside groups resolve to the
    /// outermost group (or the outermost one inside the isolated group).
    func hits(at point: CGPoint, tolerance: Double, deep: Bool, in document: Document, all: Bool = true) -> [NodeID] {
        let options = HitOptions(tolerance: tolerance, deep: deep)
        var out: [NodeID] = []
        func search(_ node: Node) -> Bool {
            guard node.isVisible, !node.isLocked else { return false }
            if deep, case .group(let g) = node.content {
                if g.isClipGroup, let clip = g.children.last, !clip.outline.contains(point) { return false }
                for child in g.children.reversed() where search(child) { if !all { return true } }
                return false
            }
            if node.isHit(at: point, options: options) { out.append(node.id); return true }
            return false
        }
        for i in candidates(near: point, radius: tolerance) {
            guard let node = document.node(entries[i].id) else { continue }
            if search(node), !all { break }
        }
        return out
    }

    /// The frontmost pickable object at `point`.
    func pick(at point: CGPoint, tolerance: Double, deep: Bool, in document: Document) -> NodeID? {
        hits(at: point, tolerance: tolerance, deep: deep, in: document, all: false).first
    }

    /// Objects a marquee selects: whose geometry lies inside `rect` or whose outline crosses it.
    func nodes(in rect: CGRect, deep: Bool, in document: Document) -> [NodeID] {
        var out: [NodeID] = []
        func visit(_ node: Node) {
            guard node.isVisible, !node.isLocked else { return }
            if deep, case .group(let g) = node.content { g.children.forEach(visit); return }
            let bounds = Self.bounds(of: node).geometry
            guard !bounds.isNull, bounds.intersects(rect) || rect.contains(bounds)
                || (bounds.width == 0 || bounds.height == 0) && rect.insetBy(dx: -0.001, dy: -0.001).intersects(bounds) else { return }
            if rect.contains(bounds) || ToolMath.node(node, touches: rect) { out.append(node.id) }
        }
        for i in candidates(in: rect) { if let node = document.node(entries[i].id) { visit(node) } }
        return out
    }
}

private extension Double {
    func clamped(_ lo: Double, _ hi: Double) -> Double { Swift.min(Swift.max(self, lo), hi) }
}
