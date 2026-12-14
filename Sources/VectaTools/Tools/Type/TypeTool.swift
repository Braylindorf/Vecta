// The Type tool (T): click for point type, drag for area type, click existing text to edit it at the clicked
// character. Clicking a path's outline sets type along it, starting at the click: an open path always, a closed one
// with Option. Clicking a closed rectangle's outline makes area type filling it (turned with it when it is rotated);
// other closed shapes take type along their outline, because area type is a box (`TextFrame.area`) and cannot
// follow another shape. The clicked path stays as it is; the text carries its own copy of the path. The new text
// object is left uncommitted for the inline editor, whose commit records the creation and the typing as one step
// (or whose cancel removes it). New text is filled with the document's black.
import VectaCore

@MainActor
final class TypeTool: Tool {
    let id = ToolID.type

    private var down: ToolEvent?
    private var rect: CGRect?
    private var hoveredPath: VectorPath?

    func pointerDown(_ e: ToolEvent, _ context: any ToolContext) {
        down = e
        rect = nil
    }

    func pointerDragged(_ e: ToolEvent, _ context: any ToolContext) {
        guard let down else { return }
        guard rect != nil || ToolMath.isDrag(from: down.viewLocation, to: e.viewLocation) else { return }
        rect = CGRect(from: down.location, to: e.location)
        context.invalidateOverlay()
    }

    func pointerUp(_ e: ToolEvent, _ context: any ToolContext) {
        defer { down = nil; rect = nil; context.invalidateOverlay() }
        guard let down else { return }
        let style = context.currentCharacterStyle
        if let rect, rect.width >= 1, rect.height >= 1 {
            create(TextContent(runs: [TextRun("", style: style)], frame: .area(rect.size),
                               transform: CGAffineTransform(translationX: rect.minX, y: rect.minY)), context)
            return
        }
        if let (id, text) = textNode(at: down.location, context) {
            context.selection.set([id])
            context.beginTextEditing(id, at: TextLayout.cached(for: text).characterIndex(at: down.location))
            return
        }
        if let hit = pathHit(at: down.location, context), let node = context.document.node(hit.node),
           let path = node.path {
            let option = down.modifiers.contains(.option)
            let closed = path.subpaths[hit.location.subpath].isClosed
            if closed, !option, let box = Self.rectangle(node) {
                create(TextContent(runs: [TextRun("", style: style)], frame: .area(box.size), transform: box.transform), context)
                return
            }
            if closed, !option {
                context.showMessage("Area type fills rectangles only; the type follows this shape's outline instead.")
            }
            let offset = Self.distance(of: hit.location, along: path)
            create(TextContent(runs: [TextRun("", style: style)], frame: .onPath(path, offset: offset)), context)
            return
        }
        create(TextContent("", style: style, at: down.location), context)
    }

    private func create(_ text: TextContent, _ context: any ToolContext) {
        let fill = ToolSupport.documentColor(.black, context)
        let node = Node(name: "", content: .text(text), appearance: Appearance(fill: .solid(fill)))
        guard context.insertOnTop(node) else { return }
        context.beginTextEditing(node.id, at: 0)
    }

    /// The editable text object under `point`, searching inside groups.
    private func textNode(at point: CGPoint, _ context: any ToolContext) -> (NodeID, TextContent)? {
        let hits = SceneIndex.shared(for: context).hits(at: point, tolerance: ToolSupport.hitTolerance(context), deep: true, in: context.document)
        for id in hits { if let t = context.document.node(id)?.text { return (id, t) } }
        return nil
    }

    /// The outline of an editable path under `point`.
    private func pathHit(at point: CGPoint, _ context: any ToolContext) -> SegmentHit? {
        let radius = ToolSupport.hitTolerance(context)
        return PathPicking.segment(at: point, radius: radius, among: PathPicking.paths(near: point, radius: radius, context))
    }

    /// The arc length from the path's start (contours in order) to `location`.
    static func distance(of location: PathLocation, along path: VectorPath) -> Double {
        var total = 0.0
        for (s, sub) in path.subpaths.enumerated() where s <= location.subpath && sub.hasSegments {
            for i in 0..<sub.segmentCount {
                let segment = sub.segment(at: i)
                if s == location.subpath, i == location.segment {
                    return total + (location.t > 0 ? segment.split(at: min(1, location.t)).0.length : 0)
                }
                total += segment.length
            }
        }
        return total
    }

    /// A rectangle's box in its own upright space and the transform that places it: a live rectangle with square
    /// corners, or a closed path of four straight sides meeting at right angles.
    static func rectangle(_ node: Node) -> (size: CGSize, transform: CGAffineTransform)? {
        guard let content = node.pathContent, content.path.subpaths.count == 1 else { return nil }
        if case .rectangle(let frame, let radii, let rotation)? = content.liveShape, radii.allSatisfy({ $0 <= 0 }) {
            let place = CGAffineTransform(translationX: frame.minX, y: frame.minY)
                .concatenating(CGAffineTransform(rotationAngle: rotation).around(frame.center))
            return (frame.size, place)
        }
        let sub = content.path.subpaths[0]
        guard sub.isClosed, sub.anchors.count == 4, sub.segments.allSatisfy(\.isLine) else { return nil }
        let p = sub.anchors.map(\.point)
        let across = p[1] - p[0], down = p[3] - p[0]
        guard Double(across.length) > 0, Double(down.length) > 0,
              abs(Double(across.x * down.x + across.y * down.y)) <= 1e-6 * Double(across.length * down.length),
              ToolMath.distance(p[2], p[1] + down) <= 1e-6 * Double(across.length + down.length) else { return nil }
        // The corner and side that read most nearly upright: the box's top edge runs right, its sides run down.
        var best: (angle: Double, origin: CGPoint, u: CGPoint, v: CGPoint)?
        for k in 0..<4 {
            let a = p[(k + 1) % 4] - p[k], b = p[(k + 3) % 4] - p[k]
            let (u, v) = Double(a.x * b.y - a.y * b.x) > 0 ? (a, b) : (b, a)
            let angle = atan2(Double(u.y), Double(u.x))
            if abs(angle) < abs(best?.angle ?? .infinity) - 1e-12 { best = (angle, p[k], u, v) }
        }
        guard let best else { return nil }
        let place = CGAffineTransform(rotationAngle: best.angle)
            .concatenating(CGAffineTransform(translationX: best.origin.x, y: best.origin.y))
        return (CGSize(width: best.u.length, height: best.v.length), place)
    }

    func pointerMoved(_ e: ToolEvent, _ context: any ToolContext) {
        let path = textNode(at: e.location, context) == nil ? pathHit(at: e.location, context).flatMap { context.document.node($0.node)?.path } : nil
        if path != hoveredPath { hoveredPath = path; context.invalidateOverlay() }
    }

    func cancel(_ context: any ToolContext) {
        down = nil; rect = nil
        context.invalidateOverlay()
    }

    func overlay(_ context: any ToolContext) -> [OverlayItem] {
        var items: [OverlayItem] = []
        if let hoveredPath { items.append(.path(hoveredPath, OverlayStyle(.preview, width: 2))) }
        if let rect { items.append(.rect(rect, OverlayStyle(.preview, isDashed: true))) }
        return items
    }

    func cursor(_ context: any ToolContext) -> ToolCursor { .text }
}

private extension Subpath {
    var hasSegments: Bool { segmentCount > 0 }
}
