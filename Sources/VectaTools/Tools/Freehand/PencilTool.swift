// The Pencil (N): freehand paths fitted with PathFitter at the pencil fidelity (in screen points, so drawing
// zoomed in keeps detail); Option draws straight segments. On selected paths: starting on an endpoint of an open
// path extends it, and ending on the endpoint of another selected open path joins the two; starting on a path's
// outline redraws it, replacing the stretch between where the stroke starts and ends on it (or, ending away from
// an open path, everything past the start). Ending near the start closes the stroke.
import VectaCore

/// One stretch of a freehand stroke.
struct FreehandRun {
    var points: [CGPoint]
    var straight: Bool
}

/// Collects freehand samples: drops points closer than a fraction of a screen point, and turns Option-held
/// stretches into straight runs.
struct FreehandSamples {
    private(set) var runs: [FreehandRun] = []
    var all: [CGPoint] { runs.flatMap(\.points) }
    var last: CGPoint? { runs.last?.points.last }
    var first: CGPoint? { runs.first?.points.first }

    init(start: CGPoint) { runs = [FreehandRun(points: [start], straight: false)] }

    mutating func add(_ p: CGPoint, straight: Bool, minDistance: Double) {
        guard let last = runs.last, let end = last.points.last else { return }
        if straight {
            if last.straight { runs[runs.count - 1].points[1] = p } else { runs.append(FreehandRun(points: [end, p], straight: true)) }
            return
        }
        if last.straight { runs.append(FreehandRun(points: [end], straight: false)) }
        guard ToolMath.distance(end, p) >= minDistance else { return }
        runs[runs.count - 1].points.append(p)
    }

    /// The fitted subpath: curves through freehand runs, straight segments for straight runs.
    func subpath(tolerance: Double) -> Subpath {
        var anchors: [Anchor] = []
        for run in runs {
            let piece: [Anchor]
            if run.straight {
                piece = run.points.map { Anchor($0) }
            } else {
                guard run.points.count >= 2 else { continue }
                piece = PathFitter.fit(points: run.points, tolerance: tolerance).anchors
            }
            guard let firstPiece = piece.first else { continue }
            if let last = anchors.last, ToolMath.distance(last.point, firstPiece.point) < 1e-6 {
                anchors[anchors.count - 1].handleOut = firstPiece.handleOut
                anchors[anchors.count - 1].kind = .corner
                anchors.append(contentsOf: piece.dropFirst())
            } else {
                anchors.append(contentsOf: piece)
            }
        }
        if let first = runs.first?.points.first, anchors.isEmpty { anchors = [Anchor(first)] }
        return Subpath(anchors: anchors, isClosed: false)
    }
}

@MainActor
final class PencilTool: Tool {
    let id = ToolID.pencil

    private var samples: FreehandSamples?
    private var down: ToolEvent?
    /// The selected open path whose endpoint the stroke started on: it is extended instead of making a new path.
    private var extending: AnchorHit?
    /// The selected path whose outline the stroke started on: it is redrawn.
    private var redrawing: SegmentHit?

    /// How close (view points) the stroke must end to its start, or start to an endpoint, to connect.
    static let connectRadius = 10.0

    func pointerDown(_ e: ToolEvent, _ context: any ToolContext) {
        down = e
        let radius = Self.connectRadius * context.pointsPerPixel
        let selected = PathPicking.selectedPaths(context)
        extending = PathPicking.endpoint(at: e.location, radius: radius, among: selected)
        redrawing = extending == nil ? PathPicking.segment(at: e.location, radius: radius, among: selected) : nil
        var start = e.location
        if let x = extending, let p = context.document.node(x.node)?.path?[x.index].point { start = p }
        if let r = redrawing { start = r.location.point }
        samples = FreehandSamples(start: start)
    }

    func pointerDragged(_ e: ToolEvent, _ context: any ToolContext) {
        guard samples != nil else { return }
        samples?.add(e.location, straight: e.modifiers.contains(.option), minDistance: 0.5 * context.pointsPerPixel)
        context.invalidateOverlay()
    }

    func pointerUp(_ e: ToolEvent, _ context: any ToolContext) {
        defer { samples = nil; down = nil; extending = nil; redrawing = nil; context.invalidateOverlay() }
        guard let samples, samples.all.count >= 2 else { return }
        let tolerance = max(context.options.pencilFidelity, 0.1) * context.pointsPerPixel
        var stroke = samples.subpath(tolerance: tolerance)
        guard stroke.anchors.count >= 2 else { return }
        let radius = Self.connectRadius * context.pointsPerPixel
        let selected = PathPicking.selectedPaths(context)
        let end = stroke.anchors[stroke.anchors.count - 1].point

        if let r = redrawing, let path = context.document.node(r.node)?.path {
            let landing = PathPicking.segment(at: end, radius: radius, among: selected.filter { $0.id == r.node })
            let target = landing?.location.subpath == r.location.subpath ? landing?.location : nil
            guard let redrawn = Self.redraw(path.subpaths[r.location.subpath], from: r.location, to: target, with: stroke)
            else { return }
            context.document.updateNode(r.node) { n in
                n.pathContent?.path.subpaths[r.location.subpath] = redrawn
                ToolSupport.dropLiveShape(&n)
            }
            context.selection = Selection(nodes: [r.node])
            context.commit("Pencil")
            return
        }

        // An endpoint of another selected open path the stroke ends on.
        let landing = PathPicking.endpoint(at: end, radius: radius, among: selected).flatMap { hit -> AnchorHit? in
            guard let x = extending else { return hit }
            return hit.node == x.node && hit.index.subpath == x.index.subpath ? nil : hit
        }

        if let x = extending, var target = context.document.node(x.node)?.path {
            var existing = target.subpaths[x.index.subpath]
            if x.index.anchor == 0 { existing = existing.reversed() }
            stroke.anchors[0].point = existing.anchors[existing.anchors.count - 1].point
            stroke.anchors[0].handleIn = stroke.anchors[0].point
            var joined = Self.join(existing, stroke)
            // Ending on the path's own other end closes it.
            if landing == nil, joined.anchors.count > 2, let first = joined.anchors.first, let last = joined.anchors.last,
               ToolMath.distance(first.point, last.point) <= radius {
                joined = Self.closing(joined)
            }
            target.subpaths[x.index.subpath] = joined
            var keep = x.node
            if let landing, Self.attach(&target, subpath: x.index.subpath, to: landing, context, keeping: &keep) {
                context.selection = Selection(nodes: [keep])
                context.commit("Pencil")
                return
            }
            let result = target
            context.document.updateNode(x.node) { n in
                n.pathContent?.path = result
                ToolSupport.dropLiveShape(&n)
            }
            context.selection = Selection(nodes: [x.node])
        } else if let landing, var target = context.document.node(landing.node)?.path {
            // A new stroke ending on a selected endpoint continues that path.
            var existing = target.subpaths[landing.index.subpath]
            if landing.index.anchor != 0 { existing = existing.reversed() }
            stroke.anchors[stroke.anchors.count - 1].point = existing.anchors[0].point
            stroke.anchors[stroke.anchors.count - 1].handleOut = existing.anchors[0].point
            target.subpaths[landing.index.subpath] = Self.join(stroke, existing)
            let result = target
            context.document.updateNode(landing.node) { n in
                n.pathContent?.path = result
                ToolSupport.dropLiveShape(&n)
            }
            context.selection = Selection(nodes: [landing.node])
        } else {
            if stroke.anchors.count > 2, ToolMath.distance(stroke.anchors[0].point, end) <= radius {
                stroke.anchors[stroke.anchors.count - 1].point = stroke.anchors[0].point
                stroke = Self.closing(stroke)
            }
            guard context.insertOnTop(Node.path(VectorPath(stroke), appearance: context.currentAppearance)) else { return }
        }
        context.commit("Pencil")
    }

    /// Joins the end of `a` to the start of `b` (they meet at one point), through the path API.
    static func join(_ a: Subpath, _ b: Subpath) -> Subpath {
        var second = b
        if let end = a.anchors.last, let start = b.anchors.first, end.point != start.point,
           ToolMath.distance(end.point, start.point) < 0.01 {
            second.anchors[0] = start.applying(CGAffineTransform(translationX: end.point.x - start.point.x,
                                                                 y: end.point.y - start.point.y))
        }
        return VectorPath(subpaths: [a, second]).joiningOpenSubpaths(0, 1).subpaths[0]
    }

    /// Closes an open contour whose last anchor sits on its first, merging the two.
    static func closing(_ sub: Subpath) -> Subpath {
        var closed = sub
        guard closed.anchors.count > 2, let last = closed.anchors.last else { return sub }
        closed.anchors.removeLast()
        closed.anchors[0].handleIn = last.handleIn
        closed.isClosed = true
        return closed
    }

    /// Joins subpath `index` of `path` (whose end the stroke reached) to the endpoint `landing` of another selected
    /// open subpath, which may be in another object. The merged path is written to the frontmost of the two objects
    /// and the other object loses that subpath (or is removed when nothing else is left in it).
    private static func attach(_ path: inout VectorPath, subpath index: Int, to landing: AnchorHit,
                               _ context: any ToolContext, keeping keep: inout NodeID) -> Bool {
        let from = keep
        guard let other = context.document.node(landing.node)?.path else { return false }
        var target = other.subpaths[landing.index.subpath]
        if landing.index.anchor != 0 { target = target.reversed() }
        var joined = path.subpaths[index]
        guard let end = joined.anchors.last, !target.isClosed else { return false }
        target.anchors[0] = target.anchors[0].applying(CGAffineTransform(translationX: end.point.x - target.anchors[0].point.x,
                                                                         y: end.point.y - target.anchors[0].point.y))
        // Keep the stroke's arriving curve, and the target's own outgoing handle.
        joined = join(joined, target)
        if landing.node == from {
            path.subpaths[index] = joined
            path.subpaths.remove(at: landing.index.subpath)
        } else {
            path.subpaths[index] = joined
            var rest = other
            rest.subpaths.remove(at: landing.index.subpath)
            let front = context.document.sortedByPaintOrder([from, landing.node]).last ?? from
            let back = front == from ? landing.node : from
            var frontPath = front == from ? path : rest
            var backPath = front == from ? rest : path
            if front == landing.node {
                // The merged contour moves into the front object.
                frontPath.subpaths.append(joined)
                backPath.subpaths.remove(at: index)
            }
            let (f, b) = (frontPath, backPath)
            context.document.updateNode(front) { n in n.pathContent?.path = f; ToolSupport.dropLiveShape(&n) }
            if b.isEmpty {
                context.document.removeNodes([back])
            } else {
                context.document.updateNode(back) { n in n.pathContent?.path = b; ToolSupport.dropLiveShape(&n) }
            }
            keep = front
            return true
        }
        let result = path
        context.document.updateNode(from) { n in n.pathContent?.path = result; ToolSupport.dropLiveShape(&n) }
        return true
    }

    /// `sub` with the stretch between `start` and `end` replaced by `stroke`, which runs from `start`. Without an
    /// end on the contour, an open contour loses everything past `start` in the stroke's direction. Nil when there
    /// is nothing sensible to replace.
    static func redraw(_ sub: Subpath, from start: PathLocation, to end: PathLocation?, with stroke: Subpath) -> Subpath? {
        func position(_ l: PathLocation) -> Double { Double(l.segment) + l.t }
        var drawn = stroke
        drawn.anchors[0].point = start.point
        drawn.anchors[0].handleIn = start.point
        guard let end else {
            guard !sub.isClosed else { return nil }
            // Keep the side behind the stroke's first direction.
            let tangent = sub.segment(at: start.segment).tangent(at: start.t)
            let first = drawn.anchors[1].point - drawn.anchors[0].point
            let forward = tangent.dx * first.x + tangent.dy * first.y >= 0
            let pieces = sub.pieces(cutAt: [start])
            guard pieces.count == 2 else { return drawn }
            return join(forward ? pieces[0] : pieces[1].reversed(), drawn)
        }
        guard abs(position(start) - position(end)) > 1e-9 else { return nil }
        let last = drawn.anchors.count - 1
        drawn.anchors[last].point = end.point
        drawn.anchors[last].handleOut = end.point
        if sub.isClosed {
            // Two arcs join the points; the one the stroke runs beside is replaced.
            let arcs = sub.pieces(cutAt: [start, end])
            guard arcs.count == 2 else { return nil }
            let middle = VectorPath(drawn).location(atDistance: VectorPath(drawn).length / 2)?.point ?? start.point
            func distance(_ arc: Subpath) -> Double {
                let p = VectorPath(arc).location(atDistance: VectorPath(arc).length / 2)?.point ?? .zero
                return ToolMath.distance(p, middle)
            }
            var kept = distance(arcs[0]) > distance(arcs[1]) ? arcs[0] : arcs[1]
            // Run the kept arc so it ends where the stroke starts.
            if ToolMath.distance(kept.anchors[kept.anchors.count - 1].point, drawn.anchors[0].point) > 1e-6 {
                kept = kept.reversed()
            }
            kept.anchors[kept.anchors.count - 1].point = drawn.anchors[0].point
            return closing(join(kept, drawn))
        }
        var forwardStroke = drawn
        var (a, b) = (start, end)
        if position(start) > position(end) {
            forwardStroke = drawn.reversed()
            (a, b) = (end, start)
        }
        let pieces = sub.pieces(cutAt: [a, b])
        var result = forwardStroke
        if position(a) > 0, let before = pieces.first { result = join(before, result) }
        if position(b) < Double(sub.segmentCount), let after = pieces.last { result = join(result, after) }
        return result
    }

    func cancel(_ context: any ToolContext) {
        samples = nil; down = nil; extending = nil; redrawing = nil
        context.invalidateOverlay()
    }

    func keyDown(_ key: ToolKey, modifiers: ToolModifiers, _ context: any ToolContext) -> Bool {
        guard key == .escape, samples != nil else { return false }
        cancel(context)
        return true
    }

    func overlay(_ context: any ToolContext) -> [OverlayItem] {
        var items: [OverlayItem] = []
        for node in PathPicking.selectedPaths(context).prefix(OverlayKit.outlineLimit) {
            items.append(.path(node.path ?? VectorPath(), OverlayKit.selectionStyle(for: node.id, in: context.document)))
        }
        if let samples {
            items.append(.path(.polygon(samples.all, closed: false), .preview))
        }
        return items
    }

    func cursor(_ context: any ToolContext) -> ToolCursor { .pencil }
}
