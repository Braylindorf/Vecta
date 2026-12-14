// The Eraser (Shift-E): drag removes the area a round brush sweeps from the paths it touches, live while dragging.
// Filled closed paths lose the swept area; open or unfilled paths are cut exactly where the sweep's edge crosses
// them. With a selection, only the selected objects are erased. Text and images are not erased (the status line
// says so): text keeps its editable characters until it is converted to outlines.
import VectaCore

@MainActor
final class EraserTool: Tool {
    let id = ToolID.eraser

    private var points: [CGPoint] = []
    private var active = false
    private var pointer: CGPoint?
    private var selectionAtPress = Selection()
    private var changed = false
    private var warned = false

    func pointerDown(_ e: ToolEvent, _ context: any ToolContext) {
        active = true
        changed = false
        warned = false
        selectionAtPress = context.selection
        points = [e.location]
        apply(context)
    }

    func pointerDragged(_ e: ToolEvent, _ context: any ToolContext) {
        guard active, let last = points.last else { return }
        pointer = e.location
        guard ToolMath.distance(last, e.location) >= 0.5 * context.pointsPerPixel else { return }
        points.append(e.location)
        apply(context)
    }

    func pointerMoved(_ e: ToolEvent, _ context: any ToolContext) {
        pointer = e.location
        context.invalidateOverlay()
    }

    func pointerUp(_ e: ToolEvent, _ context: any ToolContext) {
        defer { active = false; points = []; context.invalidateOverlay() }
        guard active else { return }
        if changed { context.commit("Eraser") }
    }

    /// Erases the whole sweep so far from the document as it was when the drag began, so the live result is the
    /// same single boolean the finished stroke gets (no seams from erasing piece by piece).
    private func apply(_ context: any ToolContext) {
        if changed { ToolSupport.revert(context, keeping: selectionAtPress) }
        changed = Self.erase(along: points, width: context.options.eraserWidth, context)
        if !warned, Self.touchesUnerasable(points, width: context.options.eraserWidth, context) {
            warned = true
            context.showMessage("The Eraser erases paths only. Convert text to outlines to erase it.")
        }
        context.invalidateOverlay()
    }

    /// The centre line of a drag through `points` (a single point for a click).
    static func centerline(_ points: [CGPoint]) -> VectorPath {
        guard let first = points.first else { return VectorPath() }
        return points.count < 2 ? VectorPath(Subpath(anchors: [Anchor(first)])) : .polygon(points, closed: false)
    }

    /// The area a drag through `points` covers with a round eraser `width` across, without overlaps.
    static func sweep(_ points: [CGPoint], width: Double) -> VectorPath {
        centerline(points).stroked(StrokeGeometry(width: width, cap: .round, join: .round)).normalized()
    }

    /// Erases the sweep from the target paths. Returns whether anything changed.
    @discardableResult
    static func erase(along points: [CGPoint], width: Double, _ context: any ToolContext) -> Bool {
        let line = centerline(points)
        let area = line.controlBounds.insetBy(dx: -width / 2, dy: -width / 2)
        guard !area.isNull, width > 0 else { return false }
        let targets = context.selection.isEmpty ? PathPicking.paths(intersecting: area, context) : PathPicking.selectedPaths(context)
        var brush: VectorPath?
        var changed = false
        for node in targets {
            guard let content = node.pathContent, content.path.controlBounds.intersects(area) else { continue }
            let filled = node.appearance.fills.contains(where: \.isVisible) && content.path.subpaths.allSatisfy(\.isClosed)
            var result: VectorPath
            var separate: [Subpath] = []
            let shape = brush ?? sweep(points, width: width)
            brush = shape
            if filled {
                // A shape the sweep misses keeps its own geometry (the engine would normalise it).
                let touches = !content.path.intersections(with: shape).isEmpty
                    || points.contains { content.path.contains($0, rule: content.fillRule) }
                    || content.path.subpaths.contains { $0.anchors.first.map { shape.contains($0.point) } == true }
                guard touches else { continue }
                result = content.path.erased(along: line, width: width, rule: content.fillRule)
            } else {
                guard let cut = cutOutside(content.path, of: shape) else { continue }
                result = cut
                // A single open path cut in several places becomes several objects.
                if content.path.subpaths.count == 1, result.subpaths.count > 1 {
                    separate = Array(result.subpaths.dropFirst())
                    result.subpaths = [result.subpaths[0]]
                }
            }
            changed = true
            if result.isEmpty {
                context.document.removeNodes([node.id])
                context.selection.remove(node.id)
                continue
            }
            let kept = result
            context.document.updateNode(node.id) { n in
                n.pathContent?.path = kept
                if filled { n.pathContent?.fillRule = .nonZero }
                ToolSupport.dropLiveShape(&n)
            }
            var inserted: [NodeID] = []
            for piece in separate.reversed() {
                var copy = node.withNewIDs()
                copy.pathContent = PathContent(path: VectorPath(piece), fillRule: content.fillRule)
                if context.document.insert([copy], at: .above(node.id)) { inserted.append(copy.id) }
            }
            if context.selection.contains(node.id) { for id in inserted { context.selection.add(id) } }
        }
        return changed
    }

    /// The parts of `path`'s outline outside `region`, cut exactly where they cross its edge. Nil when no part of
    /// the outline is inside (nothing to erase).
    static func cutOutside(_ path: VectorPath, of region: VectorPath) -> VectorPath? {
        var cuts = path.subpaths.map { _ in [PathLocation]() }
        for hit in path.intersections(with: region) { cuts[hit.first.subpath].append(hit.first) }
        var kept: [Subpath] = []
        var touched = false
        for (s, sub) in path.subpaths.enumerated() {
            guard sub.segmentCount > 0 else {
                if let p = sub.anchors.first?.point, region.contains(p) { touched = true } else { kept.append(sub) }
                continue
            }
            for piece in sub.pieces(cutAt: cuts[s]) {
                let shape = VectorPath(piece)
                guard let middle = shape.location(atDistance: shape.length / 2)?.point else { continue }
                if region.contains(middle) { touched = true } else { kept.append(piece) }
            }
        }
        return touched ? VectorPath(subpaths: kept) : nil
    }

    /// Whether the sweep crosses text or an image it would otherwise have erased.
    static func touchesUnerasable(_ points: [CGPoint], width: Double, _ context: any ToolContext) -> Bool {
        let area = centerline(points).controlBounds.insetBy(dx: -width / 2, dy: -width / 2)
        guard !area.isNull else { return false }
        let document = context.document
        func unerasable(_ node: Node) -> Bool {
            guard node.isVisible, !node.isLocked else { return false }
            switch node.content {
            case .group(let g): return g.children.contains(where: unerasable)
            case .text, .image: return SceneIndex.bounds(of: node).geometry.intersects(area)
            case .path: return false
            }
        }
        if !context.selection.isEmpty {
            return context.selection.nodes.contains { document.isEditable($0) && document.node($0).map(unerasable) == true }
        }
        let index = SceneIndex.shared(for: context)
        return index.candidates(in: area).contains { document.node(index.entries[$0].id).map(unerasable) == true }
    }

    func cancel(_ context: any ToolContext) {
        guard active else { return }
        if changed { ToolSupport.revert(context, keeping: selectionAtPress) }
        active = false; points = []; changed = false
        context.invalidateOverlay()
    }

    func keyDown(_ key: ToolKey, modifiers: ToolModifiers, _ context: any ToolContext) -> Bool {
        guard key == .escape, active else { return false }
        cancel(context)
        return true
    }

    func overlay(_ context: any ToolContext) -> [OverlayItem] {
        var items: [OverlayItem] = []
        let width = context.options.eraserWidth
        if active, points.count >= 2 {
            items.append(.path(.polygon(points, closed: false), OverlayStyle(.preview, width: max(1, width * context.viewport.zoom))))
        }
        if let p = pointer {
            items.append(.path(.ellipse(in: CGRect(x: p.x - width / 2, y: p.y - width / 2, width: width, height: width)), .preview))
        }
        return items
    }

    func cursor(_ context: any ToolContext) -> ToolCursor { .eraser }
}
