import VectaCore

/// Selection commands: selectAll, deselect, selectInverse, selectSameFill, selectSameStroke, selectSameAppearance.
/// All selection commands return `nil` (no undo step) and leave `document` untouched.
enum SelectCommands {
    static func availability(
        of command: EditCommand,
        document: Document,
        selection: Selection,
        environment: CommandEnvironment
    ) -> (enabled: Bool, reason: String?) {
        switch command {
        case .selectAll:
            let scope = CommandHelpers.selectableScopeNodes(in: document, environment: environment).map(\.id)
            guard !scope.isEmpty else { return (false, "There are no selectable objects.") }
            if !selection.hasAnchors && Set(selection.nodes) == Set(scope) {
                return (false, "Everything is already selected.")
            }
            return (true, nil)

        case .deselect:
            return selection.isEmpty ? (false, "Nothing is selected.") : (true, nil)

        case .selectInverse:
            let scope = CommandHelpers.selectableScopeNodes(in: document, environment: environment).map(\.id)
            guard !scope.isEmpty else { return (false, "There are no selectable objects.") }
            let selected = Set(selection.nodes)
            let inverse = scope.filter { !selected.contains($0) }
            if !selection.hasAnchors && Set(inverse) == selected {
                return (false, "Selection would not change.")
            }
            return (true, nil)

        case .selectSameFill, .selectSameStroke, .selectSameAppearance:
            guard let key = keyNode(in: document, selection: selection) else {
                return (false, "Select an object first.")
            }
            if (command == .selectSameFill || command == .selectSameStroke), !isPaintable(key) {
                return (false, "Select a path or text object first.")
            }
            let matching = matchingIDs(for: command, key: key, in: document, environment: environment)
            if !selection.hasAnchors && Set(matching) == Set(selection.nodes) {
                return (false, "No other objects match.")
            }
            return (true, nil)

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
        case .selectAll:
            let ids = CommandHelpers.selectableScopeNodes(in: document, environment: environment).map(\.id)
            selection.set(ids)
            return nil

        case .deselect:
            selection.clear()
            return nil

        case .selectInverse:
            let scope = CommandHelpers.selectableScopeNodes(in: document, environment: environment).map(\.id)
            let selected = Set(selection.nodes)
            let inverse = scope.filter { !selected.contains($0) }
            selection.set(inverse)
            return nil

        case .selectSameFill, .selectSameStroke, .selectSameAppearance:
            guard let key = keyNode(in: document, selection: selection) else { return nil }
            let matching = matchingIDs(for: command, key: key, in: document, environment: environment)
            selection.set(matching)
            return nil

        default:
            return nil
        }
    }

    // MARK: - Helpers

    private static func keyNode(in document: Document, selection: Selection) -> Node? {
        for id in selection.nodes.reversed() {
            if let node = document.node(id) { return node }
        }
        return nil
    }

    private static func isPaintable(_ node: Node) -> Bool {
        switch node.content {
        case .path, .text: true
        case .group, .image: false
        }
    }

    private static func matchingIDs(
        for command: EditCommand,
        key: Node,
        in document: Document,
        environment: CommandEnvironment
    ) -> [NodeID] {
        var candidates: [Node] = []
        func collect(_ nodes: [Node]) {
            for node in nodes {
                guard node.isVisible, !node.isLocked else { continue }
                switch node.content {
                case .group(let g):
                    if command == .selectSameAppearance, key.isGroup {
                        candidates.append(node)
                    }
                    let children = g.isClipGroup ? Array(g.children.dropLast()) : g.children
                    collect(children)
                case .path, .text:
                    candidates.append(node)
                case .image:
                    if command == .selectSameAppearance, key.image != nil {
                        candidates.append(node)
                    }
                }
            }
        }
        collect(CommandHelpers.selectableScopeNodes(in: document, environment: environment))

        return candidates.compactMap { candidate in
            switch command {
            case .selectSameFill:
                return CommandHelpers.fillColorMatch(candidate.appearance, key.appearance) ? candidate.id : nil
            case .selectSameStroke:
                return CommandHelpers.strokeColorMatch(candidate.appearance, key.appearance) ? candidate.id : nil
            case .selectSameAppearance:
                return CommandHelpers.appearancesMatch(candidate, key) ? candidate.id : nil
            default:
                return nil
            }
        }
    }
}
