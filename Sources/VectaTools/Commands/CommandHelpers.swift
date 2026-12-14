import CoreGraphics
import Foundation
import VectaCore

/// Shared tree-mutation, selection, and geometry utilities for `DocumentCommands`.
enum CommandHelpers {
    // MARK: - Selection & Scope

    /// Editable top-level selected node IDs, sorted back-to-front in paint order.
    static func editableTopLevel(_ document: Document, _ selection: Selection) -> [NodeID] {
        document.topLevel(selection.nodes).filter { document.isEditable($0) }
    }

    /// Editable top-level selected nodes paired with their IDs, sorted back-to-front.
    static func editableTopLevelNodes(_ document: Document, _ selection: Selection) -> [Node] {
        editableTopLevel(document, selection).compactMap { document.node($0) }
    }

    /// The last-picked node ID in `selection` resolved to its editable top-level ancestor (or itself).
    static func keyObjectID(in document: Document, selection: Selection, among topLevel: [NodeID]) -> NodeID? {
        let topSet = Set(topLevel)
        for id in selection.nodes.reversed() {
            if topSet.contains(id) { return id }
            if let ancestor = document.ancestors(of: id).first(where: topSet.contains) { return ancestor }
        }
        return topLevel.last
    }

    /// Direct selectable children in the current scope (isolated group or unlocked visible layers), back-to-front.
    static func selectableScopeNodes(in document: Document, environment: CommandEnvironment) -> [Node] {
        if let isolated = environment.isolatedGroup {
            guard document.isEditable(isolated), let group = document.node(isolated)?.group else { return [] }
            return group.children.filter { $0.isVisible && !$0.isLocked }
        }
        var out: [Node] = []
        for layer in document.layers where layer.isVisible && !layer.isLocked {
            for child in layer.children where child.isVisible && !child.isLocked {
                out.append(child)
            }
        }
        return out
    }

    // MARK: - Fast Batched Tree Mutations (single NodeIndex invalidation)

    /// Precomputes which layers and ancestor groups must be traversed to reach `targetIDs`.
    static func traversalPlan(for targetIDs: some Sequence<NodeID>, in document: Document) -> (layers: Set<Int>, groups: Set<NodeID>) {
        var layers = Set<Int>()
        var groups = Set<NodeID>()
        for id in targetIDs {
            guard let loc = document.location(of: id) else { continue }
            layers.insert(loc.layer)
            for ancestor in document.ancestors(of: id) { groups.insert(ancestor) }
        }
        return (layers, groups)
    }

    /// Mutates every node whose ID is in `ids` in a single traversal of `document.layers`.
    /// Returns true if at least one node was visited and mutated.
    @discardableResult
    static func batchUpdateNodes(_ document: inout Document, ids: Set<NodeID>, _ body: (inout Node) -> Void) -> Bool {
        guard !ids.isEmpty else { return false }
        let plan = traversalPlan(for: ids, in: document)
        guard !plan.layers.isEmpty else { return false }
        var touched = false
        func visit(_ nodes: inout [Node]) {
            for i in nodes.indices {
                let id = nodes[i].id
                if ids.contains(id) {
                    body(&nodes[i])
                    touched = true
                }
                if plan.groups.contains(id) {
                    nodes[i].withChildren { visit(&$0) }
                }
            }
        }
        for l in plan.layers.sorted() where document.layers.indices.contains(l) {
            visit(&document.layers[l].children)
        }
        return touched
    }

    /// Rewrites sibling arrays of all parents containing any of `targetIDs` in a single traversal.
    /// `transform` receives the sibling array and the enclosing parent group (nil for a layer's root children),
    /// and returns true if it modified the array.
    @discardableResult
    static func batchMutateSiblings(
        _ document: inout Document,
        containing targetIDs: Set<NodeID>,
        _ transform: (inout [Node], _ parentGroup: GroupContent?) -> Bool
    ) -> Bool {
        guard !targetIDs.isEmpty else { return false }
        var layers = Set<Int>()
        var directParents = Set<NodeID>()
        var descendGroups = Set<NodeID>()
        var touchRootLayers = Set<Int>()

        for id in targetIDs {
            guard let loc = document.location(of: id) else { continue }
            layers.insert(loc.layer)
            let anc = document.ancestors(of: id)
            if let immediate = anc.first {
                directParents.insert(immediate)
                for a in anc { descendGroups.insert(a) }
            } else {
                touchRootLayers.insert(loc.layer)
            }
        }
        guard !layers.isEmpty else { return false }

        var anyChanged = false
        func visitGroup(_ node: inout Node) {
            let id = node.id
            let isDirect = directParents.contains(id)
            guard let g = node.group else { return }
            node.withChildren { children in
                for i in children.indices where descendGroups.contains(children[i].id) {
                    visitGroup(&children[i])
                }
                if isDirect {
                    if transform(&children, g) { anyChanged = true }
                }
            }
        }

        for l in layers.sorted() where document.layers.indices.contains(l) {
            for i in document.layers[l].children.indices where descendGroups.contains(document.layers[l].children[i].id) {
                visitGroup(&document.layers[l].children[i])
            }
            if touchRootLayers.contains(l) {
                if transform(&document.layers[l].children, nil) { anyChanged = true }
            }
        }
        return anyChanged
    }

    /// Replaces `anchorID` with `replacement` in its parent while removing all other IDs in `removing`,
    /// all in one traversal. `removing` must be top-level (no ID is an ancestor of another).
    @discardableResult
    static func replaceNodes(
        _ document: inout Document,
        removing: Set<NodeID>,
        placing replacement: [Node],
        at anchorID: NodeID
    ) -> Bool {
        let allTargets = removing.union([anchorID])
        return batchMutateSiblings(&document, containing: allTargets) { children, _ in
            guard children.contains(where: { allTargets.contains($0.id) }) else { return false }
            var out: [Node] = []
            out.reserveCapacity(children.count + replacement.count)
            for child in children {
                if child.id == anchorID {
                    out.append(contentsOf: replacement)
                } else if !removing.contains(child.id) {
                    out.append(child)
                }
            }
            children = out
            return true
        }
    }

    // MARK: - Geometry & Path Helpers

    /// Outlines a single visible stroke on `path`, honouring dashes, caps, joins, miter limit,
    /// width profile, stroke alignment (center, inside, outside) and the arrowheads on open subpaths, which are
    /// united with the stroke into one filled area as the renderers paint them.
    static func strokeOutline(for path: VectorPath, fillRule: FillRule, stroke: Stroke) -> VectorPath {
        guard stroke.isVisible, stroke.width > 0, !path.isEmpty else { return VectorPath() }
        let body = strokeBody(for: path, fillRule: fillRule, stroke: stroke)
        let arrows = Arrowheads.paths(for: path, stroke: stroke)
        guard !arrows.isEmpty else { return body }
        return VectorPath.union(of: [body] + arrows)
    }

    private static func strokeBody(for path: VectorPath, fillRule: FillRule, stroke: Stroke) -> VectorPath {
        switch stroke.alignment {
        case .center:
            return path.stroked(stroke.geometry)
        case .inside, .outside:
            let closedSubs = path.subpaths.filter(\.isClosed)
            let openSubs = path.subpaths.filter { !$0.isClosed }
            var result = VectorPath()
            if !closedSubs.isEmpty {
                let closedPath = VectorPath(subpaths: closedSubs)
                var doubleGeometry = stroke.geometry
                doubleGeometry.width *= 2
                let band = closedPath.stroked(doubleGeometry)
                let op: BooleanOperation = stroke.alignment == .inside ? .intersection : .difference
                result = band.combined(with: closedPath, op, rule: .nonZero, otherRule: fillRule)
            }
            if !openSubs.isEmpty {
                let openOutline = VectorPath(subpaths: openSubs).stroked(stroke.geometry)
                result = result.isEmpty ? openOutline : result.combined(with: openOutline, .union)
            }
            return result
        }
    }

    /// Expands a path node's visible strokes into filled path nodes, grouped with a fill-only copy
    /// when the node also had visible fills. Returns `nil` when the node has no visible strokes to outline.
    static func outlineStrokes(of node: Node, clearLiveShape: Bool = false) -> Node? {
        guard case .path(var content) = node.content, !content.path.isEmpty else { return nil }
        let visibleStrokes = node.appearance.strokes.filter { $0.isVisible && $0.width > 0 }
        guard !visibleStrokes.isEmpty else { return nil }

        var strokeNodes: [Node] = []
        for stroke in visibleStrokes {
            let outlined = strokeOutline(for: content.path, fillRule: content.fillRule, stroke: stroke)
            guard !outlined.isEmpty else { continue }
            let fill = Fill(stroke.paint, opacity: stroke.opacity, blendMode: stroke.blendMode, isVisible: true)
            let app = Appearance(fills: [fill], strokes: [], effects: [])
            strokeNodes.append(Node.path(outlined, appearance: app, fillRule: .nonZero, liveShape: nil))
        }
        guard !strokeNodes.isEmpty else { return nil }

        let visibleFills = node.appearance.fills.filter(\.isVisible)
        if !visibleFills.isEmpty {
            if clearLiveShape { content.liveShape = nil }
            let fillNode = Node(
                name: "",
                content: .path(content),
                appearance: Appearance(fills: node.appearance.fills, strokes: [], effects: []),
                opacity: 1,
                blendMode: .normal,
                isVisible: node.isVisible,
                isLocked: node.isLocked
            )
            return Node(
                name: node.name,
                content: .group(GroupContent(children: [fillNode] + strokeNodes, isClipGroup: false)),
                appearance: Appearance(fills: [], strokes: [], effects: node.appearance.effects),
                opacity: node.opacity,
                blendMode: node.blendMode,
                isVisible: node.isVisible,
                isLocked: node.isLocked
            )
        } else if strokeNodes.count == 1 {
            var single = strokeNodes[0]
            single.name = node.name
            single.opacity = node.opacity
            single.blendMode = node.blendMode
            single.isVisible = node.isVisible
            single.isLocked = node.isLocked
            single.appearance.effects = node.appearance.effects
            return single
        } else {
            return Node(
                name: node.name,
                content: .group(GroupContent(children: strokeNodes, isClipGroup: false)),
                appearance: Appearance(fills: [], strokes: [], effects: node.appearance.effects),
                opacity: node.opacity,
                blendMode: node.blendMode,
                isVisible: node.isVisible,
                isLocked: node.isLocked
            )
        }
    }

    /// Converts a text node into a group of compound paths (one per non-empty run),
    /// preserving the node's appearance and any per-run fill overrides. Returns `nil` for empty text.
    static func textToOutlineGroup(_ node: Node) -> Node? {
        guard case .text(let textContent) = node.content else { return nil }
        let layout = TextLayout.cached(for: textContent)
        guard !layout.outlines.isEmpty else { return nil }

        var runNodes: [Node] = []
        let hasOverrides = textContent.runs.contains { $0.style.fill != nil }
        if hasOverrides {
            for (i, run) in textContent.runs.enumerated() where i < layout.runOutlines.count {
                let runPath = layout.runOutlines[i]
                guard !runPath.isEmpty else { continue }
                var app = Appearance(fills: node.appearance.fills, strokes: node.appearance.strokes, effects: [])
                if let overrideFill = run.style.fill {
                    app.fills = [Fill(overrideFill)]
                }
                runNodes.append(Node.path(runPath, appearance: app, fillRule: .nonZero, liveShape: nil))
            }
        } else {
            // Emit one compound path per non-empty run (or whole outlines if runs did not split).
            for runPath in layout.runOutlines where !runPath.isEmpty {
                let app = Appearance(fills: node.appearance.fills, strokes: node.appearance.strokes, effects: [])
                runNodes.append(Node.path(runPath, appearance: app, fillRule: .nonZero, liveShape: nil))
            }
            if runNodes.isEmpty {
                let app = Appearance(fills: node.appearance.fills, strokes: node.appearance.strokes, effects: [])
                runNodes.append(Node.path(layout.outlines, appearance: app, fillRule: .nonZero, liveShape: nil))
            }
        }
        guard !runNodes.isEmpty else { return nil }

        return Node(
            name: node.name,
            content: .group(GroupContent(children: runNodes, isClipGroup: false)),
            appearance: Appearance(fills: [], strokes: [], effects: node.appearance.effects),
            opacity: node.opacity,
            blendMode: node.blendMode,
            isVisible: node.isVisible,
            isLocked: node.isLocked
        )
    }

    // MARK: - Paint & Appearance Matching

    /// Compares two paints by visual colour / gradient definition (ignoring document-space gradient endpoints).
    static func paintsMatch(_ a: Paint, _ b: Paint) -> Bool {
        switch (a, b) {
        case (.solid(let ca), .solid(let cb)):
            return ca == cb
        case (.gradient(let ga), .gradient(let gb)):
            return ga.kind == gb.kind && ga.stops == gb.stops && abs(ga.aspectRatio - gb.aspectRatio) < 1e-6
        default:
            return false
        }
    }

    static func fillsMatch(_ a: [Fill], _ b: [Fill]) -> Bool {
        let va = a.filter(\.isVisible), vb = b.filter(\.isVisible)
        guard va.count == vb.count else { return false }
        return zip(va, vb).allSatisfy { fa, fb in
            paintsMatch(fa.paint, fb.paint) && abs(fa.opacity - fb.opacity) < 1e-6 && fa.blendMode == fb.blendMode
        }
    }

    static func strokesMatch(_ a: [Stroke], _ b: [Stroke]) -> Bool {
        let va = a.filter { $0.isVisible && $0.width > 0 }
        let vb = b.filter { $0.isVisible && $0.width > 0 }
        guard va.count == vb.count else { return false }
        return zip(va, vb).allSatisfy { sa, sb in
            paintsMatch(sa.paint, sb.paint)
                && abs(sa.width - sb.width) < 1e-6
                && sa.cap == sb.cap
                && sa.join == sb.join
                && abs(sa.miterLimit - sb.miterLimit) < 1e-6
                && sa.dashes == sb.dashes
                && abs(sa.dashPhase - sb.dashPhase) < 1e-6
                && sa.alignment == sb.alignment
                && sa.widthProfile == sb.widthProfile
                && sa.startArrow == sb.startArrow
                && sa.endArrow == sb.endArrow
                && abs(sa.arrowScale - sb.arrowScale) < 1e-6
                && abs(sa.opacity - sb.opacity) < 1e-6
                && sa.blendMode == sb.blendMode
        }
    }

    static func fillColorMatch(_ a: Appearance, _ b: Appearance) -> Bool {
        let fa = a.fills.last(where: \.isVisible)
        let fb = b.fills.last(where: \.isVisible)
        switch (fa, fb) {
        case (nil, nil): return true
        case (let x?, let y?): return paintsMatch(x.paint, y.paint)
        default: return false
        }
    }

    static func strokeColorMatch(_ a: Appearance, _ b: Appearance) -> Bool {
        let sa = a.strokes.last(where: { $0.isVisible && $0.width > 0 })
        let sb = b.strokes.last(where: { $0.isVisible && $0.width > 0 })
        switch (sa, sb) {
        case (nil, nil): return true
        case (let x?, let y?): return paintsMatch(x.paint, y.paint)
        default: return false
        }
    }

    static func appearancesMatch(_ a: Node, _ b: Node) -> Bool {
        fillsMatch(a.appearance.fills, b.appearance.fills)
            && strokesMatch(a.appearance.strokes, b.appearance.strokes)
            && a.appearance.effects == b.appearance.effects
            && abs(a.opacity - b.opacity) < 1e-6
            && a.blendMode == b.blendMode
    }
}
