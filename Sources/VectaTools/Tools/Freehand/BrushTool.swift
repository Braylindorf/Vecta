// The Paintbrush (B): a freehand centre line stroked at the brush width, whose stroke gets a variable-width
// profile from stylus pressure, or from drawing speed when the device reports no pressure (faster is thinner).
// Starting on an endpoint of a selected open path extends it: the new stretch joins on, the stroke keeps its
// paint and width, and its profile continues with the new stretch's.
import VectaCore

@MainActor
final class BrushTool: Tool {
    let id = ToolID.brush

    private struct Sample {
        var point: CGPoint
        var pressure: Double
        var time: Double
    }

    private var samples: [Sample] = []
    private var drawing = false
    /// The selected open path whose endpoint the stroke started on.
    private var extending: AnchorHit?

    /// The most stops a width profile gets.
    static let maxStops = 12

    func pointerDown(_ e: ToolEvent, _ context: any ToolContext) {
        drawing = true
        let radius = PencilTool.connectRadius * context.pointsPerPixel
        extending = PathPicking.endpoint(at: e.location, radius: radius, among: PathPicking.selectedPaths(context))
        var start = e.location
        if let x = extending, let p = context.document.node(x.node)?.path?[x.index].point { start = p }
        samples = [Sample(point: start, pressure: e.pressure, time: e.timestamp)]
    }

    func pointerDragged(_ e: ToolEvent, _ context: any ToolContext) {
        guard drawing, let last = samples.last else { return }
        guard ToolMath.distance(last.point, e.location) >= 0.5 * context.pointsPerPixel else { return }
        samples.append(Sample(point: e.location, pressure: e.pressure, time: e.timestamp))
        context.invalidateOverlay()
    }

    func pointerUp(_ e: ToolEvent, _ context: any ToolContext) {
        defer { samples = []; drawing = false; extending = nil; context.invalidateOverlay() }
        guard drawing, samples.count >= 2 else { return }
        let tolerance = max(context.options.pencilFidelity, 0.1) * context.pointsPerPixel
        let sub = PathFitter.fit(points: samples.map(\.point), tolerance: tolerance)
        guard sub.anchors.count >= 2 else { return }
        let profile = Self.profile(points: samples.map(\.point), pressures: samples.map(\.pressure),
                                   times: samples.map(\.time))
        if let x = extending, let node = context.document.node(x.node), let path = node.path,
           extend(node, path: path, at: x, with: sub, profile: profile, context) {
            context.commit("Paintbrush")
            return
        }
        let paint = context.currentAppearance.stroke?.paint ?? context.currentAppearance.fill?.paint
            ?? .solid(ToolSupport.documentColor(.black, context))
        let stroke = Stroke(paint, width: context.options.brushWidth, cap: .round, join: .round, widthProfile: profile)
        let node = Node.path(VectorPath(sub), appearance: Appearance(fills: [], strokes: [stroke]))
        guard context.insertOnTop(node) else { return }
        context.commit("Paintbrush")
    }

    /// Joins the new stretch onto the selected path's endpoint and continues its width profile.
    private func extend(_ node: Node, path: VectorPath, at hit: AnchorHit, with stretch: Subpath, profile: [WidthStop],
                        _ context: any ToolContext) -> Bool {
        var existing = path.subpaths[hit.index.subpath]
        guard !existing.isClosed else { return false }
        let atStart = hit.index.anchor == 0 && existing.anchors.count > 1
        if atStart { existing = existing.reversed() }
        var added = stretch
        added.anchors[0].point = existing.anchors[existing.anchors.count - 1].point
        added.anchors[0].handleIn = added.anchors[0].point
        let oldLength = VectorPath(existing).length, newLength = VectorPath(added).length
        var joined = PencilTool.join(existing, added)
        if atStart { joined = joined.reversed() }
        var updated = path
        updated.subpaths[hit.index.subpath] = joined
        let result = updated
        // Only a single-contour path has one profile to continue.
        let continues = path.subpaths.count == 1
        context.document.updateNode(node.id) { n in
            n.pathContent?.path = result
            ToolSupport.dropLiveShape(&n)
            guard continues else { return }
            for i in n.appearance.strokes.indices {
                var oldProfile = n.appearance.strokes[i].widthProfile
                if atStart { oldProfile = Self.reversed(oldProfile) }
                var combined = Self.concatenated(oldProfile, oldLength, profile, newLength)
                if atStart { combined = Self.reversed(combined) }
                n.appearance.strokes[i].widthProfile = combined
            }
        }
        context.selection = Selection(nodes: [node.id])
        return true
    }

    /// The profile of a stroke run backwards.
    static func reversed(_ profile: [WidthStop]) -> [WidthStop] {
        profile.reversed().map { WidthStop(position: 1 - $0.position, left: $0.right, right: $0.left) }
    }

    /// One profile for two stretches laid end to end (lengths in points); an empty profile is a uniform width.
    /// Uniform on both sides stays empty; the result is resampled to at most twice `maxStops` stops.
    static func concatenated(_ a: [WidthStop], _ aLength: Double, _ b: [WidthStop], _ bLength: Double) -> [WidthStop] {
        let total = aLength + bLength
        guard total > 0, !(a.isEmpty && b.isEmpty) else { return [] }
        let uniform = [WidthStop(position: 0, left: 1, right: 1), WidthStop(position: 1, left: 1, right: 1)]
        let first = (a.isEmpty ? uniform : a).map {
            WidthStop(position: $0.position * aLength / total, left: $0.left, right: $0.right)
        }
        let second = (b.isEmpty ? uniform : b).map {
            WidthStop(position: (aLength + $0.position * bLength) / total, left: $0.left, right: $0.right)
        }
        var stops = first + second.drop { stop in first.last.map { abs($0.position - stop.position) < 1e-9 } ?? false }
        let limit = maxStops * 2
        if stops.count > limit {
            let source = stops
            stops = (0..<limit).map { k in
                let position = Double(k) / Double(limit - 1)
                let j = max(1, source.firstIndex { $0.position >= position } ?? source.count - 1)
                let lo = source[j - 1], hi = source[j]
                let span = hi.position - lo.position
                let t = span > 0 ? clamp((position - lo.position) / span, 0, 1) : 0
                return WidthStop(position: position, left: lo.left + (hi.left - lo.left) * t,
                                 right: lo.right + (hi.right - lo.right) * t)
            }
        }
        return stops
    }

    /// The width profile for a stroke: pressure when it varies, else speed; empty when the width is uniform.
    static func profile(points: [CGPoint], pressures: [Double], times: [Double]) -> [WidthStop] {
        let n = points.count
        guard n >= 2 else { return [] }
        var along = [0.0]
        for i in 1..<n { along.append(along[i - 1] + ToolMath.distance(points[i - 1], points[i])) }
        let total = along[n - 1]
        guard total > 0 else { return [] }

        var widths: [Double]
        if pressures.contains(where: { abs($0 - pressures[0]) > 0.02 }) {
            widths = pressures.map { clamp($0, 0.05, 1) }
        } else {
            // Speed in points per second between samples; without timestamps the width stays uniform.
            var speeds = [Double](repeating: 0, count: n)
            var timed = false
            for i in 1..<n {
                let dt = times[i] - times[i - 1]
                if dt > 0 { timed = true; speeds[i] = (along[i] - along[i - 1]) / dt }
            }
            guard timed else { return [] }
            speeds[0] = speeds[min(1, n - 1)]
            let sorted = speeds.sorted()
            let median = max(sorted[sorted.count / 2], 1e-6)
            widths = speeds.map { clamp(1.4 - 0.4 * $0 / median, 0.3, 1.3) }
        }
        // Smooth, then resample at evenly spaced positions.
        let smoothed = widths.indices.map { i in
            let lo = max(0, i - 2), hi = min(n - 1, i + 2)
            return widths[lo...hi].reduce(0, +) / Double(hi - lo + 1)
        }
        let count = min(maxStops, n)
        var stops: [WidthStop] = []
        var j = 0
        for k in 0..<count {
            let position = count == 1 ? 0 : Double(k) / Double(count - 1)
            let target = position * total
            while j < n - 2, along[j + 1] < target { j += 1 }
            let span = along[j + 1] - along[j]
            let t = span > 0 ? clamp((target - along[j]) / span, 0, 1) : 0
            let w = smoothed[j] + (smoothed[j + 1] - smoothed[j]) * t
            stops.append(WidthStop(position: position, left: w, right: w))
        }
        if stops.allSatisfy({ abs($0.left - 1) < 0.01 }) { return [] }
        return stops
    }

    func cancel(_ context: any ToolContext) {
        samples = []; drawing = false; extending = nil
        context.invalidateOverlay()
    }

    func keyDown(_ key: ToolKey, modifiers: ToolModifiers, _ context: any ToolContext) -> Bool {
        guard key == .escape, drawing else { return false }
        cancel(context)
        return true
    }

    func overlay(_ context: any ToolContext) -> [OverlayItem] {
        guard samples.count >= 2 else { return [] }
        return [.path(.polygon(samples.map(\.point), closed: false), OverlayStyle(.preview, width: max(1, context.options.brushWidth * context.viewport.zoom)))]
    }

    func cursor(_ context: any ToolContext) -> ToolCursor { .crosshair }
}
