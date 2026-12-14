import CoreGraphics
import Foundation
import VectaCore

/// Pathfinder commands: unite, minusFront, minusBack, intersect, exclude,
/// divide, trim, merge, crop, outline.
enum PathfinderCommands {
    private struct Participant {
        var path: VectorPath
        var fillRule: FillRule
        var appearance: Appearance
        var opacity: Double
        var blendMode: BlendMode
    }

    static func availability(
        of operation: PathfinderOperation,
        document: Document,
        selection: Selection,
        environment: CommandEnvironment
    ) -> (enabled: Bool, reason: String?) {
        let topNodes = CommandHelpers.editableTopLevelNodes(document, selection)
        guard !topNodes.isEmpty else {
            return selection.isEmpty
                ? (false, "Select at least two objects for Pathfinder.")
                : (false, "Selected objects are locked or hidden.")
        }
        guard let participants = collectParticipants(from: topNodes) else {
            return (false, "Pathfinder applies to paths, text, and groups of paths.")
        }
        guard participants.count >= 2 else {
            return (false, "Select at least two objects for \(operation.title).")
        }
        if operation == .intersect {
            let common = participants.dropFirst().reduce(participants[0].path.bounds) { acc, p in
                acc.intersection(p.path.bounds)
            }
            if common.isNull || common.isEmpty {
                return (false, "Selected objects do not overlap.")
            }
        } else if operation == .crop {
            let cropBounds = participants.last!.path.bounds
            let anyOverlaps = participants.dropLast().contains { !$0.path.bounds.intersection(cropBounds).isNull }
            if !anyOverlaps {
                return (false, "Nothing overlaps the frontmost cropping object.")
            }
        }
        return (true, nil)
    }

    static func perform(
        _ operation: PathfinderOperation,
        document: inout Document,
        selection: inout Selection,
        environment: CommandEnvironment
    ) -> String? {
        guard availability(of: operation, document: document, selection: selection, environment: environment).enabled else {
            return nil
        }

        let topNodes = CommandHelpers.editableTopLevelNodes(document, selection)
        guard let participants = collectParticipants(from: topNodes),
              participants.count >= 2,
              let backmostTop = topNodes.first,
              let frontmostTop = topNodes.last else { return nil }

        let resultNode: Node?
        let anchorID: NodeID

        switch operation {
        case .unite:
            resultNode = performUnite(participants)
            anchorID = frontmostTop.id

        case .minusFront:
            resultNode = performMinusFront(participants)
            anchorID = backmostTop.id

        case .minusBack:
            resultNode = performMinusBack(participants)
            anchorID = frontmostTop.id

        case .intersect:
            resultNode = performIntersect(participants)
            anchorID = frontmostTop.id

        case .exclude:
            resultNode = performExclude(participants)
            anchorID = frontmostTop.id

        case .divide:
            resultNode = performDivide(participants)
            anchorID = frontmostTop.id

        case .trim:
            resultNode = performTrim(participants)
            anchorID = frontmostTop.id

        case .merge:
            resultNode = performMerge(participants)
            anchorID = frontmostTop.id

        case .crop:
            resultNode = performCrop(participants)
            anchorID = frontmostTop.id

        case .outline:
            resultNode = performOutline(participants, black: DocumentColors.native(.black, document.colorSettings))
            anchorID = frontmostTop.id
        }

        guard let resultNode else { return nil }

        let changed = CommandHelpers.replaceNodes(
            &document,
            removing: Set(topNodes.map(\.id)),
            placing: [resultNode],
            at: anchorID
        )
        guard changed else { return nil }
        selection.set([resultNode.id])
        return operation.title
    }

    // MARK: - Participant Extraction

    /// Flattens selected nodes (converting text and live shapes to paths and expanding groups) back-to-front.
    /// Returns `nil` if an image is encountered.
    private static func collectParticipants(from nodes: [Node]) -> [Participant]? {
        var out: [Participant] = []

        func visit(_ node: Node, parentOpacity: Double) -> Bool {
            guard node.isVisible else { return true }
            let effOpacity = parentOpacity * node.opacity
            switch node.content {
            case .path(let p):
                if !p.path.isEmpty {
                    out.append(Participant(
                        path: p.path,
                        fillRule: p.fillRule,
                        appearance: node.appearance,
                        opacity: effOpacity,
                        blendMode: node.blendMode
                    ))
                }
                return true

            case .text(let t):
                let layout = TextLayout.cached(for: t)
                guard !layout.outlines.isEmpty else { return true }
                let hasOverrides = t.runs.contains { $0.style.fill != nil }
                if hasOverrides {
                    for (i, run) in t.runs.enumerated() where i < layout.runOutlines.count {
                        let runPath = layout.runOutlines[i]
                        guard !runPath.isEmpty else { continue }
                        var app = node.appearance
                        if let fill = run.style.fill { app.fills = [Fill(fill)] }
                        out.append(Participant(
                            path: runPath,
                            fillRule: .nonZero,
                            appearance: app,
                            opacity: effOpacity,
                            blendMode: node.blendMode
                        ))
                    }
                } else {
                    out.append(Participant(
                        path: layout.outlines,
                        fillRule: .nonZero,
                        appearance: node.appearance,
                        opacity: effOpacity,
                        blendMode: node.blendMode
                    ))
                }
                return true

            case .group(let g):
                if g.isClipGroup {
                    guard let clip = g.children.last else { return true }
                    let clipOutline = clip.outline
                    let clipRule = clip.pathContent?.fillRule ?? .nonZero
                    guard !clipOutline.isEmpty else { return true }
                    var inner: [Participant] = []
                    for child in g.children.dropLast() {
                        let savedCount = out.count
                        if !visit(child, parentOpacity: effOpacity) { return false }
                        inner.append(contentsOf: out[savedCount...])
                        out.removeSubrange(savedCount...)
                    }
                    for var entry in inner {
                        let clipped = entry.path.combined(with: clipOutline, .intersection, rule: entry.fillRule, otherRule: clipRule)
                        if !clipped.isEmpty {
                            entry.path = clipped
                            entry.fillRule = .nonZero
                            out.append(entry)
                        }
                    }
                } else {
                    for child in g.children {
                        if !visit(child, parentOpacity: effOpacity) { return false }
                    }
                }
                return true

            case .image:
                return false
            }
        }

        for node in nodes {
            if !visit(node, parentOpacity: 1) { return nil }
        }
        return out
    }

    // MARK: - Shape Modes

    /// A node for a result path with a participant's look.
    private static func resultNode(_ path: VectorPath, like source: Participant, strokes: Bool = true) -> Node {
        var appearance = source.appearance
        if !strokes { appearance.strokes = [] }
        return Node(
            content: .path(PathContent(path: path, fillRule: .nonZero, liveShape: nil)),
            appearance: appearance,
            opacity: source.opacity,
            blendMode: source.blendMode
        )
    }

    /// Keeps every area whose covering participants pass `isKept`, from one arrangement of all of them.
    private static func combine(_ participants: [Participant], keeping isKept: ([Int]) -> Bool) -> VectorPath {
        VectorPath.combining(participants.map(\.path), rules: participants.map(\.fillRule), keeping: isKept)
    }

    private static func performUnite(_ participants: [Participant]) -> Node? {
        let united = VectorPath.union(of: participants.map(\.path), rules: participants.map(\.fillRule))
        guard !united.isEmpty, let front = participants.last else { return nil }
        return resultNode(united, like: front)
    }

    private static func performMinusFront(_ participants: [Participant]) -> Node? {
        let rest = combine(participants) { $0 == [0] }
        guard !rest.isEmpty else { return nil }
        return resultNode(rest, like: participants[0])
    }

    private static func performMinusBack(_ participants: [Participant]) -> Node? {
        let rest = VectorPath.minusBack(participants.map(\.path), rules: participants.map(\.fillRule))
        guard !rest.isEmpty, let front = participants.last else { return nil }
        return resultNode(rest, like: front)
    }

    private static func performIntersect(_ participants: [Participant]) -> Node? {
        let count = participants.count
        let common = combine(participants) { $0.count == count }
        guard !common.isEmpty, let front = participants.last else { return nil }
        return resultNode(common, like: front)
    }

    /// Areas covered by an odd number of participants, as Illustrator's Exclude gives.
    private static func performExclude(_ participants: [Participant]) -> Node? {
        let odd = combine(participants) { !$0.count.isMultiple(of: 2) }
        guard !odd.isEmpty, let front = participants.last else { return nil }
        return resultNode(odd, like: front)
    }

    // MARK: - Pathfinders

    private static func performDivide(_ participants: [Participant]) -> Node? {
        let regions = VectorPath.regions(
            of: participants.map(\.path),
            rules: participants.map(\.fillRule)
        )
        var faces: [(order: Int, node: Node)] = []
        for region in regions where !region.path.isEmpty {
            guard let topIdx = region.sources.max() else { continue }
            faces.append((topIdx, resultNode(region.path, like: participants[topIdx])))
        }
        guard !faces.isEmpty else { return nil }
        faces.sort { $0.order < $1.order }
        return Node.group(faces.map(\.node))
    }

    /// Each participant's visible part (one path per participant, strokes removed), back to front.
    private static func performTrim(_ participants: [Participant]) -> Node? {
        let visible = VectorPath.trimmed(participants.map(\.path), rules: participants.map(\.fillRule))
        let nodes = zip(visible, participants).compactMap { path, source in
            path.isEmpty ? nil : resultNode(path, like: source, strokes: false)
        }
        guard !nodes.isEmpty else { return nil }
        return Node.group(nodes)
    }

    /// Trims, then unites the visible parts of participants with the same fill; parts that do not touch stay
    /// separate objects.
    private static func performMerge(_ participants: [Participant]) -> Node? {
        var groups: [Int] = []
        var representatives: [Int] = []
        for (i, p) in participants.enumerated() {
            if let g = representatives.firstIndex(where: { sameMergeFill(participants[$0], p) }) {
                groups.append(g)
                representatives[g] = i
            } else {
                groups.append(representatives.count)
                representatives.append(i)
            }
        }
        let merged = VectorPath.merged(participants.map(\.path), rules: participants.map(\.fillRule), groups: groups)
        var pieces: [(order: Int, node: Node)] = []
        for (group, path) in merged where !path.isEmpty {
            let source = participants[representatives[group]]
            let order = groups.indices.last { groups[$0] == group } ?? 0
            let components = VectorPath.regions(of: [path], rules: [.nonZero]).map(\.path).filter { !$0.isEmpty }
            for component in components.isEmpty ? [path] : components {
                pieces.append((order, resultNode(component, like: source, strokes: false)))
            }
        }
        guard !pieces.isEmpty else { return nil }
        pieces.sort { $0.order < $1.order }
        return Node.group(pieces.map(\.node))
    }

    private static func sameMergeFill(_ a: Participant, _ b: Participant) -> Bool {
        CommandHelpers.fillsMatch(a.appearance.fills, b.appearance.fills)
            && abs(a.opacity - b.opacity) < 1e-6
            && a.blendMode == b.blendMode
    }

    /// The frontmost participant crops the others, which are trimmed first; strokes are removed.
    private static func performCrop(_ participants: [Participant]) -> Node? {
        let cropped = VectorPath.cropped(participants.map(\.path), rules: participants.map(\.fillRule))
        let nodes = zip(cropped, participants).compactMap { path, source in
            path.isEmpty ? nil : resultNode(path, like: source, strokes: false)
        }
        guard !nodes.isEmpty else { return nil }
        return Node.group(nodes)
    }

    /// Every edge of the participants' outlines between the points where they cross, as an open path that keeps its
    /// curves, stroked with the fill colour of the object it outlined (its stroke colour when it had no fill). Edges
    /// that separate nothing (inside a self-overlapping fill) are dropped; an edge two objects share appears once,
    /// coloured by the front one. An outline nothing crosses stays one closed path.
    private static func performOutline(_ participants: [Participant], black: RGBAColor) -> Node? {
        let paths = participants.map(\.path)
        let rules = participants.map(\.fillRule)
        var cuts: [[[PathLocation]]] = paths.map { $0.subpaths.map { _ in [] } }
        for i in paths.indices {
            let box = paths[i].controlBounds.insetBy(dx: -1, dy: -1)
            for j in paths.indices where j > i && box.intersects(paths[j].controlBounds) {
                for hit in paths[i].intersections(with: paths[j]) {
                    cuts[i][hit.first.subpath].append(hit.first)
                    cuts[j][hit.second.subpath].append(hit.second)
                }
            }
            // The contours of one compound path cut each other too.
            let subpaths = paths[i].subpaths
            for a in subpaths.indices {
                for b in subpaths.indices where b > a {
                    for hit in VectorPath(subpaths[a]).intersections(with: VectorPath(subpaths[b])) {
                        cuts[i][a].append(hit.first)
                        cuts[i][b].append(hit.second)
                    }
                }
            }
        }

        let scale = paths.reduce(CGRect.null) { $0.unionIgnoringNull($1.controlBounds) }
        let probe = max(1e-4, max(scale.width, scale.height) * 1e-6)
        func coverage(_ p: CGPoint) -> [Int] { paths.indices.filter { paths[$0].contains(p, rule: rules[$0]) } }

        struct Edge { var path: Subpath; var source: Int }
        var edges: [Edge] = []
        var keys: [EdgeKey: Int] = [:]
        for (i, path) in paths.enumerated() {
            for (s, sub) in path.subpaths.enumerated() where sub.segmentCount > 0 {
                for piece in sub.pieces(cutAt: cuts[i][s]) {
                    let shape = VectorPath(piece)
                    let length = shape.length
                    guard length > probe, let middle = shape.location(atDistance: length / 2),
                          let tangent = shape.tangent(atDistance: length / 2) else { continue }
                    let normal = CGPoint(x: -tangent.dy * probe, y: tangent.dx * probe)
                    guard coverage(middle.point + normal) != coverage(middle.point - normal) else { continue }
                    let key = edgeKey(piece, middle: middle.point)
                    if let existing = keys[key] {
                        edges[existing].source = max(edges[existing].source, i)
                    } else {
                        keys[key] = edges.count
                        edges.append(Edge(path: piece, source: i))
                    }
                }
            }
        }

        let nodes = edges.map { edge -> Node in
            let source = participants[edge.source]
            let paint = source.appearance.fills.last(where: \.isVisible)?.paint
                ?? source.appearance.strokes.last(where: { $0.isVisible && $0.width > 0 })?.paint
                ?? .solid(black)
            return Node(
                content: .path(PathContent(path: VectorPath(edge.path), fillRule: .nonZero, liveShape: nil)),
                appearance: Appearance(fills: [], strokes: [Stroke(paint, width: 1)], effects: []),
                opacity: source.opacity,
                blendMode: source.blendMode
            )
        }
        guard !nodes.isEmpty else { return nil }
        return Node.group(nodes)
    }

    private struct EdgeKey: Hashable {
        var a: [Int64], b: [Int64], middle: [Int64]
    }

    /// The same edge from either object, in either direction, gets the same key.
    private static func edgeKey(_ piece: Subpath, middle: CGPoint) -> EdgeKey {
        func q(_ p: CGPoint) -> [Int64] { [Int64((p.x * 1000).rounded()), Int64((p.y * 1000).rounded())] }
        let start = q(piece.anchors.first?.point ?? .zero), end = q(piece.anchors.last?.point ?? .zero)
        let (a, b) = start.lexicographicallyPrecedes(end) ? (start, end) : (end, start)
        return EdgeKey(a: a, b: b, middle: q(middle))
    }
}
