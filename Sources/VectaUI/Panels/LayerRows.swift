import AppKit
import VectaCore

/// Outline identities survive commits, row movement and undo. A node revision lets unchanged subtrees
/// keep their existing rows and artwork snapshots.
final class LayerRows {
    struct State: Equatable {
        var title: String
        var visible: Bool
        var locked: Bool
        var color: RGBAColor
        var symbol: String
    }

    final class Row: NSObject {
        let id: NodeID
        let isLayer: Bool
        var state: State
        var node: Node?
        var children: [Row] = []
        weak var parent: Row?

        init(id: NodeID, isLayer: Bool, state: State) {
            self.id = id
            self.isLayer = isLayer
            self.state = state
        }

        var isExpandable: Bool { isLayer || node?.isGroup == true }
    }

    struct Change {
        var rows: Set<NodeID> = []
        var structure: Set<NodeID> = []
        var rootsChanged = false
    }

    private(set) var roots: [Row] = []
    private(set) var byID: [NodeID: Row] = [:]
    private var revision: Int?

    func update(_ session: EditorSession) -> Change {
        guard revision != session.commitRevision else { return Change() }
        revision = session.commitRevision
        var change = Change()
        let next = session.committedDocument.layers.reversed().map { layer in
            let state = State(title: layer.name, visible: layer.isVisible, locked: layer.isLocked, color: layer.color,
                              symbol: "square.3.layers.3d")
            let row = obtain(layer.id, isLayer: true, state: state, change: &change)
            let children = layer.children.reversed().map { updateNode($0, parent: row, color: layer.color, change: &change) }
            setChildren(children, for: row, change: &change)
            return row
        }
        if next.map(\.id) != roots.map(\.id) {
            change.rootsChanged = true
            roots = next
        }
        if change.rootsChanged || !change.structure.isEmpty {
            // Only enumerate the full tree when its topology was changed. A reparented row is still present.
            var retained: [NodeID: Row] = [:]
            func visit(_ rows: [Row]) {
                for row in rows {
                    retained[row.id] = row
                    visit(row.children)
                }
            }
            visit(roots)
            byID = retained
        }
        return change
    }

    private func updateNode(_ node: Node, parent: Row, color: RGBAColor, change: inout Change) -> Row {
        if let cached = byID[node.id], cached.node?.revision == node.revision, cached.state.color == color {
            cached.parent = parent
            return cached
        }

        let symbol: String = switch node.content {
        case .path: "pencil.tip"
        case .group(let group): group.isClipGroup ? "rectangle.on.rectangle.angled" : "folder"
        case .text: "textformat"
        case .image: "photo"
        }
        let row = obtain(node.id, isLayer: false,
                         state: State(title: node.displayName, visible: node.isVisible, locked: node.isLocked,
                                      color: color, symbol: symbol), change: &change)
        if row.node?.revision != node.revision {
            row.node = node
            change.rows.insert(row.id)
        }
        row.parent = parent
        if node.isGroup || !row.children.isEmpty {
            let children = node.children.reversed().map { updateNode($0, parent: row, color: color, change: &change) }
            setChildren(children, for: row, change: &change)
        }
        return row
    }

    private func obtain(_ id: NodeID, isLayer: Bool, state: State, change: inout Change) -> Row {
        if let row = byID[id] {
            if row.state != state {
                row.state = state
                change.rows.insert(id)
            }
            return row
        }
        let row = Row(id: id, isLayer: isLayer, state: state)
        byID[id] = row
        change.rows.insert(id)
        return row
    }

    private func setChildren(_ children: [Row], for row: Row, change: inout Change) {
        if row.children.map(\.id) != children.map(\.id) {
            row.children = children
            change.structure.insert(row.id)
        }
    }
}
