import VectaCore

/// Structural, visibility, lock, and stacking-order commands:
/// delete, duplicate, bringToFront, bringForward, sendBackward, sendToBack,
/// group, ungroup, lock, unlockAll, hide, showAll.
enum ArrangeCommands {
    static func availability(
        of command: EditCommand,
        document: Document,
        selection: Selection,
        environment: CommandEnvironment
    ) -> (enabled: Bool, reason: String?) {
        switch command {
        case .delete, .duplicate, .lock, .hide:
            let ids = CommandHelpers.editableTopLevel(document, selection)
            if !ids.isEmpty { return (true, nil) }
            return selection.isEmpty
                ? (false, "Select an object first.")
                : (false, "Selected objects are locked or hidden.")

        case .group:
            let ids = CommandHelpers.editableTopLevel(document, selection)
            if !ids.isEmpty { return (true, nil) }
            return selection.isEmpty
                ? (false, "Select the objects to group.")
                : (false, "Selected objects are locked or hidden.")

        case .ungroup:
            let ids = CommandHelpers.editableTopLevel(document, selection)
            let hasGroup = ids.contains { document.node($0)?.isGroup == true }
            return hasGroup ? (true, nil) : (false, "Select a group first.")

        case .bringToFront, .bringForward, .sendBackward, .sendToBack:
            let ids = CommandHelpers.editableTopLevel(document, selection)
            guard !ids.isEmpty else {
                return selection.isEmpty
                    ? (false, "Select an object first.")
                    : (false, "Selected objects are locked or hidden.")
            }
            if canArrange(command, ids: ids, in: document) {
                return (true, nil)
            }
            let atFront = command == .bringToFront || command == .bringForward
            return (false, atFront ? "Selection is already at the front." : "Selection is already at the back.")

        case .unlockAll:
            let targets = lockedNodesInScope(document: document, environment: environment)
            return targets.isEmpty ? (false, "No locked objects.") : (true, nil)

        case .showAll:
            let targets = hiddenNodesInScope(document: document, environment: environment)
            return targets.isEmpty ? (false, "No hidden objects.") : (true, nil)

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
        case .delete:
            let ids = CommandHelpers.editableTopLevel(document, selection)
            guard !ids.isEmpty else { return nil }
            document.removeNodes(ids)
            selection.clear()
            return command.title

        case .duplicate:
            let ids = CommandHelpers.editableTopLevel(document, selection)
            guard !ids.isEmpty else { return nil }
            let copies = duplicateNodes(ids, in: &document)
            guard !copies.isEmpty else { return nil }
            selection.set(copies)
            return command.title

        case .group:
            let ids = CommandHelpers.editableTopLevel(document, selection)
            guard let frontmost = ids.last else { return nil }
            let members = ids.compactMap { document.node($0) }
            guard !members.isEmpty else { return nil }
            let group = Node.group(members)
            let changed = CommandHelpers.replaceNodes(
                &document,
                removing: Set(ids),
                placing: [group],
                at: frontmost
            )
            guard changed else { return nil }
            selection.set([group.id])
            return command.title

        case .ungroup:
            let ids = CommandHelpers.editableTopLevel(document, selection)
            let idSet = Set(ids)
            var groupIDs = Set<NodeID>()
            for id in ids where document.node(id)?.isGroup == true { groupIDs.insert(id) }
            guard !groupIDs.isEmpty else { return nil }

            var releasedByGroup: [NodeID: [NodeID]] = [:]
            let changed = CommandHelpers.batchMutateSiblings(&document, containing: groupIDs) { children, _ in
                guard children.contains(where: { groupIDs.contains($0.id) }) else { return false }
                var out: [Node] = []
                out.reserveCapacity(children.count)
                for child in children {
                    if groupIDs.contains(child.id), let g = child.group {
                        out.append(contentsOf: g.children)
                        releasedByGroup[child.id] = g.children.map(\.id)
                    } else {
                        out.append(child)
                    }
                }
                children = out
                return true
            }
            guard changed else { return nil }

            var nextSelection: [NodeID] = []
            for id in ids where idSet.contains(id) {
                if let released = releasedByGroup[id] {
                    nextSelection.append(contentsOf: released)
                } else {
                    nextSelection.append(id)
                }
            }
            selection.set(nextSelection)
            return command.title

        case .bringToFront, .bringForward, .sendBackward, .sendToBack:
            let ids = CommandHelpers.editableTopLevel(document, selection)
            let idSet = Set(ids)
            guard !idSet.isEmpty else { return nil }
            let changed = CommandHelpers.batchMutateSiblings(&document, containing: idSet) { children, parentGroup in
                arrangeSiblings(&children, selected: idSet, command: command, isClipGroup: parentGroup?.isClipGroup ?? false)
            }
            return changed ? command.title : nil

        case .lock:
            let ids = CommandHelpers.editableTopLevel(document, selection)
            guard !ids.isEmpty else { return nil }
            CommandHelpers.batchUpdateNodes(&document, ids: Set(ids)) { $0.isLocked = true }
            selection.clear()
            return command.title

        case .hide:
            let ids = CommandHelpers.editableTopLevel(document, selection)
            guard !ids.isEmpty else { return nil }
            CommandHelpers.batchUpdateNodes(&document, ids: Set(ids)) { $0.isVisible = false }
            selection.clear()
            return command.title

        case .unlockAll:
            let targets = lockedNodesInScope(document: document, environment: environment)
            guard !targets.isEmpty else { return nil }
            CommandHelpers.batchUpdateNodes(&document, ids: Set(targets)) { $0.isLocked = false }
            let selectable = document.topLevel(targets).filter { document.isEditable($0) }
            selection.set(selectable)
            return command.title

        case .showAll:
            let targets = hiddenNodesInScope(document: document, environment: environment)
            guard !targets.isEmpty else { return nil }
            CommandHelpers.batchUpdateNodes(&document, ids: Set(targets)) { $0.isVisible = true }
            let selectable = document.topLevel(targets).filter { document.isEditable($0) }
            selection.set(selectable)
            return command.title

        default:
            return nil
        }
    }

    // MARK: - Helpers

    /// Duplicates `ids` in-place directly above each original in one traversal. Returns copy IDs in paint order.
    @discardableResult
    static func duplicateNodes(_ ids: [NodeID], in document: inout Document) -> [NodeID] {
        let idSet = Set(ids)
        var copyForOriginal: [NodeID: NodeID] = [:]
        CommandHelpers.batchMutateSiblings(&document, containing: idSet) { children, _ in
            guard children.contains(where: { idSet.contains($0.id) }) else { return false }
            var out: [Node] = []
            out.reserveCapacity(children.count * 2)
            for child in children {
                out.append(child)
                if idSet.contains(child.id) {
                    let copy = child.withNewIDs()
                    copyForOriginal[child.id] = copy.id
                    out.append(copy)
                }
            }
            children = out
            return true
        }
        return ids.compactMap { copyForOriginal[$0] }
    }

    private static func canArrange(_ command: EditCommand, ids: [NodeID], in document: Document) -> Bool {
        let idSet = Set(ids)
        // Group selected IDs by parent so each parent's child order is checked once.
        var checkedLayers = Set<Int>()
        var checkedParents = Set<NodeID>()
        for id in ids {
            guard let loc = document.location(of: id) else { continue }
            if let parentLoc = loc.parent, let parent = document.node(at: parentLoc), let g = parent.group {
                guard checkedParents.insert(parent.id).inserted else { continue }
                var copy = g.children
                if arrangeSiblings(&copy, selected: idSet, command: command, isClipGroup: g.isClipGroup) {
                    return true
                }
            } else {
                guard checkedLayers.insert(loc.layer).inserted else { continue }
                var copy = document.layers[loc.layer].children
                if arrangeSiblings(&copy, selected: idSet, command: command, isClipGroup: false) {
                    return true
                }
            }
        }
        return false
    }

    /// Reorders `children` in place, preserving the relative order of selected siblings.
    /// In a clip group, the frontmost child (the clipping shape) stays fixed at the end.
    /// Returns true if the order actually changed.
    @discardableResult
    private static func arrangeSiblings(
        _ children: inout [Node],
        selected: Set<NodeID>,
        command: EditCommand,
        isClipGroup: Bool
    ) -> Bool {
        let limit = isClipGroup ? max(0, children.count - 1) : children.count
        guard limit > 1 else { return false }

        let before = children.prefix(limit).map(\.id)
        switch command {
        case .bringToFront:
            var unselected: [Node] = []
            var picked: [Node] = []
            for i in 0..<limit {
                if selected.contains(children[i].id) { picked.append(children[i]) } else { unselected.append(children[i]) }
            }
            guard !picked.isEmpty, !unselected.isEmpty else { return false }
            let reordered = unselected + picked
            for i in 0..<limit { children[i] = reordered[i] }

        case .sendToBack:
            var unselected: [Node] = []
            var picked: [Node] = []
            for i in 0..<limit {
                if selected.contains(children[i].id) { picked.append(children[i]) } else { unselected.append(children[i]) }
            }
            guard !picked.isEmpty, !unselected.isEmpty else { return false }
            let reordered = picked + unselected
            for i in 0..<limit { children[i] = reordered[i] }

        case .bringForward:
            for i in stride(from: limit - 2, through: 0, by: -1) {
                if selected.contains(children[i].id) && !selected.contains(children[i + 1].id) {
                    children.swapAt(i, i + 1)
                }
            }

        case .sendBackward:
            for i in 1..<limit {
                if selected.contains(children[i].id) && !selected.contains(children[i - 1].id) {
                    children.swapAt(i - 1, i)
                }
            }

        default:
            return false
        }
        return children.prefix(limit).map(\.id) != before
    }

    private static func lockedNodesInScope(document: Document, environment: CommandEnvironment) -> [NodeID] {
        var out: [NodeID] = []
        func visit(_ nodes: [Node]) {
            for node in nodes {
                if node.isLocked { out.append(node.id) }
                if case .group(let g) = node.content { visit(g.children) }
            }
        }
        if let isolated = environment.isolatedGroup {
            guard document.isEditable(isolated), let g = document.node(isolated)?.group else { return [] }
            visit(g.children)
        } else {
            for layer in document.layers where layer.isVisible && !layer.isLocked {
                visit(layer.children)
            }
        }
        return out
    }

    private static func hiddenNodesInScope(document: Document, environment: CommandEnvironment) -> [NodeID] {
        var out: [NodeID] = []
        func visit(_ nodes: [Node]) {
            for node in nodes {
                guard !node.isLocked else { continue }
                if !node.isVisible { out.append(node.id) }
                if case .group(let g) = node.content { visit(g.children) }
            }
        }
        if let isolated = environment.isolatedGroup {
            guard document.isEditable(isolated), let g = document.node(isolated)?.group else { return [] }
            visit(g.children)
        } else {
            for layer in document.layers where layer.isVisible && !layer.isLocked {
                visit(layer.children)
            }
        }
        return out
    }
}
