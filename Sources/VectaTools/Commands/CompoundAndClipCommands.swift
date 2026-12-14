import VectaCore

/// Compound path and clipping mask commands:
/// makeCompoundPath, releaseCompoundPath, makeClippingMask, releaseClippingMask.
enum CompoundAndClipCommands {
    static func availability(
        of command: EditCommand,
        document: Document,
        selection: Selection,
        environment: CommandEnvironment
    ) -> (enabled: Bool, reason: String?) {
        let topNodes = CommandHelpers.editableTopLevelNodes(document, selection)

        switch command {
        case .makeCompoundPath:
            guard !topNodes.isEmpty else {
                return selection.isEmpty
                    ? (false, "Select at least two paths to make a compound path.")
                    : (false, "Selected objects are locked or hidden.")
            }
            guard let paths = collectPathsForCompound(from: topNodes) else {
                return (false, "Only paths can be made into a compound path.")
            }
            guard paths.count >= 2 else {
                return (false, "Select at least two paths to make a compound path.")
            }
            return (true, nil)

        case .releaseCompoundPath:
            let hasCompound = topNodes.contains { ($0.path?.subpaths.count ?? 0) > 1 }
            return hasCompound ? (true, nil) : (false, "Select a compound path first.")

        case .makeClippingMask:
            guard topNodes.count >= 2 else {
                return (false, "Select at least two objects to make a clipping mask.")
            }
            guard let frontmost = topNodes.last, canBeClipShape(frontmost) else {
                return (false, "The frontmost object must be a non-empty path or text.")
            }
            return (true, nil)

        case .releaseClippingMask:
            let hasClip = topNodes.contains { $0.group?.isClipGroup == true }
            return hasClip ? (true, nil) : (false, "Select a clipping mask first.")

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

        let topNodes = CommandHelpers.editableTopLevelNodes(document, selection)

        switch command {
        case .makeCompoundPath:
            guard let paths = collectPathsForCompound(from: topNodes),
                  paths.count >= 2,
                  let backmostTop = topNodes.first,
                  let backmostPath = paths.first else { return nil }

            let allSubpaths = paths.flatMap { $0.path?.subpaths ?? [] }
            guard !allSubpaths.isEmpty else { return nil }

            let compound = Node(
                name: "",
                content: .path(PathContent(path: VectorPath(subpaths: allSubpaths), fillRule: .evenOdd, liveShape: nil)),
                appearance: backmostPath.appearance,
                opacity: backmostPath.opacity,
                blendMode: backmostPath.blendMode
            )

            let changed = CommandHelpers.replaceNodes(
                &document,
                removing: Set(topNodes.map(\.id)),
                placing: [compound],
                at: backmostTop.id
            )
            guard changed else { return nil }
            selection.set([compound.id])
            return command.title

        case .releaseCompoundPath:
            var compoundIDs = Set<NodeID>()
            for node in topNodes where (node.path?.subpaths.count ?? 0) > 1 {
                compoundIDs.insert(node.id)
            }
            guard !compoundIDs.isEmpty else { return nil }

            var releasedByCompound: [NodeID: [NodeID]] = [:]
            let changed = CommandHelpers.batchMutateSiblings(&document, containing: compoundIDs) { children, _ in
                guard children.contains(where: { compoundIDs.contains($0.id) }) else { return false }
                var out: [Node] = []
                out.reserveCapacity(children.count)
                for child in children {
                    if compoundIDs.contains(child.id), let pc = child.pathContent, pc.path.subpaths.count > 1 {
                        let pieces = pc.path.subpaths.map { sub in
                            Node(
                                name: "",
                                content: .path(PathContent(path: VectorPath(sub), fillRule: .nonZero, liveShape: nil)),
                                appearance: child.appearance,
                                opacity: child.opacity,
                                blendMode: child.blendMode,
                                isVisible: child.isVisible,
                                isLocked: child.isLocked
                            )
                        }
                        out.append(contentsOf: pieces)
                        releasedByCompound[child.id] = pieces.map(\.id)
                    } else {
                        out.append(child)
                    }
                }
                children = out
                return true
            }
            guard changed else { return nil }

            var nextSelection: [NodeID] = []
            for node in topNodes {
                if let released = releasedByCompound[node.id] {
                    nextSelection.append(contentsOf: released)
                } else {
                    nextSelection.append(node.id)
                }
            }
            selection.set(nextSelection)
            return command.title

        case .makeClippingMask:
            guard topNodes.count >= 2, let frontmost = topNodes.last, canBeClipShape(frontmost) else { return nil }
            let clipGroup = Node.group(topNodes, isClipGroup: true)
            let changed = CommandHelpers.replaceNodes(
                &document,
                removing: Set(topNodes.map(\.id)),
                placing: [clipGroup],
                at: frontmost.id
            )
            guard changed else { return nil }
            selection.set([clipGroup.id])
            return command.title

        case .releaseClippingMask:
            var clipIDs = Set<NodeID>()
            for node in topNodes where node.group?.isClipGroup == true {
                clipIDs.insert(node.id)
            }
            guard !clipIDs.isEmpty else { return nil }

            var releasedByClip: [NodeID: [NodeID]] = [:]
            let changed = CommandHelpers.batchMutateSiblings(&document, containing: clipIDs) { children, _ in
                guard children.contains(where: { clipIDs.contains($0.id) }) else { return false }
                var out: [Node] = []
                out.reserveCapacity(children.count)
                for child in children {
                    if clipIDs.contains(child.id), let g = child.group, g.isClipGroup {
                        out.append(contentsOf: g.children)
                        releasedByClip[child.id] = g.children.map(\.id)
                    } else {
                        out.append(child)
                    }
                }
                children = out
                return true
            }
            guard changed else { return nil }

            var nextSelection: [NodeID] = []
            for node in topNodes {
                if let released = releasedByClip[node.id] {
                    nextSelection.append(contentsOf: released)
                } else {
                    nextSelection.append(node.id)
                }
            }
            selection.set(nextSelection)
            return command.title

        default:
            return nil
        }
    }

    // MARK: - Helpers

    /// Collects all non-empty path nodes from `nodes` (flattening plain groups of paths).
    /// Returns `nil` if any participating node is not a path or a plain group of paths.
    private static func collectPathsForCompound(from nodes: [Node]) -> [Node]? {
        var out: [Node] = []
        func visit(_ node: Node) -> Bool {
            switch node.content {
            case .path(let p):
                if !p.path.isEmpty { out.append(node) }
                return true
            case .group(let g):
                guard !g.isClipGroup else { return false }
                for child in g.children where child.isVisible && !child.isLocked {
                    if !visit(child) { return false }
                }
                return true
            case .text, .image:
                return false
            }
        }
        for node in nodes {
            if !visit(node) { return nil }
        }
        return out
    }

    private static func canBeClipShape(_ node: Node) -> Bool {
        switch node.content {
        case .path(let p): return !p.path.isEmpty
        case .text(let t): return !TextLayout.cached(for: t).outlines.isEmpty
        case .group, .image: return false
        }
    }
}
