// Context conveniences shared by the tools.
import VectaCore

@MainActor
enum ToolSupport {
    /// Object pick radius in document points.
    static func hitTolerance(_ context: any ToolContext) -> Double { ToolMath.hitRadius * context.pointsPerPixel }
    /// Anchor and handle pick radius in document points.
    static func handleTolerance(_ context: any ToolContext) -> Double { ToolMath.handleRadius * context.pointsPerPixel }

    private static var boundsCache: (nodes: [NodeID], layers: [Layer], bounds: CGRect)?

    /// Geometry bounds of the selected top-level objects. Cached while the selection and document are unchanged,
    /// so hover feedback with a large selection costs nothing per pointer move.
    static func selectionBounds(_ context: any ToolContext) -> CGRect {
        let document = context.document
        let nodes = context.selection.nodes
        if let cache = boundsCache, cache.nodes == nodes, cache.layers == document.layers { return cache.bounds }
        let bounds = document.topLevel(nodes).reduce(CGRect.null) { rect, id in
            guard let node = document.node(id) else { return rect }
            return rect.unionIgnoringNull(SceneIndex.bounds(of: node).geometry)
        }
        boundsCache = (nodes, document.layers, bounds)
        return bounds
    }

    /// The event with other modifier keys (replaying the last drag when Shift or Option changes mid-drag).
    static func event(_ e: ToolEvent, modifiers: ToolModifiers) -> ToolEvent {
        var copy = e
        copy.modifiers = modifiers
        return copy
    }

    /// Restores the document to the last commit but keeps `selection` (selection changes are not undo steps,
    /// so a revert should not undo the click that started the gesture).
    static func revert(_ context: any ToolContext, keeping selection: Selection) {
        context.revert()
        var kept = selection
        kept.prune(to: context.document)
        context.selection = kept
    }

    /// The appearance for a new path: the current one, with a visible stroke (the document's black, 1 pt) when the
    /// shape has no area to fill.
    static func lineAppearance(_ context: any ToolContext) -> Appearance {
        var appearance = context.currentAppearance
        appearance.fills.removeAll()
        if !appearance.strokes.contains(where: \.isVisible) {
            appearance.strokes = [Stroke(.solid(documentColor(.black, context)), width: 1)]
        }
        return appearance
    }

    /// Clears the parametric shape of a path whose anchors were edited directly.
    static func dropLiveShape(_ node: inout Node) {
        if var p = node.pathContent, p.liveShape != nil { p.liveShape = nil; node.pathContent = p }
    }

    /// The name Illustrator gives a new object of this live shape.
    static func shapeName(_ shape: LiveShape?) -> String {
        switch shape {
        case .rectangle(_, let radii, _): radii.contains { $0 > 0 } ? "Rounded Rectangle" : "Rectangle"
        case .ellipse: "Ellipse"
        case .polygon: "Polygon"
        case .star: "Star"
        case .line: "Line"
        case nil: "Path"
        }
    }
}
