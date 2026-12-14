// OWNER: lead (contract).
import Foundation

/// What is selected in one document window. Session state, saved with each history step.
public struct Selection: Sendable, Equatable {
    /// Selected objects in the order they were picked; the last is the key object for alignment.
    public private(set) var nodes: [NodeID]
    /// Direct-selected anchors per path node. A node listed here is also in `nodes`.
    public var anchors: [NodeID: Set<AnchorIndex>]

    public init(nodes: [NodeID] = [], anchors: [NodeID: Set<AnchorIndex>] = [:]) {
        self.nodes = []; self.anchors = anchors
        for id in nodes { add(id) }
    }

    public static let empty = Selection()
    public var isEmpty: Bool { nodes.isEmpty }
    public var count: Int { nodes.count }
    public func contains(_ id: NodeID) -> Bool { nodes.contains(id) }
    public var nodeSet: Set<NodeID> { Set(nodes) }
    /// True when at least one anchor is direct-selected.
    public var hasAnchors: Bool { anchors.values.contains { !$0.isEmpty } }

    public mutating func add(_ id: NodeID) { if !nodes.contains(id) { nodes.append(id) } }
    public mutating func remove(_ id: NodeID) { nodes.removeAll { $0 == id }; anchors[id] = nil }
    public mutating func toggle(_ id: NodeID) { if contains(id) { remove(id) } else { add(id) } }
    public mutating func set(_ ids: [NodeID]) { self = Selection(nodes: ids) }
    public mutating func clear() { nodes.removeAll(); anchors.removeAll() }

    /// Drops anything that no longer exists in `document` (after undo, delete, or a structural edit).
    public mutating func prune(to document: Document) {
        nodes.removeAll { !document.contains($0) }
        anchors = anchors.filter { id, indices in
            guard let path = document.node(id)?.path else { return false }
            return indices.allSatisfy { $0.subpath < path.subpaths.count && $0.anchor < path.subpaths[$0.subpath].anchors.count }
        }
    }
}
