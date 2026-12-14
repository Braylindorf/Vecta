// The Knife: drag a free line through closed shapes to slice them into separate objects. Option cuts in a
// straight line (Shift with it constrains the angle). With a selection, only selected objects are sliced.
import VectaCore

@MainActor
final class KnifeTool: Tool {
    let id = ToolID.knife

    private var points: [CGPoint] = []
    private var active = false

    func pointerDown(_ e: ToolEvent, _ context: any ToolContext) {
        active = true
        points = [e.location]
    }

    func pointerDragged(_ e: ToolEvent, _ context: any ToolContext) {
        guard active, let first = points.first else { return }
        if e.modifiers.contains(.option) {
            var end = e.location
            if e.modifiers.contains(.shift) { end = ToolMath.constrain(end, from: first, stepDegrees: ToolMath.constrainStep(context.options)) }
            points = [first, end]
        } else if let last = points.last, ToolMath.distance(last, e.location) >= 0.5 * context.pointsPerPixel {
            points.append(e.location)
        }
        context.invalidateOverlay()
    }

    func pointerUp(_ e: ToolEvent, _ context: any ToolContext) {
        defer { active = false; points = []; context.invalidateOverlay() }
        guard active, points.count >= 2 else { return }
        if Self.slice(along: points, context) { context.commit("Knife") }
    }

    /// Slices every target shape the blade crosses completely, along the blade's exact line. Returns whether
    /// anything was cut.
    static func slice(along points: [CGPoint], _ context: any ToolContext) -> Bool {
        let blade = VectorPath.polygon(points, closed: false)
        let area = blade.controlBounds.insetBy(dx: -1, dy: -1)
        let targets = context.selection.isEmpty ? PathPicking.paths(intersecting: area, context) : PathPicking.selectedPaths(context)
        var cut = false
        var selection: [NodeID] = []
        for node in targets {
            guard let content = node.pathContent, content.path.controlBounds.intersects(area),
                  content.path.subpaths.allSatisfy(\.isClosed) else { continue }
            let pieces = content.path.sliced(by: blade, rule: content.fillRule).filter { !$0.isEmpty }
            guard pieces.count >= 2 else { continue }
            cut = true
            context.document.updateNode(node.id) { n in
                n.pathContent = PathContent(path: pieces[0], fillRule: .nonZero)
            }
            selection.append(node.id)
            for piece in pieces.dropFirst().reversed() {
                var copy = node.withNewIDs()
                copy.pathContent = PathContent(path: piece, fillRule: .nonZero)
                if context.document.insert([copy], at: .above(node.id)) { selection.append(copy.id) }
            }
        }
        if cut { context.selection = Selection(nodes: selection) }
        return cut
    }

    func cancel(_ context: any ToolContext) {
        active = false; points = []
        context.invalidateOverlay()
    }

    func keyDown(_ key: ToolKey, modifiers: ToolModifiers, _ context: any ToolContext) -> Bool {
        guard key == .escape, active else { return false }
        cancel(context)
        return true
    }

    func overlay(_ context: any ToolContext) -> [OverlayItem] {
        guard points.count >= 2 else { return [] }
        return [.path(.polygon(points, closed: false), .preview)]
    }

    func cursor(_ context: any ToolContext) -> ToolCursor { .crosshair }
}
