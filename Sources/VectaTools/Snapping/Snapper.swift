// Snapping for every tool: smart guides (edges and centres of nearby objects and artboards, anchor points,
// outlines, where paths cross each other and ruler guides, angle guides at multiples of 45° from where a drag or
// segment starts, and equal spacing between objects when moving), ruler guides and the grid, each behind its
// ToolOptions flag. Candidates are collected once per gesture from what is on screen, so a pointer move costs a
// few binary searches and a small grid lookup however large the document is.
import VectaCore

/// What a snap landed on; also the label the smart guide shows.
enum SnapKind: String, Sendable {
    case anchor, center, path, intersect, align, guide, grid, artboard, angle, spacing

    var label: String? {
        switch self {
        case .anchor: "anchor"
        case .center: "center"
        case .path: "path"
        case .intersect: "intersect"
        case .align: "align"
        case .guide: "guide"
        case .artboard: "artboard"
        case .angle: "angle"
        case .spacing: "spacing"
        case .grid: nil
        }
    }
}

@MainActor
final class Snapper {
    /// A vertical (x) or horizontal (y) line something can align to.
    struct Line: Equatable {
        var value: Double
        var kind: SnapKind
        /// Extent along the other axis, so the drawn guide reaches the thing it aligns with.
        var from: Double
        var to: Double
    }

    struct Point: Equatable {
        var point: CGPoint
        var kind: SnapKind
    }

    /// The outcome of one snap query.
    struct Result {
        var point: CGPoint
        var snappedX = false
        var snappedY = false
        var kind: SnapKind?
        var isSnapped: Bool { snappedX || snappedY }
    }

    private(set) var isActive = false
    private var xLines: [Line] = []
    private var yLines: [Line] = []
    private var points: [Point] = []
    private var pointGrid: [Int64: [Int32]] = [:]
    private var pointCell = 16.0
    private var outlines: [(bounds: CGRect, path: VectorPath)] = []
    /// Bounds of the objects on screen, for equal-spacing guides.
    private var boxes: [CGRect] = []
    private var gridStep: Double?
    private var options = ToolOptions()
    private var zoom = 1.0
    private var lockX: Line?
    private var lockY: Line?
    private var lockPoint: Point?
    /// Guide lines and labels for the last snap.
    private(set) var feedback: [OverlayItem] = []

    /// Limits that keep collection fast on huge documents.
    static let maxObjects = 4000
    static let maxPoints = 60000
    static let maxOutlines = 600
    /// The most outline pairs tested for crossings when a gesture begins.
    static let maxCrossingPairs = 4000
    /// Angle guides run at multiples of this many degrees.
    static let angleStep = 45.0

    var overlay: [OverlayItem] { feedback }

    // MARK: Gesture lifetime

    /// Collects candidates for a gesture. `excluding` are the objects being edited (they never snap to
    /// themselves); `extraPoints` are points of the edit itself to align with (the Pen's previous anchors).
    func begin(_ context: any ToolContext, excluding: Set<NodeID> = [], excludingArtboards: Set<NodeID> = [],
               extraPoints: [CGPoint] = [], near focus: CGPoint? = nil) {
        reset()
        options = context.options
        zoom = context.viewport.zoom
        isActive = true
        let anySnapping = options.smartGuides || options.snapToPoint || options.snapToGuides || options.snapToGrid
        guard anySnapping else { return }
        let document = context.document
        let visible = context.viewport.visibleRect(viewSize: context.viewSize)
        let area = visible.insetBy(dx: -visible.width / 2, dy: -visible.height / 2)
        let tolerance = options.snapTolerance / zoom
        pointCell = max(tolerance * 4, 1e-3)

        // Objects on screen, nearest the focus first when there are too many.
        let index = SceneIndex.shared(for: context)
        var nearby = index.candidates(in: area).filter { !excluding.contains(index.entries[$0].id) }
        if nearby.count > Self.maxObjects {
            let f = focus ?? visible.center
            nearby.sort { ToolMath.distance(index.entries[$0].geometry.center, f) < ToolMath.distance(index.entries[$1].geometry.center, f) }
            nearby = Array(nearby.prefix(Self.maxObjects))
        }

        let useAlign = options.smartGuides
        let usePoints = options.smartGuides || options.snapToPoint
        for i in nearby {
            let entry = index.entries[i]
            let b = entry.geometry
            guard !b.isNull else { continue }
            if useAlign {
                for x in [b.minX, b.maxX] { xLines.append(Line(value: x, kind: .align, from: b.minY, to: b.maxY)) }
                for y in [b.minY, b.maxY] { yLines.append(Line(value: y, kind: .align, from: b.minX, to: b.maxX)) }
                xLines.append(Line(value: b.midX, kind: .center, from: b.minY, to: b.maxY))
                yLines.append(Line(value: b.midY, kind: .center, from: b.minX, to: b.maxX))
            }
            if useAlign, boxes.count < Self.maxObjects { boxes.append(b) }
            guard usePoints, let node = document.node(entry.id) else { continue }
            addPoint(b.center, .center)
            collectAnchors(node, excluding: excluding)
            if options.smartGuides || options.snapToGuides, outlines.count < Self.maxOutlines {
                collectOutlines(node, excluding: excluding)
            }
        }
        for board in document.artboards where board.frame.intersects(area) && !excludingArtboards.contains(board.id) {
            let b = board.frame
            if useAlign {
                for x in [b.minX, b.midX, b.maxX] { xLines.append(Line(value: x, kind: .artboard, from: b.minY, to: b.maxY)) }
                for y in [b.minY, b.midY, b.maxY] { yLines.append(Line(value: y, kind: .artboard, from: b.minX, to: b.maxX)) }
            }
            if usePoints {
                for p in [CGPoint(x: b.minX, y: b.minY), CGPoint(x: b.maxX, y: b.minY), CGPoint(x: b.maxX, y: b.maxY),
                          CGPoint(x: b.minX, y: b.maxY)] { addPoint(p, .artboard) }
                addPoint(b.center, .center)
            }
        }
        if useAlign {
            for p in extraPoints {
                xLines.append(Line(value: p.x, kind: .align, from: p.y, to: p.y))
                yLines.append(Line(value: p.y, kind: .align, from: p.x, to: p.x))
            }
        }
        if options.snapToGuides {
            for guide in document.guides {
                switch guide.axis {
                case .vertical: xLines.append(Line(value: guide.position, kind: .guide, from: -.infinity, to: .infinity))
                case .horizontal: yLines.append(Line(value: guide.position, kind: .guide, from: -.infinity, to: .infinity))
                }
            }
            addGuideIntersections(document.guides)
        }
        if options.smartGuides { addPathIntersections() }
        if options.snapToGrid {
            let settings = document.settings
            let step = settings.gridSpacing / Double(max(settings.gridSubdivisions, 1))
            if step > 0 { gridStep = step }
        }
        xLines.sort { $0.value < $1.value }
        yLines.sort { $0.value < $1.value }
        for (i, p) in points.enumerated() { pointGrid[cellKey(p.point), default: []].append(Int32(i)) }
    }

    func end() { reset() }

    private func reset() {
        isActive = false
        xLines.removeAll(); yLines.removeAll(); points.removeAll(); pointGrid.removeAll(); outlines.removeAll(); boxes.removeAll()
        gridStep = nil; lockX = nil; lockY = nil; lockPoint = nil; feedback = []
    }

    // MARK: Collection

    private func addPoint(_ p: CGPoint, _ kind: SnapKind) {
        guard points.count < Self.maxPoints else { return }
        points.append(Point(point: p, kind: kind))
    }

    private func collectAnchors(_ node: Node, excluding: Set<NodeID>) {
        guard node.isVisible, !excluding.contains(node.id) else { return }
        switch node.content {
        case .group(let g): for child in g.children { collectAnchors(child, excluding: excluding) }
        case .path(let p): for sub in p.path.subpaths { for a in sub.anchors { addPoint(a.point, .anchor) } }
        case .text, .image:
            let b = SceneIndex.bounds(of: node).geometry
            for p in [CGPoint(x: b.minX, y: b.minY), CGPoint(x: b.maxX, y: b.minY), CGPoint(x: b.maxX, y: b.maxY),
                      CGPoint(x: b.minX, y: b.maxY)] { addPoint(p, .anchor) }
        }
    }

    private func collectOutlines(_ node: Node, excluding: Set<NodeID>) {
        guard node.isVisible, !excluding.contains(node.id), outlines.count < Self.maxOutlines else { return }
        switch node.content {
        case .group(let g): for child in g.children { collectOutlines(child, excluding: excluding) }
        case .path(let p): outlines.append((p.path.controlBounds, p.path))
        default: break
        }
    }

    /// Where ruler guides cross the outlines of nearby paths.
    private func addGuideIntersections(_ guides: [Guide]) {
        guard !guides.isEmpty else { return }
        for (bounds, path) in outlines {
            let relevant = guides.filter {
                $0.axis == .vertical ? (bounds.minX...bounds.maxX).contains($0.position) : (bounds.minY...bounds.maxY).contains($0.position)
            }
            guard !relevant.isEmpty else { continue }
            for line in path.flattened(tolerance: 0.1) {
                let pts = line.points
                let count = line.isClosed ? pts.count : pts.count - 1
                for i in 0..<max(count, 0) {
                    let a = pts[i], b = pts[(i + 1) % pts.count]
                    for guide in relevant {
                        let (u, v, w) = guide.axis == .vertical ? (a.x, b.x, guide.position) : (a.y, b.y, guide.position)
                        guard (u - w) * (v - w) <= 0, u != v else { continue }
                        let t = (w - u) / (v - u)
                        addPoint(a.mixed(with: b, t), .intersect)
                    }
                }
            }
        }
    }

    /// Where the outlines of nearby paths cross each other.
    private func addPathIntersections() {
        var tested = 0
        for i in outlines.indices {
            for j in (i + 1)..<outlines.count where outlines[i].bounds.intersects(outlines[j].bounds) {
                tested += 1
                if tested > Self.maxCrossingPairs { return }
                for hit in outlines[i].path.intersections(with: outlines[j].path) { addPoint(hit.point, .intersect) }
            }
        }
    }

    // MARK: Queries

    /// Snaps a single point (a drawing tool's pointer, a dragged anchor). With an `origin` (where the segment or
    /// drag being made starts), smart guides also offer the rays from it at multiples of 45°.
    @discardableResult
    func snap(_ p: CGPoint, from origin: CGPoint? = nil) -> Result {
        feedback = []
        guard isActive else { return Result(point: p) }
        let tolerance = options.snapTolerance / zoom
        if let hit = nearestPoint(to: p, tolerance: tolerance) {
            lockPoint = hit; lockX = nil; lockY = nil
            show(hit)
            return Result(point: hit.point, snappedX: true, snappedY: true, kind: hit.kind)
        }
        lockPoint = nil
        if options.smartGuides, let origin, let ray = angleRay(from: origin, to: p, tolerance: tolerance) {
            lockX = nil; lockY = nil
            var onRay = ray.point
            // Where the ray meets an alignment line, take the crossing.
            if let x = nearestLine(xLines, to: onRay.x, tolerance: tolerance, lock: nil), abs(ray.direction.x) > 1e-9 {
                let candidate = origin + ray.direction * ((x.value - origin.x) / ray.direction.x)
                if ToolMath.distance(candidate, p) <= tolerance { onRay = candidate }
            } else if let y = nearestLine(yLines, to: onRay.y, tolerance: tolerance, lock: nil), abs(ray.direction.y) > 1e-9 {
                let candidate = origin + ray.direction * ((y.value - origin.y) / ray.direction.y)
                if ToolMath.distance(candidate, p) <= tolerance { onRay = candidate }
            }
            feedback.append(.line(from: origin, to: onRay + ray.direction * (40 / zoom), .smartGuide))
            feedback.append(.label(ToolMath.degreesLabel(-ray.angle), at: onRay))
            return Result(point: onRay, snappedX: true, snappedY: true, kind: .angle)
        }
        var result = Result(point: p)
        if let x = nearestLine(xLines, to: p.x, tolerance: tolerance, lock: lockX) {
            result.point.x = x.value; result.snappedX = true; result.kind = x.kind; lockX = x
        } else { lockX = nil }
        if let y = nearestLine(yLines, to: p.y, tolerance: tolerance, lock: lockY) {
            result.point.y = y.value; result.snappedY = true; result.kind = result.snappedX ? .intersect : y.kind; lockY = y
        } else { lockY = nil }
        // A point on an outline beats an alignment that is no closer, unless both axes already aligned.
        if !(result.snappedX && result.snappedY), options.smartGuides, let onPath = nearestOutline(to: p, tolerance: tolerance) {
            let axisDistance = min(result.snappedX ? abs(Double(result.point.x - p.x)) : .infinity,
                                   result.snappedY ? abs(Double(result.point.y - p.y)) : .infinity)
            if onPath.distance <= axisDistance + 1e-9 {
                lockX = nil; lockY = nil
                feedback.append(.label("path", at: onPath.point))
                return Result(point: onPath.point, snappedX: true, snappedY: true, kind: .path)
            }
        }
        if let step = gridStep {
            if !result.snappedX { result.point.x = (p.x / step).rounded() * step; result.snappedX = true }
            if !result.snappedY { result.point.y = (p.y / step).rounded() * step; result.snappedY = true }
            result.kind = result.kind ?? .grid
        }
        if let x = lockX { feedback.append(guideLine(x, vertical: true, through: result.point)) }
        if let y = lockY { feedback.append(guideLine(y, vertical: false, through: result.point)) }
        if let label = (lockX != nil || lockY != nil) ? result.kind?.label : nil {
            feedback.append(.label(label, at: result.point))
        }
        return result
    }

    /// The ray from `origin` at a multiple of `angleStep` that `p` lies within `tolerance` of (and in front of).
    private func angleRay(from origin: CGPoint, to p: CGPoint, tolerance: Double) -> (point: CGPoint, direction: CGPoint, angle: Double)? {
        let v = p - origin
        let length = Double(v.length)
        guard length > tolerance * 2 else { return nil }
        let angle = ToolMath.snapAngle(ToolMath.angle(of: v), stepDegrees: Self.angleStep)
        let direction = CGPoint(x: cos(angle), y: sin(angle))
        let along = Double(v.x * direction.x + v.y * direction.y)
        let onRay = origin + direction * along
        guard along > 0, ToolMath.distance(onRay, p) <= tolerance else { return nil }
        // Axis-aligned rays are what the alignment lines already offer; leave those to them.
        guard abs(direction.x) > 1e-9, abs(direction.y) > 1e-9 else { return nil }
        return (onRay, direction, angle)
    }

    /// Snaps a moving selection: `bounds` is its rectangle before the move, `grab` the point under the pointer
    /// when the drag began and `delta` the unsnapped move. Returns the adjusted move. Besides alignment, the moved
    /// box can land at the same spacing its neighbours already have (equal-spacing guides), and the move itself
    /// can follow a 45° ray from where it began.
    func snapMove(bounds: CGRect, grab: CGPoint, delta: CGPoint) -> CGPoint {
        feedback = []
        guard isActive, !bounds.isNull else { return delta }
        let tolerance = options.snapTolerance / zoom
        // The grabbed point lands on an anchor first.
        if options.smartGuides || options.snapToPoint {
            let moved = grab + delta
            if let hit = nearestPoint(to: moved, tolerance: tolerance) {
                lockPoint = hit; lockX = nil; lockY = nil
                show(hit)
                return delta + (hit.point - moved)
            }
            lockPoint = nil
        }
        var d = delta
        let r = bounds.offsetBy(dx: delta.x, dy: delta.y)
        var snappedX = false, snappedY = false
        if let (line, key) = bestKey(xLines, keys: [r.minX, r.midX, r.maxX], tolerance: tolerance, lock: lockX) {
            d.x += line.value - key; lockX = line; snappedX = true
        } else { lockX = nil }
        if let (line, key) = bestKey(yLines, keys: [r.minY, r.midY, r.maxY], tolerance: tolerance, lock: lockY) {
            d.y += line.value - key; lockY = line; snappedY = true
        } else { lockY = nil }
        var spacing: [OverlayItem] = []
        if options.smartGuides {
            if !snappedX, let s = equalSpacing(r, horizontal: true, tolerance: tolerance) {
                d.x += s.shift; snappedX = true; spacing += s.marks
            }
            if !snappedY, let s = equalSpacing(r, horizontal: false, tolerance: tolerance) {
                d.y += s.shift; snappedY = true; spacing += s.marks
            }
            if !snappedX, !snappedY, let ray = angleRay(from: .zero, to: delta, tolerance: tolerance) {
                d = ray.point
                let start = bounds.center
                feedback.append(.line(from: start, to: start + d + ray.direction * (40 / zoom), .smartGuide))
                feedback.append(.label(ToolMath.degreesLabel(-ray.angle), at: start + d))
                return d
            }
        }
        if let step = gridStep {
            if !snappedX { d.x += (r.minX / step).rounded() * step - r.minX }
            if !snappedY { d.y += (r.minY / step).rounded() * step - r.minY }
        }
        feedback += spacing
        let final = bounds.offsetBy(dx: d.x, dy: d.y)
        if let x = lockX { feedback.append(guideLine(x, vertical: true, through: CGPoint(x: x.value, y: final.midY), span: final)) }
        if let y = lockY { feedback.append(guideLine(y, vertical: false, through: CGPoint(x: final.midX, y: y.value), span: final)) }
        return d
    }

    /// The shift along one axis that makes the box's gap to a neighbour equal a gap already there: between its two
    /// neighbours (centred between them), or the gap from the neighbour to the next object beyond it. Neighbours
    /// overlap the box across the axis. Returns the shift and the gap marks to draw.
    private func equalSpacing(_ r: CGRect, horizontal: Bool, tolerance: Double) -> (shift: Double, marks: [OverlayItem])? {
        func low(_ b: CGRect) -> Double { horizontal ? b.minX : b.minY }
        func high(_ b: CGRect) -> Double { horizontal ? b.maxX : b.maxY }
        func across(_ a: CGRect, _ b: CGRect) -> Bool {
            horizontal ? a.minY < b.maxY && b.minY < a.maxY : a.minX < b.maxX && b.minX < a.maxX
        }
        let row = boxes.filter { across($0, r) && !$0.intersects(r) }
        let before = row.filter { high($0) <= low(r) + tolerance }.sorted { high($0) > high($1) }
        let after = row.filter { low($0) >= high(r) - tolerance }.sorted { low($0) < low($1) }
        var options: [(shift: Double, pairs: [(CGRect, CGRect)])] = []
        let size = high(r) - low(r)
        if let a = before.first, let b = after.first {
            let start = (high(a) + low(b) - size) / 2
            if start >= high(a) {
                let moved = horizontal ? r.offsetBy(dx: start - low(r), dy: 0) : r.offsetBy(dx: 0, dy: start - low(r))
                options.append((start - low(r), [(a, moved), (moved, b)]))
            }
        }
        if before.count > 1 {
            let a = before[0], beyond = row.filter { high($0) <= low(a) && across($0, a) }.max { high($0) < high($1) }
            if let beyond {
                let gap = low(a) - high(beyond)
                let shift = high(a) + gap - low(r)
                let moved = horizontal ? r.offsetBy(dx: shift, dy: 0) : r.offsetBy(dx: 0, dy: shift)
                options.append((shift, [(beyond, a), (a, moved)]))
            }
        }
        if after.count > 1 {
            let b = after[0], beyond = row.filter { low($0) >= high(b) && across($0, b) }.min { low($0) < low($1) }
            if let beyond {
                let gap = low(beyond) - high(b)
                let shift = low(b) - gap - high(r)
                let moved = horizontal ? r.offsetBy(dx: shift, dy: 0) : r.offsetBy(dx: 0, dy: shift)
                options.append((shift, [(moved, b), (b, beyond)]))
            }
        }
        guard let best = options.filter({ abs($0.shift) <= tolerance }).min(by: { abs($0.shift) < abs($1.shift) })
        else { return nil }
        var marks: [OverlayItem] = []
        for (a, b) in best.pairs {
            let middle = horizontal ? (max(a.minY, b.minY) + min(a.maxY, b.maxY)) / 2 : (max(a.minX, b.minX) + min(a.maxX, b.maxX)) / 2
            let from = horizontal ? CGPoint(x: a.maxX, y: middle) : CGPoint(x: middle, y: a.maxY)
            let to = horizontal ? CGPoint(x: b.minX, y: middle) : CGPoint(x: middle, y: b.minY)
            marks.append(.line(from: from, to: to, .smartGuide))
        }
        if let last = best.pairs.last {
            let at = horizontal ? CGPoint(x: (last.0.maxX + last.1.minX) / 2, y: last.0.midY)
                : CGPoint(x: last.0.midX, y: (last.0.maxY + last.1.minY) / 2)
            marks.append(.label("spacing", at: at))
        }
        return (best.shift, marks)
    }

    // MARK: Search

    private func cellKey(_ p: CGPoint) -> Int64 {
        let x = Int((p.x / pointCell).rounded(.down).clampedForCell), y = Int((p.y / pointCell).rounded(.down).clampedForCell)
        return (Int64(x) << 32) | Int64(UInt32(truncatingIfNeeded: y))
    }

    private func nearestPoint(to p: CGPoint, tolerance: Double) -> Point? {
        if let lock = lockPoint, ToolMath.distance(lock.point, p) <= tolerance * 1.5 { return lock }
        var best: (Point, Double)?
        let cx = Int((p.x / pointCell).rounded(.down).clampedForCell), cy = Int((p.y / pointCell).rounded(.down).clampedForCell)
        for x in (cx - 1)...(cx + 1) {
            for y in (cy - 1)...(cy + 1) {
                for i in pointGrid[(Int64(x) << 32) | Int64(UInt32(truncatingIfNeeded: y))] ?? [] {
                    let c = points[Int(i)]
                    let d = ToolMath.distance(c.point, p)
                    // Anchors beat centres at the same distance.
                    let bias = c.kind == .anchor || c.kind == .intersect ? 0.0 : 0.01
                    if d <= tolerance, d + bias < (best?.1 ?? .infinity) { best = (c, d + bias) }
                }
            }
        }
        return best?.0
    }

    private func nearestLine(_ lines: [Line], to v: Double, tolerance: Double, lock: Line?) -> Line? {
        if let lock, abs(lock.value - v) <= tolerance * 1.5, lines.contains(lock) { return lock }
        guard !lines.isEmpty else { return nil }
        // Binary search for the first line at or above v - tolerance.
        var lo = 0, hi = lines.count
        while lo < hi { let mid = (lo + hi) / 2; if lines[mid].value < v - tolerance { lo = mid + 1 } else { hi = mid } }
        var best: (Line, Double)?
        var i = lo
        while i < lines.count, lines[i].value <= v + tolerance {
            let d = abs(lines[i].value - v)
            // Ruler guides win ties over smart guides.
            let bias = lines[i].kind == .guide ? 0.0 : 0.001
            if d + bias < (best?.1 ?? .infinity) { best = (lines[i], d + bias) }
            i += 1
        }
        return best?.0
    }

    private func bestKey(_ lines: [Line], keys: [Double], tolerance: Double, lock: Line?) -> (Line, Double)? {
        if let lock, lines.contains(lock), let key = keys.min(by: { abs($0 - lock.value) < abs($1 - lock.value) }),
           abs(key - lock.value) <= tolerance * 1.5 { return (lock, key) }
        var best: (Line, Double, Double)?
        for key in keys {
            if let line = nearestLine(lines, to: key, tolerance: tolerance, lock: nil) {
                let d = abs(line.value - key)
                if d < (best?.2 ?? .infinity) { best = (line, key, d) }
            }
        }
        return best.map { ($0.0, $0.1) }
    }

    private func nearestOutline(to p: CGPoint, tolerance: Double) -> (point: CGPoint, distance: Double)? {
        var best: (point: CGPoint, distance: Double)?
        for (bounds, path) in outlines where bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(p) {
            if let loc = path.nearestLocation(to: p), loc.distance <= tolerance, loc.distance < (best?.distance ?? .infinity) {
                best = (loc.point, loc.distance)
            }
        }
        return best
    }

    // MARK: Feedback

    private func show(_ hit: Point) {
        if let label = hit.kind.label { feedback.append(.label(label, at: hit.point)) }
        feedback.append(.handles([hit.point], .pivot, color: nil))
    }

    private func guideLine(_ line: Line, vertical: Bool, through p: CGPoint, span: CGRect? = nil) -> OverlayItem {
        let along = vertical ? Double(p.y) : Double(p.x)
        var from = line.from.isFinite ? min(line.from, along) : along - 1e5
        var to = line.to.isFinite ? max(line.to, along) : along + 1e5
        if let span {
            from = min(from, vertical ? span.minY : span.minX)
            to = max(to, vertical ? span.maxY : span.maxX)
        }
        let style = line.kind == .guide ? OverlayStyle(.guide) : OverlayStyle.smartGuide
        return vertical
            ? .line(from: CGPoint(x: line.value, y: from), to: CGPoint(x: line.value, y: to), style)
            : .line(from: CGPoint(x: from, y: line.value), to: CGPoint(x: to, y: line.value), style)
    }
}

private extension Double {
    var clampedForCell: Double { Swift.min(Swift.max(self, -1e9), 1e9) }
}
