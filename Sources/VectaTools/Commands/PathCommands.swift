import CoreGraphics
import Foundation
import VectaCore

/// Path commands: join, average, reversePath, closePath, outlineStroke,
/// offsetPath, simplify, addAnchorPoints, cleanUp.
enum PathCommands {
    private static let epsilon = 1e-6
    private static let coincidentTolerance = 1e-4

    static func availability(
        of command: EditCommand,
        document: Document,
        selection: Selection,
        environment: CommandEnvironment
    ) -> (enabled: Bool, reason: String?) {
        switch command {
        case .join:
            return joinAvailability(document: document, selection: selection)

        case .average:
            return averagePlan(document: document, selection: selection).availability

        case .reversePath:
            let paths = editablePathTargets(document: document, selection: selection)
            let canReverse = paths.contains { node in
                node.path?.subpaths.contains { $0.anchors.count >= 2 } == true
            }
            return canReverse ? (true, nil) : (false, "Select a path with at least two anchors.")

        case .closePath:
            let paths = editablePathTargets(document: document, selection: selection)
            let hasOpen = paths.contains { node in
                node.path?.subpaths.contains { !$0.isClosed && $0.anchors.count >= 2 } == true
            }
            return hasOpen ? (true, nil) : (false, "Select an open path to close.")

        case .outlineStroke:
            let paths = editablePathTargets(document: document, selection: selection)
            let hasStroke = paths.contains { node in
                guard let path = node.path, !path.isEmpty else { return false }
                return node.appearance.strokes.contains { $0.isVisible && $0.width > 0 }
            }
            return hasStroke ? (true, nil) : (false, "Select a stroked path first.")

        case .offsetPath(let distance, _, let miterLimit):
            if abs(distance) < 1e-9 { return (false, "Offset distance is zero.") }
            if miterLimit <= 0 { return (false, "Miter limit must be positive.") }
            let paths = editablePathTargets(document: document, selection: selection)
            let hasNonEmpty = paths.contains { $0.path?.isEmpty == false }
            return hasNonEmpty ? (true, nil) : (false, "Select a path to offset.")

        case .simplify(let tolerance):
            if tolerance <= 0 { return (false, "Tolerance must be positive.") }
            let paths = editablePathTargets(document: document, selection: selection)
            let hasPath = paths.contains { ($0.path?.anchorCount ?? 0) >= 2 }
            return hasPath ? (true, nil) : (false, "Select a path to simplify.")

        case .addAnchorPoints:
            let paths = editablePathTargets(document: document, selection: selection)
            let hasSegment = paths.contains { node in
                node.path?.subpaths.contains { $0.segmentCount >= 1 } == true
            }
            return hasSegment ? (true, nil) : (false, "Select a path with at least one segment.")

        case .cleanUp:
            return hasCleanableItems(in: document, environment: environment)
                ? (true, nil)
                : (false, "Nothing to clean up.")

        default:
            return (false, "Unsupported command.")
        }
    }

    static func perform(
        _ command: EditCommand,
        document: inout Document,
        selection: inout Selection,
        environment: CommandEnvironment
    ) -> String? {
        guard availability(of: command, document: document, selection: selection, environment: environment).enabled else {
            return nil
        }

        switch command {
        case .join:
            return performJoin(document: &document, selection: &selection)

        case .average:
            return performAverage(document: &document, selection: &selection)

        case .reversePath:
            let targetIDs = Set(editablePathTargets(document: document, selection: selection).compactMap { node in
                node.path?.subpaths.contains { $0.anchors.count >= 2 } == true ? node.id : nil
            })
            guard !targetIDs.isEmpty else { return nil }
            CommandHelpers.batchUpdateNodes(&document, ids: targetIDs) { node in
                guard var pc = node.pathContent else { return }
                pc.path = pc.path.reversed()
                pc.liveShape = nil
                node.content = .path(pc)
            }
            return command.title

        case .closePath:
            let targetIDs = Set(editablePathTargets(document: document, selection: selection).compactMap { node in
                node.path?.subpaths.contains { !$0.isClosed && $0.anchors.count >= 2 } == true ? node.id : nil
            })
            guard !targetIDs.isEmpty else { return nil }
            CommandHelpers.batchUpdateNodes(&document, ids: targetIDs) { node in
                guard var pc = node.pathContent else { return }
                for i in pc.path.subpaths.indices where !pc.path.subpaths[i].isClosed && pc.path.subpaths[i].anchors.count >= 2 {
                    pc.path.subpaths[i].isClosed = true
                }
                pc.liveShape = nil
                node.content = .path(pc)
            }
            return command.title

        case .outlineStroke:
            return performOutlineStroke(document: &document, selection: &selection)

        case .offsetPath(let distance, let join, let miterLimit):
            return performOffsetPath(distance: distance, join: join, miterLimit: miterLimit,
                                     document: &document, selection: &selection)

        case .simplify(let tolerance):
            return performSimplify(tolerance: tolerance, document: &document, selection: &selection)

        case .addAnchorPoints:
            return performAddAnchorPoints(document: &document, selection: &selection)

        case .cleanUp:
            return performCleanUp(document: &document, selection: &selection, environment: environment)

        default:
            return nil
        }
    }

    // MARK: - Target Resolution

    /// Collects editable path nodes from `editableTopLevel(document, selection)`, recursing into non-clip groups
    /// and the clipped children of clip groups (never touching a clip group's clipping shape).
    private static func editablePathTargets(document: Document, selection: Selection) -> [Node] {
        var out: [Node] = []
        func collect(_ node: Node) {
            guard node.isVisible, !node.isLocked else { return }
            switch node.content {
            case .path:
                out.append(node)
            case .group(let g):
                let children = g.isClipGroup ? Array(g.children.dropLast()) : g.children
                for child in children { collect(child) }
            case .text, .image:
                break
            }
        }
        for node in CommandHelpers.editableTopLevelNodes(document, selection) {
            collect(node)
        }
        return out
    }

    // MARK: - Join

    private struct SelectedEndpoint {
        var nodeID: NodeID
        var index: AnchorIndex
        var isStart: Bool
        var point: CGPoint
    }

    private static func selectedOpenEndpoints(in document: Document, selection: Selection) -> (totalSelected: Int, endpoints: [SelectedEndpoint]) {
        var total = 0
        var endpoints: [SelectedEndpoint] = []
        for (nodeID, indices) in selection.anchors {
            guard document.isEditable(nodeID), let path = document.node(nodeID)?.path else { continue }
            for idx in indices {
                guard idx.subpath < path.subpaths.count else { continue }
                let sub = path.subpaths[idx.subpath]
                guard idx.anchor < sub.anchors.count else { continue }
                total += 1
                if !sub.isClosed && (idx.anchor == 0 || idx.anchor == sub.anchors.count - 1) {
                    endpoints.append(SelectedEndpoint(
                        nodeID: nodeID,
                        index: idx,
                        isStart: idx.anchor == 0,
                        point: sub.anchors[idx.anchor].point
                    ))
                }
            }
        }
        return (total, endpoints)
    }

    private static func joinAvailability(document: Document, selection: Selection) -> (enabled: Bool, reason: String?) {
        if selection.hasAnchors {
            let (total, endpoints) = selectedOpenEndpoints(in: document, selection: selection)
            if total == 2 && endpoints.count == 2 {
                return (true, nil)
            }
            return (false, "Select two open endpoints to join.")
        }

        let topNodes = CommandHelpers.editableTopLevelNodes(document, selection)
        let pathNodes = topNodes.filter { $0.pathContent != nil }
        var openCount = 0
        var closableSingle = false
        for node in pathNodes {
            guard let path = node.path else { continue }
            for sub in path.subpaths where !sub.isClosed && !sub.anchors.isEmpty {
                openCount += 1
                if sub.anchors.count >= 2 { closableSingle = true }
            }
        }
        if openCount >= 2 || (openCount == 1 && closableSingle) {
            return (true, nil)
        }
        return (false, "Select open paths to join.")
    }

    private static func performJoin(document: inout Document, selection: inout Selection) -> String? {
        if selection.hasAnchors {
            let (total, endpoints) = selectedOpenEndpoints(in: document, selection: selection)
            guard total == 2, endpoints.count == 2 else { return nil }
            let e1 = endpoints[0], e2 = endpoints[1]

            // Case 1: Two endpoints of the same open subpath -> close it.
            if e1.nodeID == e2.nodeID && e1.index.subpath == e2.index.subpath {
                CommandHelpers.batchUpdateNodes(&document, ids: [e1.nodeID]) { node in
                    guard var pc = node.pathContent else { return }
                    pc.path.subpaths[e1.index.subpath] = closeOpenSubpath(pc.path.subpaths[e1.index.subpath])
                    pc.liveShape = nil
                    node.content = .path(pc)
                }
                selection.set([e1.nodeID])
                return EditCommand.join.title
            }

            // Case 2: Endpoints of two different subpaths in the same node -> merge subpaths.
            if e1.nodeID == e2.nodeID {
                let firstIdx = min(e1.index.subpath, e2.index.subpath)
                let secondIdx = max(e1.index.subpath, e2.index.subpath)
                let epA = e1.index.subpath == firstIdx ? e1 : e2
                let epB = e1.index.subpath == firstIdx ? e2 : e1
                CommandHelpers.batchUpdateNodes(&document, ids: [e1.nodeID]) { node in
                    guard var pc = node.pathContent else { return }
                    let merged = mergeOpenSubpaths(
                        pc.path.subpaths[firstIdx], connectStartOfA: epA.isStart,
                        pc.path.subpaths[secondIdx], connectStartOfB: epB.isStart
                    )
                    pc.path.subpaths[firstIdx] = merged
                    pc.path.subpaths.remove(at: secondIdx)
                    pc.liveShape = nil
                    node.content = .path(pc)
                }
                selection.set([e1.nodeID])
                return EditCommand.join.title
            }

            // Case 3: Endpoints of two different path nodes -> merge into frontmost node.
            let ordered = document.sortedByPaintOrder([e1.nodeID, e2.nodeID])
            guard ordered.count == 2 else { return nil }
            let backID = ordered[0], frontID = ordered[1]
            let epFront = e1.nodeID == frontID ? e1 : e2
            let epBack = e1.nodeID == backID ? e1 : e2
            guard var frontNode = document.node(frontID), var frontPC = frontNode.pathContent,
                  var backNode = document.node(backID), var backPC = backNode.pathContent else { return nil }

            let merged = mergeOpenSubpaths(
                frontPC.path.subpaths[epFront.index.subpath], connectStartOfA: epFront.isStart,
                backPC.path.subpaths[epBack.index.subpath], connectStartOfB: epBack.isStart
            )
            frontPC.path.subpaths[epFront.index.subpath] = merged
            frontPC.liveShape = nil
            frontNode.content = .path(frontPC)

            backPC.path.subpaths.remove(at: epBack.index.subpath)
            backPC.liveShape = nil
            backNode.content = .path(backPC)

            if backPC.path.subpaths.isEmpty {
                CommandHelpers.replaceNodes(&document, removing: [backID, frontID], placing: [frontNode], at: frontID)
            } else {
                CommandHelpers.batchUpdateNodes(&document, ids: [frontID, backID]) { node in
                    if node.id == frontID { node = frontNode }
                    else if node.id == backID { node = backNode }
                }
            }
            selection.set([frontID])
            return EditCommand.join.title
        }

        // Object selection mode.
        let topNodes = CommandHelpers.editableTopLevelNodes(document, selection)
        let pathNodes = topNodes.filter { $0.pathContent != nil }
        struct OpenEntry {
            var nodeID: NodeID
            var subpath: Subpath
        }
        var openEntries: [OpenEntry] = []
        var closedSubpathsByNode: [NodeID: [Subpath]] = [:]
        var participatingNodeIDs: [NodeID] = []

        for node in pathNodes {
            guard let path = node.path else { continue }
            var hadOpen = false
            var closed: [Subpath] = []
            for sub in path.subpaths {
                if !sub.isClosed && !sub.anchors.isEmpty {
                    openEntries.append(OpenEntry(nodeID: node.id, subpath: sub))
                    hadOpen = true
                } else if !sub.anchors.isEmpty {
                    closed.append(sub)
                }
            }
            if hadOpen {
                participatingNodeIDs.append(node.id)
                closedSubpathsByNode[node.id] = closed
            }
        }

        guard let survivorID = participatingNodeIDs.last else { return nil }

        // Single open subpath -> close it.
        if openEntries.count == 1 {
            guard openEntries[0].subpath.anchors.count >= 2 else { return nil }
            let closed = closeOpenSubpath(openEntries[0].subpath)
            CommandHelpers.batchUpdateNodes(&document, ids: [survivorID]) { node in
                guard var pc = node.pathContent else { return }
                pc.path.subpaths = (closedSubpathsByNode[survivorID] ?? []) + [closed]
                pc.liveShape = nil
                node.content = .path(pc)
            }
            selection.set([survivorID])
            return EditCommand.join.title
        }

        guard openEntries.count >= 2 else { return nil }

        // Iteratively join the nearest pair of endpoints between two distinct open subpaths.
        var working = openEntries.map(\.subpath)
        while working.count > 1 {
            var bestI = 0, bestJ = 1
            var bestStartI = false, bestStartJ = true
            var bestDist = Double.infinity

            for i in 0..<working.count {
                let aStart = working[i].anchors.first!.point
                let aEnd = working[i].anchors.last!.point
                for j in (i + 1)..<working.count {
                    let bStart = working[j].anchors.first!.point
                    let bEnd = working[j].anchors.last!.point
                    let pairs: [(Bool, Bool, CGFloat)] = [
                        (false, true, aEnd.distance(to: bStart)),
                        (false, false, aEnd.distance(to: bEnd)),
                        (true, true, aStart.distance(to: bStart)),
                        (true, false, aStart.distance(to: bEnd)),
                    ]
                    for (si, sj, d) in pairs where Double(d) < bestDist {
                        bestDist = Double(d); bestI = i; bestJ = j; bestStartI = si; bestStartJ = sj
                    }
                }
            }

            let merged = mergeOpenSubpaths(
                working[bestI], connectStartOfA: bestStartI,
                working[bestJ], connectStartOfB: bestStartJ
            )
            working[bestI] = merged
            working.remove(at: bestJ)
        }

        guard var survivor = document.node(survivorID), var survivorPC = survivor.pathContent else { return nil }
        survivorPC.path.subpaths = (closedSubpathsByNode[survivorID] ?? []) + working
        survivorPC.liveShape = nil
        survivor.content = .path(survivorPC)

        var nodesToRemove = Set<NodeID>()
        var nodesToUpdate: [NodeID: [Subpath]] = [:]
        for id in participatingNodeIDs where id != survivorID {
            let remaining = closedSubpathsByNode[id] ?? []
            if remaining.isEmpty {
                nodesToRemove.insert(id)
            } else {
                nodesToUpdate[id] = remaining
            }
        }

        if !nodesToRemove.isEmpty {
            CommandHelpers.replaceNodes(
                &document,
                removing: nodesToRemove.union([survivorID]),
                placing: [survivor],
                at: survivorID
            )
        } else {
            CommandHelpers.batchUpdateNodes(&document, ids: [survivorID]) { $0 = survivor }
        }
        if !nodesToUpdate.isEmpty {
            CommandHelpers.batchUpdateNodes(&document, ids: Set(nodesToUpdate.keys)) { node in
                guard var pc = node.pathContent, let rem = nodesToUpdate[node.id] else { return }
                pc.path.subpaths = rem
                pc.liveShape = nil
                node.content = .path(pc)
            }
        }

        selection.set([survivorID])
        return EditCommand.join.title
    }

    private static func closeOpenSubpath(_ sub: Subpath) -> Subpath {
        var copy = sub
        if copy.anchors.count >= 3,
           let first = copy.anchors.first,
           let last = copy.anchors.last,
           first.point.distance(to: last.point) < coincidentTolerance {
            let mid = first.point.mixed(with: last.point, 0.5)
            copy.anchors[0] = Anchor(
                point: mid,
                handleIn: last.hasHandleIn ? last.handleIn : mid,
                handleOut: first.hasHandleOut ? first.handleOut : mid,
                kind: .corner
            )
            copy.anchors.removeLast()
        }
        copy.isClosed = true
        return copy
    }

    /// Merges two open subpaths by connecting the specified endpoint of `a` to the specified endpoint of `b`.
    /// Endpoints closer than `coincidentTolerance` become one anchor; a wider gap gets a straight segment.
    private static func mergeOpenSubpaths(
        _ a: Subpath, connectStartOfA: Bool,
        _ b: Subpath, connectStartOfB: Bool
    ) -> Subpath {
        guard let endA = (connectStartOfA ? a.anchors.first : a.anchors.last),
              let startB = (connectStartOfB ? b.anchors.first : b.anchors.last) else {
            return Subpath(anchors: a.anchors + b.anchors, isClosed: false)
        }
        var second = b
        let gap = endA.point - startB.point
        if Double(gap.length) < coincidentTolerance {
            let i = connectStartOfB ? 0 : second.anchors.count - 1
            second.anchors[i] = second.anchors[i].applying(CGAffineTransform(translationX: gap.x, y: gap.y))
        }
        return VectorPath(subpaths: [a, second])
            .joiningOpenSubpaths(0, 1, reversingFirst: connectStartOfA, reversingSecond: !connectStartOfB)
            .subpaths[0]
    }

    // MARK: - Average

    private static func averagePlan(
        document: Document,
        selection: Selection
    ) -> (availability: (enabled: Bool, reason: String?), valid: [NodeID: Set<AnchorIndex>], mean: CGPoint) {
        var valid: [NodeID: Set<AnchorIndex>] = [:]
        var points: [CGPoint] = []
        for (nodeID, indices) in selection.anchors {
            guard document.isEditable(nodeID), let path = document.node(nodeID)?.path else { continue }
            var nodeValid = Set<AnchorIndex>()
            for idx in indices {
                guard idx.subpath < path.subpaths.count, idx.anchor < path.subpaths[idx.subpath].anchors.count else { continue }
                nodeValid.insert(idx)
                points.append(path[idx].point)
            }
            if !nodeValid.isEmpty { valid[nodeID] = nodeValid }
        }
        guard points.count >= 2 else {
            return ((false, "Select at least two anchor points to average."), [:], .zero)
        }
        let sumX = points.reduce(0.0) { $0 + Double($1.x) }
        let sumY = points.reduce(0.0) { $0 + Double($1.y) }
        let mean = CGPoint(x: sumX / Double(points.count), y: sumY / Double(points.count))
        let anyMoves = points.contains { Double($0.distance(to: mean)) > epsilon }
        if !anyMoves {
            return ((false, "Selected anchors are already at the same point."), [:], mean)
        }
        return ((true, nil), valid, mean)
    }

    private static func performAverage(document: inout Document, selection: inout Selection) -> String? {
        let plan = averagePlan(document: document, selection: selection)
        guard plan.availability.enabled, !plan.valid.isEmpty else { return nil }
        let mean = plan.mean
        CommandHelpers.batchUpdateNodes(&document, ids: Set(plan.valid.keys)) { node in
            guard var pc = node.pathContent, let indices = plan.valid[node.id] else { return }
            for idx in indices {
                var anchor = pc.path[idx]
                let delta = mean - anchor.point
                anchor.point = mean
                anchor.handleIn = anchor.handleIn + delta
                anchor.handleOut = anchor.handleOut + delta
                pc.path[idx] = anchor
            }
            pc.liveShape = nil
            node.content = .path(pc)
        }
        return EditCommand.average.title
    }

    // MARK: - Outline Stroke

    private static func performOutlineStroke(document: inout Document, selection: inout Selection) -> String? {
        let topIDs = CommandHelpers.editableTopLevel(document, selection)
        guard !topIDs.isEmpty else { return nil }
        let topSet = Set(topIDs)
        var replacementForTop: [NodeID: Node] = [:]

        func transform(_ node: Node) -> (node: Node, changed: Bool) {
            guard node.isVisible, !node.isLocked else { return (node, false) }
            switch node.content {
            case .path:
                if let outlined = CommandHelpers.outlineStrokes(of: node, clearLiveShape: false) {
                    return (outlined, true)
                }
                return (node, false)
            case .group(let g):
                let limit = g.isClipGroup ? max(0, g.children.count - 1) : g.children.count
                var anyChanged = false
                var newChildren = g.children
                for i in 0..<limit {
                    let (updated, changed) = transform(g.children[i])
                    if changed { newChildren[i] = updated; anyChanged = true }
                }
                guard anyChanged else { return (node, false) }
                var copy = node
                copy.withChildren { $0 = newChildren }
                return (copy, true)
            case .text, .image:
                return (node, false)
            }
        }

        for id in topIDs {
            guard let node = document.node(id) else { continue }
            let (updated, changed) = transform(node)
            if changed { replacementForTop[id] = updated }
        }
        guard !replacementForTop.isEmpty else { return nil }

        let targetIDs = Set(replacementForTop.keys)
        CommandHelpers.batchMutateSiblings(&document, containing: targetIDs) { children, _ in
            guard children.contains(where: { targetIDs.contains($0.id) }) else { return false }
            for i in children.indices {
                if let rep = replacementForTop[children[i].id] {
                    children[i] = rep
                }
            }
            return true
        }

        let nextSelection = topIDs.map { id in
            topSet.contains(id) ? (replacementForTop[id]?.id ?? id) : id
        }
        selection.set(nextSelection)
        return EditCommand.outlineStroke.title
    }

    // MARK: - Offset Path

    private static func performOffsetPath(
        distance: Double,
        join: LineJoin,
        miterLimit: Double,
        document: inout Document,
        selection: inout Selection
    ) -> String? {
        let targets = editablePathTargets(document: document, selection: selection)
        guard !targets.isEmpty else { return nil }

        var offsetNodeByOriginal: [NodeID: Node] = [:]
        for node in targets {
            guard let pc = node.pathContent, !pc.path.isEmpty else { continue }
            let offsetGeom = pc.path.offset(by: distance, join: join, miterLimit: miterLimit)
            guard !offsetGeom.isEmpty else { continue }
            let offsetNode = Node(
                name: node.name,
                content: .path(PathContent(path: offsetGeom, fillRule: .nonZero, liveShape: nil)),
                appearance: node.appearance,
                opacity: node.opacity,
                blendMode: node.blendMode,
                isVisible: node.isVisible,
                isLocked: node.isLocked
            )
            offsetNodeByOriginal[node.id] = offsetNode
        }
        guard !offsetNodeByOriginal.isEmpty else { return nil }

        let origIDs = Set(offsetNodeByOriginal.keys)
        let insertBelow = distance > 0
        CommandHelpers.batchMutateSiblings(&document, containing: origIDs) { children, _ in
            guard children.contains(where: { origIDs.contains($0.id) }) else { return false }
            var out: [Node] = []
            out.reserveCapacity(children.count + origIDs.count)
            for child in children {
                if let offsetNode = offsetNodeByOriginal[child.id] {
                    if insertBelow {
                        out.append(offsetNode)
                        out.append(child)
                    } else {
                        out.append(child)
                        out.append(offsetNode)
                    }
                } else {
                    out.append(child)
                }
            }
            children = out
            return true
        }

        let newIDs = targets.compactMap { offsetNodeByOriginal[$0.id]?.id }
        selection.set(newIDs)
        return EditCommand.offsetPath(distance: distance, join: join, miterLimit: miterLimit).title
    }

    // MARK: - Simplify

    private static func performSimplify(
        tolerance: Double,
        document: inout Document,
        selection: inout Selection
    ) -> String? {
        let targets = editablePathTargets(document: document, selection: selection)
        var simplifiedByID: [NodeID: VectorPath] = [:]
        for node in targets {
            guard let path = node.path, path.anchorCount >= 2 else { continue }
            let simplified = path.simplified(tolerance: tolerance)
            if !simplified.isEmpty && simplified != path {
                simplifiedByID[node.id] = simplified
            }
        }
        guard !simplifiedByID.isEmpty else { return nil }

        CommandHelpers.batchUpdateNodes(&document, ids: Set(simplifiedByID.keys)) { node in
            guard var pc = node.pathContent, let simplified = simplifiedByID[node.id] else { return }
            pc.path = simplified
            pc.liveShape = nil
            node.content = .path(pc)
        }
        return EditCommand.simplify(tolerance: tolerance).title
    }

    // MARK: - Add Anchor Points

    private static func performAddAnchorPoints(document: inout Document, selection: inout Selection) -> String? {
        let targets = editablePathTargets(document: document, selection: selection)
            .filter { $0.path?.subpaths.contains { $0.segmentCount >= 1 } == true }
        guard !targets.isEmpty else { return nil }

        CommandHelpers.batchUpdateNodes(&document, ids: Set(targets.map(\.id))) { node in
            guard var pc = node.pathContent else { return }
            pc.path = pc.path.addingMidpointAnchors()
            pc.liveShape = nil
            node.content = .path(pc)
        }
        return EditCommand.addAnchorPoints.title
    }

    // MARK: - Clean Up

    private static func hasCleanableItems(in document: Document, environment: CommandEnvironment) -> Bool {
        func checkNodes(_ nodes: [Node], isClipGroup: Bool) -> Bool {
            for (idx, node) in nodes.enumerated() {
                guard node.isVisible, !node.isLocked else { continue }
                let isClipShape = isClipGroup && idx == nodes.count - 1
                if isClipShape { continue }
                switch node.content {
                case .path(let p):
                    if isUnpainted(node) { return true }
                    if p.path.subpaths.isEmpty || p.path.subpaths.contains(where: { $0.anchors.count <= 1 }) {
                        return true
                    }
                case .text(let t):
                    if t.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
                case .group(let g):
                    if g.children.isEmpty { return true }
                    if checkNodes(g.children, isClipGroup: g.isClipGroup) { return true }
                case .image:
                    break
                }
            }
            return false
        }

        if let isolated = environment.isolatedGroup {
            guard document.isEditable(isolated), let g = document.node(isolated)?.group else { return false }
            return checkNodes(g.children, isClipGroup: g.isClipGroup)
        }
        for layer in document.layers where layer.isVisible && !layer.isLocked {
            if checkNodes(layer.children, isClipGroup: false) { return true }
        }
        return false
    }

    private static func performCleanUp(
        document: inout Document,
        selection: inout Selection,
        environment: CommandEnvironment
    ) -> String? {
        func clean(_ nodes: [Node], isClipGroup: Bool) -> (nodes: [Node], changed: Bool) {
            var out: [Node] = []
            out.reserveCapacity(nodes.count)
            var changed = false

            for (idx, node) in nodes.enumerated() {
                let isClipShape = isClipGroup && idx == nodes.count - 1
                if !node.isVisible || node.isLocked || isClipShape {
                    out.append(node)
                    continue
                }

                switch node.content {
                case .path(var p):
                    if isUnpainted(node) {
                        changed = true
                        continue
                    }
                    let validSubs = p.path.subpaths.filter { $0.anchors.count >= 2 }
                    if validSubs.isEmpty {
                        changed = true
                        continue
                    }
                    if validSubs.count != p.path.subpaths.count {
                        var copy = node
                        p.path.subpaths = validSubs
                        p.liveShape = nil
                        copy.content = .path(p)
                        out.append(copy)
                        changed = true
                    } else {
                        out.append(node)
                    }

                case .text(let t):
                    if t.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        changed = true
                        continue
                    }
                    out.append(node)

                case .group(let g):
                    let (cleanedChildren, childrenChanged) = clean(g.children, isClipGroup: g.isClipGroup)
                    if cleanedChildren.isEmpty {
                        changed = true
                        continue
                    }
                    if childrenChanged {
                        var copy = node
                        copy.withChildren { $0 = cleanedChildren }
                        out.append(copy)
                        changed = true
                    } else {
                        out.append(node)
                    }

                case .image:
                    out.append(node)
                }
            }
            return (out, changed)
        }

        var anyChanged = false
        if let isolated = environment.isolatedGroup {
            guard document.isEditable(isolated), let g = document.node(isolated)?.group else { return nil }
            let (cleaned, changed) = clean(g.children, isClipGroup: g.isClipGroup)
            guard changed else { return nil }
            document.updateNode(isolated) { $0.withChildren { $0 = cleaned } }
            anyChanged = true
        } else {
            var nextLayers = document.layers
            for l in nextLayers.indices where nextLayers[l].isVisible && !nextLayers[l].isLocked {
                let (cleaned, changed) = clean(nextLayers[l].children, isClipGroup: false)
                if changed {
                    nextLayers[l].children = cleaned
                    anyChanged = true
                }
            }
            guard anyChanged else { return nil }
            document.layers = nextLayers
        }

        guard anyChanged else { return nil }
        selection.prune(to: document)
        return EditCommand.cleanUp.title
    }

    private static func isUnpainted(_ node: Node) -> Bool {
        let hasFill = node.appearance.fills.contains(where: \.isVisible)
        let hasStroke = node.appearance.strokes.contains { $0.isVisible && $0.width > 0 }
        return !hasFill && !hasStroke
    }
}
