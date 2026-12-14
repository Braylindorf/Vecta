// Scissors (C): click on a path to cut it there. A closed path opens; an open path splits into two objects.
import VectaCore

@MainActor
final class ScissorsTool: Tool {
    let id = ToolID.scissors
    private var hoverPoint: CGPoint?

    func pointerDown(_ e: ToolEvent, _ context: any ToolContext) {
        guard let target = target(at: e.location, context), let node = context.document.node(target.node),
              var path = node.path else { return }
        let before = path
        switch target.cut {
        case .anchor(let index):
            path.cut(at: PathLocation(subpath: index.subpath, segment: min(index.anchor, max(0, path.subpaths[index.subpath].segmentCount - 1)),
                                      t: index.anchor < path.subpaths[index.subpath].segmentCount ? 0 : 1,
                                      point: path[index].point))
        case .location(let location): path.cut(at: location)
        }
        guard path != before else { return }
        var selected = [node.id]
        if before.subpaths.count == 1, path.subpaths.count == 2 {
            // An open path cut in two becomes two objects.
            var second = node.withNewIDs()
            second.pathContent = PathContent(path: VectorPath(path.subpaths[1]), fillRule: node.pathContent?.fillRule ?? .nonZero)
            path.subpaths.removeLast()
            context.document.insert([second], at: .above(node.id))
            selected.append(second.id)
        }
        let result = path
        context.document.updateNode(node.id) { n in n.pathContent?.path = result; ToolSupport.dropLiveShape(&n) }
        context.selection = Selection(nodes: selected)
        context.commit("Cut Path")
        context.invalidateOverlay()
    }

    private enum Cut { case anchor(AnchorIndex), location(PathLocation) }

    private func target(at p: CGPoint, _ context: any ToolContext) -> (node: NodeID, cut: Cut)? {
        let radius = ToolSupport.handleTolerance(context)
        let candidates = PathPicking.selectedPaths(context) + PathPicking.paths(near: p, radius: radius, context)
        if let a = PathPicking.anchor(at: p, radius: radius, among: candidates) { return (a.node, .anchor(a.index)) }
        if let s = PathPicking.segment(at: p, radius: ToolSupport.hitTolerance(context), among: candidates) {
            return (s.node, .location(s.location))
        }
        return nil
    }

    func pointerMoved(_ e: ToolEvent, _ context: any ToolContext) {
        var point: CGPoint?
        if let t = target(at: e.location, context), let path = context.document.node(t.node)?.path {
            switch t.cut {
            case .anchor(let i): point = path[i].point
            case .location(let l): point = l.point
            }
        }
        if point != hoverPoint { hoverPoint = point; context.invalidateOverlay() }
    }

    func overlay(_ context: any ToolContext) -> [OverlayItem] {
        var items: [OverlayItem] = []
        for node in PathPicking.selectedPaths(context).prefix(OverlayKit.outlineLimit) {
            guard let path = node.path else { continue }
            let color = OverlayKit.layerColor(of: node.id, in: context.document)
            items.append(.path(path, OverlayStyle(.selection, color: color)))
            items += OverlayKit.anchors(of: path, selected: [], color: color)
        }
        if let p = hoverPoint { items.append(.handles([p], .pivot, color: nil)) }
        return items
    }

    func cursor(_ context: any ToolContext) -> ToolCursor { .scissors }
}
