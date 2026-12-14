import VectaCore

/// Expansion commands: expand (strokes to outlines, text to outlines, live shapes to plain paths,
/// leaving clip groups alone) and createOutlines (text to groups of compound paths).
enum ExpandCommands {
    static func availability(
        of command: EditCommand,
        document: Document,
        selection: Selection,
        environment: CommandEnvironment
    ) -> (enabled: Bool, reason: String?) {
        let topNodes = CommandHelpers.editableTopLevelNodes(document, selection)
        guard !topNodes.isEmpty else {
            return selection.isEmpty
                ? (false, "Select an object first.")
                : (false, "Selected objects are locked or hidden.")
        }

        switch command {
        case .createOutlines:
            let hasOutlineableText = topNodes.contains(where: containsOutlineableText)
            return hasOutlineableText ? (true, nil) : (false, "Select text to convert to outlines.")

        case .expand:
            let hasExpandable = topNodes.contains(where: isExpandable)
            return hasExpandable ? (true, nil) : (false, "Nothing in the selection can be expanded.")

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
        var replacements: [NodeID: Node] = [:]

        switch command {
        case .createOutlines:
            for node in topNodes {
                let (updated, changed) = outlineTextRecursively(node)
                if changed { replacements[node.id] = updated }
            }

        case .expand:
            for node in topNodes {
                let (updated, changed) = expandRecursively(node)
                if changed { replacements[node.id] = updated }
            }

        default:
            return nil
        }

        guard !replacements.isEmpty else { return nil }
        let targetIDs = Set(replacements.keys)
        CommandHelpers.batchMutateSiblings(&document, containing: targetIDs) { children, _ in
            guard children.contains(where: { targetIDs.contains($0.id) }) else { return false }
            for i in children.indices {
                if let rep = replacements[children[i].id] {
                    children[i] = rep
                }
            }
            return true
        }

        let nextSelection = topNodes.map { replacements[$0.id]?.id ?? $0.id }
        selection.set(nextSelection)
        return command.title
    }

    // MARK: - Create Outlines

    private static func containsOutlineableText(_ node: Node) -> Bool {
        guard node.isVisible, !node.isLocked else { return false }
        switch node.content {
        case .text(let t):
            return !TextLayout.cached(for: t).outlines.isEmpty
        case .group(let g):
            return g.children.contains(where: containsOutlineableText)
        case .path, .image:
            return false
        }
    }

    private static func outlineTextRecursively(_ node: Node) -> (node: Node, changed: Bool) {
        guard node.isVisible, !node.isLocked else { return (node, false) }
        switch node.content {
        case .text:
            if let group = CommandHelpers.textToOutlineGroup(node) {
                return (group, true)
            }
            return (node, false)

        case .group(let g):
            var anyChanged = false
            var nextChildren = g.children
            for i in g.children.indices {
                let (updated, changed) = outlineTextRecursively(g.children[i])
                if changed { nextChildren[i] = updated; anyChanged = true }
            }
            guard anyChanged else { return (node, false) }
            var copy = node
            copy.withChildren { $0 = nextChildren }
            return (copy, true)

        case .path, .image:
            return (node, false)
        }
    }

    // MARK: - Expand

    private static func isExpandable(_ node: Node) -> Bool {
        guard node.isVisible, !node.isLocked else { return false }
        switch node.content {
        case .path(let p):
            if p.liveShape != nil { return true }
            if !p.path.isEmpty && node.appearance.strokes.contains(where: { $0.isVisible && $0.width > 0 }) {
                return true
            }
            return false
        case .text(let t):
            return !TextLayout.cached(for: t).outlines.isEmpty
        case .group(let g):
            // Clip groups are left alone by Expand.
            if g.isClipGroup { return false }
            return g.children.contains(where: isExpandable)
        case .image:
            return false
        }
    }

    private static func expandRecursively(_ node: Node) -> (node: Node, changed: Bool) {
        guard node.isVisible, !node.isLocked else { return (node, false) }
        switch node.content {
        case .path(var p):
            if let stroked = CommandHelpers.outlineStrokes(of: node, clearLiveShape: true) {
                return (stroked, true)
            }
            if p.liveShape != nil {
                var copy = node
                p.liveShape = nil
                copy.content = .path(p)
                return (copy, true)
            }
            return (node, false)

        case .text:
            guard var outlinedGroup = CommandHelpers.textToOutlineGroup(node) else {
                return (node, false)
            }
            // Also expand any visible strokes on the resulting text outline paths.
            outlinedGroup.withChildren { children in
                for i in children.indices {
                    if let expanded = CommandHelpers.outlineStrokes(of: children[i], clearLiveShape: true) {
                        children[i] = expanded
                    }
                }
            }
            return (outlinedGroup, true)

        case .group(let g):
            if g.isClipGroup { return (node, false) }
            var anyChanged = false
            var nextChildren = g.children
            for i in g.children.indices {
                let (updated, changed) = expandRecursively(g.children[i])
                if changed { nextChildren[i] = updated; anyChanged = true }
            }
            guard anyChanged else { return (node, false) }
            var copy = node
            copy.withChildren { $0 = nextChildren }
            return (copy, true)

        case .image:
            return (node, false)
        }
    }
}
