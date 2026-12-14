// Shape Builder (Shift-M): everything selected divides into regions (closed and filled paths by their areas,
// open unfilled paths as dividing lines, so areas closed off by lines are regions too); the region under the
// pointer highlights; drag across regions to merge them into one path (with the appearance of the first region
// touched); Option-click or Option-drag deletes regions. The source shapes lose the merged or deleted area. With
// gap detection on, an open path ending within the gap length of another edge is treated as reaching it.
import VectaCore

@MainActor
final class ShapeBuilderTool: Tool {
    let id = ToolID.shapeBuilder

    private struct Cache {
        var key: [NodeID: UInt64]
        var gap: Double?
        /// The selected paths that cover area (closed, or filled); region sources index into this.
        var sources: [Node]
        var regions: [PlanarRegion]
        var bounds: [CGRect]
    }

    private var cache: Cache?
    private var hovered: Int?
    private var touched: [Int] = []
    private var deleting = false
    private var last: CGPoint?
    private var modifiers: ToolModifiers = []

    // MARK: Regions

    private func regions(_ context: any ToolContext) -> Cache {
        let selected = PathPicking.selectedPaths(context).filter { !($0.path?.isEmpty ?? true) }
        let key = Dictionary(selected.map { ($0.id, $0.revision) }, uniquingKeysWith: { a, _ in a })
        let gap = context.options.shapeBuilderGapDetection ? max(0, context.options.shapeBuilderGapLength) : nil
        if let cache, cache.key == key, cache.gap == gap { return cache }
        let built = Self.build(selected, gap: gap)
        cache = Cache(key: key, gap: gap, sources: built.sources, regions: built.regions,
                      bounds: built.regions.map(\.path.controlBounds))
        return cache!
    }

    /// Whether a node's paths enclose area for Shape Builder (otherwise its open paths are dividing lines).
    static func coversArea(_ node: Node) -> Bool {
        guard let path = node.path else { return false }
        return path.subpaths.allSatisfy(\.isClosed) || node.appearance.fills.contains(where: \.isVisible)
    }

    /// The regions of `nodes`: the planar subdivision of the area sources, further divided by every dividing line.
    static func build(_ nodes: [Node], gap: Double?) -> (sources: [Node], regions: [PlanarRegion]) {
        let sources = nodes.filter(coversArea)
        var lines = nodes.filter { !coversArea($0) }.flatMap { $0.path?.subpaths ?? [] }.filter { $0.segmentCount > 0 }
        let paths = sources.compactMap(\.path)
        let rules = sources.map { $0.pathContent?.fillRule ?? .nonZero }
        let outlines = VectorPath(subpaths: paths.flatMap(\.subpaths).map { sub in
            var closed = sub
            closed.isClosed = true
            return closed
        })
        if let gap, gap > 0 { lines = closingGaps(lines, outlines: outlines, gap: gap) }
        guard !lines.isEmpty else {
            return (sources, paths.isEmpty ? [] : VectorPath.regions(of: paths, rules: rules))
        }
        // Every face of the arrangement of outlines and lines: slice a box around everything along all of them and
        // keep the faces that do not reach the box.
        let edges = VectorPath(subpaths: outlines.subpaths + lines)
        let extent = edges.controlBounds
        guard !extent.isNull else { return (sources, []) }
        let margin = max(extent.width, extent.height) * 0.05 + 10
        let box = extent.insetBy(dx: -margin, dy: -margin)
        let inner = box.insetBy(dx: margin / 2, dy: margin / 2)
        var regions: [PlanarRegion] = []
        for face in VectorPath.rect(box).sliced(by: edges) where inner.contains(face.controlBounds) {
            guard abs(face.area) > 1e-6, let point = interiorPoint(of: face) else { continue }
            let covering = paths.indices.filter { paths[$0].contains(point, rule: rules[$0]) }
            regions.append(PlanarRegion(path: face, sources: covering))
        }
        return (sources, regions)
    }

    /// A point strictly inside a face, found just inside one of its edges.
    static func interiorPoint(of face: VectorPath) -> CGPoint? {
        let bounds = face.controlBounds
        let probe = max(1e-3, max(bounds.width, bounds.height) * 1e-5)
        for sub in face.subpaths {
            for segment in sub.segments.sorted(by: { $0.length > $1.length }).prefix(4) {
                let t = segment.parameter(atDistance: segment.length / 2)
                let p = segment.point(at: t), v = segment.tangent(at: t)
                let length = hypot(v.dx, v.dy)
                guard length > 0 else { continue }
                for side in [1.0, -1.0] {
                    let q = CGPoint(x: p.x - v.dy / length * probe * side, y: p.y + v.dx / length * probe * side)
                    if face.contains(q) { return q }
                }
            }
        }
        return nil
    }

    /// Open lines whose ends stop within `gap` of an edge (or of their own other end) are extended to reach a
    /// little past it, so the gap closes.
    static func closingGaps(_ lines: [Subpath], outlines: VectorPath, gap: Double) -> [Subpath] {
        let overshoot = min(gap * 0.1, 0.05)
        return lines.enumerated().map { index, line in
            guard !line.isClosed, let first = line.anchors.first, let last = line.anchors.last else { return line }
            var others = outlines
            others.subpaths += lines.enumerated().filter { $0.offset != index }.map(\.element)
            var extended = line
            for atStart in [true, false] {
                let end = atStart ? first.point : last.point
                var target: CGPoint?
                if let near = others.nearestLocation(to: end), near.distance > 1e-9, near.distance <= gap {
                    target = near.point
                }
                let otherEnd = atStart ? last.point : first.point
                let selfGap = ToolMath.distance(end, otherEnd)
                if selfGap > 1e-9, selfGap <= gap, selfGap < (target.map { ToolMath.distance(end, $0) } ?? .infinity) {
                    target = otherEnd
                }
                guard let target else { continue }
                let d = target - end
                let length = Double(d.length)
                let reach = target + d * (overshoot / length)
                if atStart {
                    extended.anchors.insert(Anchor(reach), at: 0)
                } else {
                    extended.anchors.append(Anchor(reach))
                }
            }
            return extended
        }
    }

    private func region(at p: CGPoint, in cache: Cache) -> Int? {
        cache.regions.indices.first { cache.bounds[$0].contains(p) && cache.regions[$0].path.contains(p) }
    }

    // MARK: Pointer

    func pointerMoved(_ e: ToolEvent, _ context: any ToolContext) {
        modifiers = e.modifiers
        let r = region(at: e.location, in: regions(context))
        if r != hovered { hovered = r; context.invalidateOverlay() }
    }

    func pointerDown(_ e: ToolEvent, _ context: any ToolContext) {
        modifiers = e.modifiers
        let cache = regions(context)
        touched = region(at: e.location, in: cache).map { [$0] } ?? []
        deleting = e.modifiers.contains(.option)
        last = e.location
        context.invalidateOverlay()
    }

    func pointerDragged(_ e: ToolEvent, _ context: any ToolContext) {
        guard let from = last else { return }
        let cache = regions(context)
        if e.modifiers.contains(.option) { deleting = true }
        // Sample the stretch since the last event so fast drags do not skip narrow regions.
        let steps = max(1, Int(ToolMath.distance(from, e.location) / (2 * context.pointsPerPixel)))
        for s in 1...steps {
            if let r = region(at: from.mixed(with: e.location, CGFloat(s) / CGFloat(steps)), in: cache), !touched.contains(r) { touched.append(r) }
        }
        last = e.location
        context.invalidateOverlay()
    }

    func pointerUp(_ e: ToolEvent, _ context: any ToolContext) {
        defer { touched = []; last = nil; deleting = false; context.invalidateOverlay() }
        guard last != nil, let first = touched.first else { return }
        let cache = regions(context)
        let picked = touched.map { cache.regions[$0] }
        let affected = Set(picked.flatMap(\.sources))

        if !deleting, touched.count == 1, let only = picked[0].sources.first, picked[0].sources.count == 1,
           !cache.regions.enumerated().contains(where: { $0.offset != first && $0.element.sources.contains(only) }) {
            return // the region is a whole, unoverlapped shape: merging it changes nothing
        }
        if deleting, affected.isEmpty { return } // an area only lines enclose has nothing to delete
        let area = picked.count == 1 ? picked[0].path : VectorPath.union(of: picked.map(\.path))

        var selection = context.selection.nodes
        if !deleting {
            var merged: Node
            if let top = cache.regions[first].sources.last {
                let style = cache.sources[top]
                merged = Node.path(area, appearance: style.appearance)
                merged.opacity = style.opacity
                merged.blendMode = style.blendMode
            } else {
                merged = Node.path(area, appearance: ToolSupport.fillAppearance(context))
            }
            if let frontmost = context.document.sortedByPaintOrder(affected.map { cache.sources[$0].id }).last {
                context.document.insert([merged], at: .above(frontmost))
            } else {
                let kept = context.selection
                guard context.insertOnTop(merged) else { return }
                context.selection = kept
            }
            selection.append(merged.id)
        }
        for i in affected {
            let source = cache.sources[i]
            guard let content = source.pathContent else { continue }
            let rest = content.path.combined(with: area, .difference, rule: content.fillRule)
            if rest.isEmpty {
                context.document.removeNodes([source.id])
                selection.removeAll { $0 == source.id }
            } else {
                context.document.updateNode(source.id) { n in
                    n.pathContent = PathContent(path: rest, fillRule: .nonZero)
                }
            }
        }
        context.selection = Selection(nodes: selection)
        context.commit("Shape Builder")
        hovered = nil
    }

    func modifiersChanged(_ modifiers: ToolModifiers, _ context: any ToolContext) {
        self.modifiers = modifiers
        context.invalidateOverlay()
    }

    func cancel(_ context: any ToolContext) {
        touched = []; last = nil; deleting = false
        context.invalidateOverlay()
    }

    func keyDown(_ key: ToolKey, modifiers: ToolModifiers, _ context: any ToolContext) -> Bool {
        guard key == .escape, last != nil else { return false }
        cancel(context)
        return true
    }

    // MARK: Feedback

    func overlay(_ context: any ToolContext) -> [OverlayItem] {
        let cache = regions(context)
        let outlined = PathPicking.selectedPaths(context).prefix(OverlayKit.outlineLimit)
        var items: [OverlayItem] = outlined.map {
            .path($0.path ?? VectorPath(), OverlayKit.selectionStyle(for: $0.id, in: context.document))
        }
        let removing = deleting || modifiers.contains(.option)
        let style = OverlayStyle(.preview, color: removing ? RGBAColor(hex: 0xFF4F4F) : nil, width: 3, isDashed: removing)
        let shown = last != nil ? touched : (hovered.map { [$0] } ?? [])
        for i in shown where i < cache.regions.count { items.append(.path(cache.regions[i].path, style)) }
        return items
    }

    func cursor(_ context: any ToolContext) -> ToolCursor { modifiers.contains(.option) ? .eraser : .crosshair }
}
