import VectaCore

/// An outline insertion point uses front-to-back display indices.
struct LayerDrop {
    var parent: NodeID?
    var index: Int
}

extension EditorSession {
    func addPanelLayer() {
        let next = Layer(name: nextPanelName("Layer", existing: document.layers.map(\.name)),
                         color: Layer.palette[document.layers.count % Layer.palette.count])
        if perform("New Layer", { document, selection in
            let index = activeLayerID.flatMap { document.layerIndex($0) }.map { $0 + 1 } ?? document.layers.count
            document.layers.insert(next, at: index)
            selection.clear()
            return true
        }) { activeLayerID = next.id }
    }

    func addPanelGroup() {
        let selectedGroup = selection.nodes.last.flatMap { id in
            document.node(id)?.isGroup == true && document.isEditable(id) ? id : nil
        }
        guard let layer = document.insertionLayer(preferred: activeLayerID) else { return }
        let group = Node.group([], name: "Group")
        perform("New Group") { document, selection in
            let point: InsertionPoint
            if let selectedGroup, let parent = document.node(selectedGroup) {
                point = .group(selectedGroup, index: parent.children.count - (parent.group?.isClipGroup == true ? 1 : 0))
            } else { point = .topOfLayer(layer) }
            guard document.insert([group], at: point) else { return false }
            selection.set([group.id])
            return true
        }
    }

    func editPanelLayer(_ id: NodeID, _ name: String, _ change: (inout Layer) -> Void) {
        perform(name) { document, selection in
            guard let index = document.layerIndex(id) else { return false }
            let previous = document.layers[index]
            var next = previous
            change(&next)
            guard previous != next else { return false }
            document.layers[index] = next
            if previous.isLocked != next.isLocked || previous.isVisible != next.isVisible {
                for id in selection.nodes where !document.isEditable(id) { selection.remove(id) }
            }
            return true
        }
    }

    func renamePanelRow(_ id: NodeID, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        if document.layer(id) != nil {
            editPanelLayer(id, "Rename Layer") { $0.name = name }
        } else {
            perform("Rename Object") { document, _ in
                guard let node = document.node(id), node.displayName != name else { return false }
                return document.updateNode(id) { $0.name = name }
            }
        }
    }

    func togglePanelRow(_ id: NodeID, lock: Bool) {
        let name = lock ? "Change Lock" : "Change Visibility"
        if document.layer(id) != nil {
            editPanelLayer(id, name) { if lock { $0.isLocked.toggle() } else { $0.isVisible.toggle() } }
        } else {
            perform(name) { document, selection in
                guard document.updateNode(id, { if lock { $0.isLocked.toggle() } else { $0.isVisible.toggle() } }) else { return false }
                for id in selection.nodes where !document.isEditable(id) { selection.remove(id) }
                return true
            }
        }
    }

    func duplicatePanelLayer(_ id: NodeID) {
        guard let original = document.layer(id) else { return }
        let copy = Layer(name: "\(original.name) Copy", children: original.children.map { $0.withNewIDs() },
                         isVisible: original.isVisible, isLocked: original.isLocked, color: original.color, opacity: original.opacity)
        if perform("Duplicate Layer", { document, selection in
            guard let index = document.layerIndex(id) else { return false }
            document.layers.insert(copy, at: index + 1)
            selection.clear()
            return true
        }) { activeLayerID = copy.id }
    }

    func deletePanelLayer(_ id: NodeID) {
        if perform("Delete Layer", { document, selection in
            guard document.layers.count > 1, let index = document.layerIndex(id) else { return false }
            document.layers.remove(at: index)
            selection.prune(to: document)
            return true
        }), activeLayerID == id { activeLayerID = document.layers.last?.id }
    }

    func canDropPanelRows(_ ids: [NodeID], at drop: LayerDrop) -> Bool {
        if let parent = drop.parent { return nodeDropSources(ids, parent: parent, in: document) != nil }
        return !ids.isEmpty && ids.allSatisfy { document.layerIndex($0) != nil }
    }

    @discardableResult
    func movePanelRows(_ ids: [NodeID], to drop: LayerDrop) -> Bool {
        let moved = perform("Move Layers and Objects") { document, selection in
            switch panelDropPlan(ids, at: drop, in: document) {
            case .layers(let ids, let index):
                let moving = document.layers.filter { ids.contains($0.id) }
                var remaining = document.layers.filter { !ids.contains($0.id) }
                remaining.insert(contentsOf: moving, at: index)
                guard remaining.map(\.id) != document.layers.map(\.id) else { return false }
                document.layers = remaining
            case .nodes(let ids, let point):
                let nodes = document.removeNodes(ids)
                guard document.insert(nodes, at: point) else { return false }
                selection.set(ids)
            case nil: return false
            }
            return true
        }
        if moved, let parent = drop.parent {
            activeLayerID = document.layer(parent)?.id ?? document.layer(containing: parent)?.id
        }
        return moved
    }

    private enum DropPlan {
        case layers(Set<NodeID>, Int)
        case nodes([NodeID], InsertionPoint)
    }

    private func panelDropPlan(_ ids: [NodeID], at drop: LayerDrop, in document: Document) -> DropPlan? {
        let sources = Set(ids)
        if drop.parent == nil {
            let front = document.layers.reversed().map(\.id)
            guard sources.isSubset(of: front), !sources.isEmpty else { return nil }
            let index = front.dropFirst(clamp(drop.index, 0, front.count)).filter { !sources.contains($0) }.count
            return .layers(sources, index)
        }
        guard let parent = drop.parent, let ordered = nodeDropSources(ids, parent: parent, in: document) else { return nil }
        let group = document.node(parent)?.group
        let children = group?.children ?? document.layer(parent)?.children ?? []
        let insertion = clamp(drop.index, group?.isClipGroup == true && !children.isEmpty ? 1 : 0, children.count)
        let remaining = children.filter { !sources.contains($0.id) }
        let index = children.reversed().dropFirst(insertion).filter { !sources.contains($0.id) }.count
        var reordered = remaining.map(\.id)
        reordered.insert(contentsOf: ordered, at: index)
        guard reordered != children.map(\.id) else { return nil }
        let point: InsertionPoint = group != nil ? .group(parent, index: index) : .layer(parent, index: index)
        return .nodes(ordered, point)
    }

    /// Drag validation runs on the input path, so it walks the moved nodes and destination ancestors only.
    /// The destination's sibling array is walked once when accepting the drop.
    private func nodeDropSources(_ ids: [NodeID], parent: NodeID, in document: Document) -> [NodeID]? {
        let sources = Set(ids)
        guard !sources.isEmpty, !sources.contains(parent) else { return nil }
        if let layer = document.layer(parent) {
            guard layer.isVisible, !layer.isLocked else { return nil }
        } else {
            guard document.node(parent)?.isGroup == true, document.isEditable(parent),
                  !document.ancestors(of: parent).contains(where: sources.contains) else { return nil }
        }
        guard ids.allSatisfy({ id in
            guard document.isEditable(id) else { return false }
            let previous = document.parentGroup(of: id)?.group
            return previous?.isClipGroup != true || previous?.children.last?.id != id
        }) else { return nil }
        let ordered = document.topLevel(ids)
        return ordered.isEmpty ? nil : ordered
    }
}

func nextPanelName(_ base: String, existing: [String]) -> String {
    let names = Set(existing)
    var index = 1
    while names.contains("\(base) \(index)") { index += 1 }
    return "\(base) \(index)"
}
