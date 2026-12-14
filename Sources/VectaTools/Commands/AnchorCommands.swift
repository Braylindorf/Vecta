import CoreGraphics
import Foundation
import VectaCore

/// Direct-selection anchor commands:
/// convertAnchorsToCorner, convertAnchorsToSmooth, deleteSelectedAnchors, cutPathAtSelectedAnchors.
enum AnchorCommands {
    static func availability(
        of command: EditCommand,
        document: Document,
        selection: Selection,
        environment: CommandEnvironment
    ) -> (enabled: Bool, reason: String?) {
        let valid = validSelectedAnchors(in: document, selection: selection)
        guard !valid.isEmpty else {
            return (false, "Select anchor points first.")
        }

        switch command {
        case .convertAnchorsToCorner:
            let anyChanges = valid.contains { nodeID, indices in
                guard let path = document.node(nodeID)?.path else { return false }
                return indices.contains { idx in
                    let a = path[idx]
                    return a.kind != .corner || a.hasHandleIn || a.hasHandleOut
                }
            }
            return anyChanges ? (true, nil) : (false, "Selected anchors are already corner points.")

        case .convertAnchorsToSmooth:
            let anyChanges = valid.contains { nodeID, indices in
                guard let path = document.node(nodeID)?.path else { return false }
                return indices.contains { path.settingAnchorKind(.smooth, at: $0)[$0] != path[$0] }
            }
            return anyChanges ? (true, nil) : (false, "Selected anchors are already smooth.")

        case .deleteSelectedAnchors:
            return (true, nil)

        case .cutPathAtSelectedAnchors:
            let canCut = valid.contains { nodeID, indices in
                guard let path = document.node(nodeID)?.path else { return false }
                return indices.contains { idx in
                    let sub = path.subpaths[idx.subpath]
                    if sub.isClosed { return sub.anchors.count >= 2 }
                    return idx.anchor > 0 && idx.anchor < sub.anchors.count - 1
                }
            }
            return canCut ? (true, nil) : (false, "Select an interior anchor or an anchor on a closed path to cut.")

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

        let valid = validSelectedAnchors(in: document, selection: selection)
        guard !valid.isEmpty else { return nil }

        switch command {
        case .convertAnchorsToCorner:
            var changedIDs = Set<NodeID>()
            for (nodeID, indices) in valid {
                guard let path = document.node(nodeID)?.path else { continue }
                if indices.contains(where: { let a = path[$0]; return a.kind != .corner || a.hasHandleIn || a.hasHandleOut }) {
                    changedIDs.insert(nodeID)
                }
            }
            guard !changedIDs.isEmpty else { return nil }
            CommandHelpers.batchUpdateNodes(&document, ids: changedIDs) { node in
                guard var pc = node.pathContent, let indices = valid[node.id] else { return }
                for idx in indices {
                    let p = pc.path[idx].point
                    pc.path[idx] = Anchor(point: p, handleIn: p, handleOut: p, kind: .corner)
                }
                pc.liveShape = nil
                node.content = .path(pc)
            }
            return command.title

        case .convertAnchorsToSmooth:
            var changedIDs = Set<NodeID>()
            for (nodeID, indices) in valid {
                guard let path = document.node(nodeID)?.path else { continue }
                if indices.contains(where: { path.settingAnchorKind(.smooth, at: $0)[$0] != path[$0] }) {
                    changedIDs.insert(nodeID)
                }
            }
            guard !changedIDs.isEmpty else { return nil }
            CommandHelpers.batchUpdateNodes(&document, ids: changedIDs) { node in
                guard var pc = node.pathContent, let indices = valid[node.id] else { return }
                // Converting moves only handles, so each conversion sees its neighbours where they were.
                for idx in indices.sorted() {
                    pc.path = pc.path.settingAnchorKind(.smooth, at: idx)
                }
                pc.liveShape = nil
                node.content = .path(pc)
            }
            return command.title

        case .deleteSelectedAnchors:
            var nodesToDelete = Set<NodeID>()
            var updatedPaths: [NodeID: PathContent] = [:]

            for (nodeID, indices) in valid {
                guard var pc = document.node(nodeID)?.pathContent else { continue }
                pc.path.removeAnchors(indices)
                pc.liveShape = nil
                if pc.path.isEmpty {
                    nodesToDelete.insert(nodeID)
                } else {
                    updatedPaths[nodeID] = pc
                }
            }

            if !updatedPaths.isEmpty {
                CommandHelpers.batchUpdateNodes(&document, ids: Set(updatedPaths.keys)) { node in
                    if let pc = updatedPaths[node.id] { node.content = .path(pc) }
                }
            }
            if !nodesToDelete.isEmpty {
                document.removeNodes(nodesToDelete)
            }

            // Clear deleted anchor selections; keep surviving nodes selected.
            for nodeID in valid.keys {
                selection.anchors[nodeID] = nil
            }
            selection.prune(to: document)
            return command.title

        case .cutPathAtSelectedAnchors:
            return performCut(valid: valid, document: &document, selection: &selection)

        default:
            return nil
        }
    }

    // MARK: - Helpers

    private static func validSelectedAnchors(in document: Document, selection: Selection) -> [NodeID: Set<AnchorIndex>] {
        var out: [NodeID: Set<AnchorIndex>] = [:]
        for (nodeID, indices) in selection.anchors {
            guard document.isEditable(nodeID), let path = document.node(nodeID)?.path else { continue }
            let filtered = indices.filter {
                $0.subpath >= 0 && $0.subpath < path.subpaths.count
                    && $0.anchor >= 0 && $0.anchor < path.subpaths[$0.subpath].anchors.count
            }
            if !filtered.isEmpty { out[nodeID] = filtered }
        }
        return out
    }

    private static func performCut(
        valid: [NodeID: Set<AnchorIndex>],
        document: inout Document,
        selection: inout Selection
    ) -> String? {
        var replacementsByNode: [NodeID: [Node]] = [:]

        for (nodeID, indices) in valid {
            guard let node = document.node(nodeID), let pc = node.pathContent else { continue }
            var cutsBySubpath: [Int: [Int]] = [:]
            for idx in indices { cutsBySubpath[idx.subpath, default: []].append(idx.anchor) }

            var anySubpathCut = false
            var resultingSubpaths: [Subpath] = []

            for (si, sub) in pc.path.subpaths.enumerated() {
                guard let rawCuts = cutsBySubpath[si], !rawCuts.isEmpty else {
                    resultingSubpaths.append(sub)
                    continue
                }
                // Cutting at an anchor: the start of the segment leaving it (or the end of the last one).
                let locations = rawCuts.compactMap { k -> PathLocation? in
                    guard sub.segmentCount > 0, sub.anchors.indices.contains(k) else { return nil }
                    let segment = min(k, sub.segmentCount - 1)
                    return PathLocation(subpath: si, segment: segment, t: k < sub.segmentCount ? 0 : 1, point: sub.anchors[k].point)
                }
                let pieces = sub.pieces(cutAt: locations)
                if pieces.count != 1 || pieces[0] != sub {
                    anySubpathCut = true
                }
                resultingSubpaths.append(contentsOf: pieces)
            }

            guard anySubpathCut else { continue }

            if resultingSubpaths.count == 1 {
                var updated = node
                updated.content = .path(PathContent(path: VectorPath(resultingSubpaths[0]), fillRule: pc.fillRule, liveShape: nil))
                replacementsByNode[nodeID] = [updated]
            } else {
                // Splitting into multiple open pieces produces separate path nodes (Illustrator behaviour).
                let pieces = resultingSubpaths.map { sub in
                    Node(
                        name: node.name,
                        content: .path(PathContent(path: VectorPath(sub), fillRule: .nonZero, liveShape: nil)),
                        appearance: node.appearance,
                        opacity: node.opacity,
                        blendMode: node.blendMode,
                        isVisible: node.isVisible,
                        isLocked: node.isLocked
                    )
                }
                replacementsByNode[nodeID] = pieces
            }
        }

        guard !replacementsByNode.isEmpty else { return nil }
        let targetIDs = Set(replacementsByNode.keys)

        CommandHelpers.batchMutateSiblings(&document, containing: targetIDs) { children, _ in
            guard children.contains(where: { targetIDs.contains($0.id) }) else { return false }
            var out: [Node] = []
            out.reserveCapacity(children.count + targetIDs.count)
            for child in children {
                if let pieces = replacementsByNode[child.id] {
                    out.append(contentsOf: pieces)
                } else {
                    out.append(child)
                }
            }
            children = out
            return true
        }

        var nextNodes: [NodeID] = []
        for id in selection.nodes {
            if let pieces = replacementsByNode[id] {
                nextNodes.append(contentsOf: pieces.map(\.id))
            } else if document.contains(id) {
                nextNodes.append(id)
            }
        }
        selection.set(nextNodes)
        return EditCommand.cutPathAtSelectedAnchors.title
    }
}
