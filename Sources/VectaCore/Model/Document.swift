// OWNER: lead (contract). The document. Persisted through VectaIO: keep names and raw values; add freely.
import CoreGraphics
import Foundation

public struct Artboard: Sendable, Identifiable, Hashable, Codable {
    public var id: NodeID
    public var name: String
    /// Position and size on the pasteboard, in document points.
    public var frame: CGRect
    /// Nil shows the default white board; exports are transparent unless a background is chosen there.
    public var background: RGBAColor?
    public init(id: NodeID = .make(), name: String, frame: CGRect, background: RGBAColor? = nil) {
        self.id = id; self.name = name; self.frame = frame; self.background = background
    }
}

/// A top-level layer. Layers stack back to front: `Document.layers[0]` is at the back.
public struct Layer: Sendable, Identifiable, Equatable, Codable {
    public var id: NodeID
    public var name: String
    public var isVisible: Bool
    public var isLocked: Bool
    /// Colour of selection outlines for objects on this layer.
    public var color: RGBAColor
    public var opacity: Double
    /// Paint order: index 0 is at the back.
    public var children: [Node]

    public init(id: NodeID = .make(), name: String, children: [Node] = [], isVisible: Bool = true,
                isLocked: Bool = false, color: RGBAColor = Layer.palette[0], opacity: Double = 1) {
        self.id = id; self.name = name; self.children = children; self.isVisible = isVisible
        self.isLocked = isLocked; self.color = color; self.opacity = opacity
    }

    /// Selection colours assigned to new layers in turn.
    public static let palette: [RGBAColor] = [
        RGBAColor(hex: 0x4F80FF), RGBAColor(hex: 0xFF4F4F), RGBAColor(hex: 0x4FBF4F), RGBAColor(hex: 0xB04FFF),
        RGBAColor(hex: 0xFF9D2E), RGBAColor(hex: 0x2EC4C4), RGBAColor(hex: 0xE0529C), RGBAColor(hex: 0x8C8C2E),
    ]
}

public struct Guide: Sendable, Identifiable, Hashable, Codable {
    public enum Axis: String, Sendable, Codable { case horizontal, vertical }
    public var id: NodeID
    public var axis: Axis
    /// Document y for a horizontal guide, x for a vertical one.
    public var position: Double
    public init(id: NodeID = .make(), axis: Axis, position: Double) { self.id = id; self.axis = axis; self.position = position }
}

public struct Swatch: Sendable, Identifiable, Hashable, Codable {
    public var id: NodeID
    public var name: String
    public var paint: Paint
    public init(id: NodeID = .make(), name: String, paint: Paint) { self.id = id; self.name = name; self.paint = paint }
}

public enum MeasurementUnit: String, Sendable, Codable, CaseIterable {
    case points, pixels, inches, millimeters, centimeters, picas

    /// Document points per one of this unit.
    public var pointsPerUnit: Double {
        switch self {
        case .points, .pixels: 1
        case .inches: 72
        case .millimeters: 72 / 25.4
        case .centimeters: 72 / 2.54
        case .picas: 12
        }
    }
    public var abbreviation: String {
        switch self {
        case .points: "pt"
        case .pixels: "px"
        case .inches: "in"
        case .millimeters: "mm"
        case .centimeters: "cm"
        case .picas: "pc"
        }
    }
}

public struct DocumentSettings: Sendable, Hashable, Codable {
    public var units: MeasurementUnit
    /// Distance between major grid lines, in points, and how many subdivisions each has.
    public var gridSpacing: Double
    public var gridSubdivisions: Int
    /// Scale strokes and effects along with objects when transforming.
    public var scaleStrokes: Bool
    public init(units: MeasurementUnit = .points, gridSpacing: Double = 72, gridSubdivisions: Int = 8,
                scaleStrokes: Bool = false) {
        self.units = units; self.gridSpacing = gridSpacing; self.gridSubdivisions = gridSubdivisions
        self.scaleStrokes = scaleStrokes
    }
}

/// Where a node sits in the tree: its layer, then child indices down through groups.
public struct NodeLocation: Sendable, Hashable {
    public var layer: Int
    /// Index into the layer's children, then into each nested group's children. Never empty.
    public var indices: [Int]
    public init(layer: Int, indices: [Int]) { self.layer = layer; self.indices = indices }
    /// The location of the group that holds this node, or nil when the layer holds it directly.
    public var parent: NodeLocation? {
        indices.count > 1 ? NodeLocation(layer: layer, indices: Array(indices.dropLast())) : nil
    }
    /// Paint order comparison: true when `self` paints before (is behind) `other`.
    public func isBehind(_ other: NodeLocation) -> Bool {
        layer != other.layer ? layer < other.layer : indices.lexicographicallyPrecedes(other.indices)
    }
}

/// Where new nodes go.
public enum InsertionPoint: Sendable, Hashable {
    /// On top of everything in this layer.
    case topOfLayer(NodeID)
    /// At `index` of a layer's children (0 = back).
    case layer(NodeID, index: Int)
    /// At `index` of a group's children (0 = back).
    case group(NodeID, index: Int)
    /// Directly above (in front of) an existing node, in the same parent.
    case above(NodeID)
    /// Directly below (behind) an existing node.
    case below(NodeID)
}

/// A vector document: artboards on an infinite pasteboard, and layers of objects.
///
/// Coordinates are document points (1/72 inch), origin at the top-left of the pasteboard, y down.
/// The document is a value: copies share every untouched node, so a history snapshot is cheap.
public struct Document: Sendable {
    public var artboards: [Artboard]
    /// Back to front. Never empty in a document the app shows.
    public var layers: [Layer] { didSet { index = NodeIndex() } }
    public var guides: [Guide]
    public var swatches: [Swatch]
    public var settings: DocumentSettings
    /// Colour mode, working profiles and conversion intent.
    public var colorSettings: ColorSettings
    /// Embedded images by ID.
    public var assets: [AssetID: ImageAsset]
    /// Lazily built lookup from node ID to location; replaced on every structural write.
    private var index = NodeIndex()

    public init(artboards: [Artboard], layers: [Layer] = [Layer(name: "Layer 1")], guides: [Guide] = [],
                swatches: [Swatch] = Document.defaultSwatches, settings: DocumentSettings = DocumentSettings(),
                assets: [AssetID: ImageAsset] = [:], colorSettings: ColorSettings = ColorSettings()) {
        self.artboards = artboards; self.layers = layers; self.guides = guides; self.swatches = swatches
        self.settings = settings; self.assets = assets; self.colorSettings = colorSettings
    }

    /// A new document with one artboard of `size` at the origin and one empty layer.
    public init(size: CGSize, units: MeasurementUnit = .points) {
        self.init(artboards: [Artboard(name: "Artboard 1", frame: CGRect(origin: .zero, size: size))],
                  settings: DocumentSettings(units: units))
    }

    public static let defaultSwatches: [Swatch] = [
        ("White", 0xFFFFFF), ("Black", 0x000000), ("Charcoal", 0x333333), ("Gray", 0x8C8C8C), ("Silver", 0xD9D9D9),
        ("Red", 0xE5342B), ("Orange", 0xF28C28), ("Yellow", 0xF7D038), ("Lime", 0xA3D84E), ("Green", 0x2FA84F),
        ("Teal", 0x1FA6A0), ("Cyan", 0x34B8E8), ("Blue", 0x2F63C7), ("Indigo", 0x4B3FB5), ("Violet", 0x8B46C9),
        ("Magenta", 0xD6409F), ("Rose", 0xEE5A7B), ("Brown", 0x8B5A2B),
    ].map { Swatch(name: $0.0, paint: .solid(RGBAColor(hex: $0.1))) }
}

// MARK: - Lookup

/// Thread-safe, lazily built ID → location map shared by copies of an unchanged document.
final class NodeIndex: @unchecked Sendable {
    private let lock = NSLock()
    private var map: [NodeID: NodeLocation]?

    func locations(for layers: [Layer]) -> [NodeID: NodeLocation] {
        lock.lock(); defer { lock.unlock() }
        if let map { return map }
        var built: [NodeID: NodeLocation] = [:]
        func visit(_ nodes: [Node], layer: Int, prefix: [Int]) {
            for (i, node) in nodes.enumerated() {
                let indices = prefix + [i]
                built[node.id] = NodeLocation(layer: layer, indices: indices)
                if case .group(let g) = node.content { visit(g.children, layer: layer, prefix: indices) }
            }
        }
        for (l, layer) in layers.enumerated() { visit(layer.children, layer: l, prefix: []) }
        map = built
        return built
    }
}

public extension Document {
    /// Where `id` sits in the tree. O(1) after the first lookup following a structural change.
    func location(of id: NodeID) -> NodeLocation? { index.locations(for: layers)[id] }

    func node(at location: NodeLocation) -> Node? {
        guard layers.indices.contains(location.layer), let first = location.indices.first,
              layers[location.layer].children.indices.contains(first) else { return nil }
        var node = layers[location.layer].children[first]
        for i in location.indices.dropFirst() {
            guard case .group(let g) = node.content, g.children.indices.contains(i) else { return nil }
            node = g.children[i]
        }
        return node
    }

    func node(_ id: NodeID) -> Node? { location(of: id).flatMap(node(at:)) }
    func contains(_ id: NodeID) -> Bool { location(of: id) != nil }

    func layer(_ id: NodeID) -> Layer? { layers.first { $0.id == id } }
    func layerIndex(_ id: NodeID) -> Int? { layers.firstIndex { $0.id == id } }
    /// The layer that holds `id`, however deeply nested.
    func layer(containing id: NodeID) -> Layer? { location(of: id).map { layers[$0.layer] } }

    /// The group that directly holds `id`, or nil when a layer does.
    func parentGroup(of id: NodeID) -> Node? { location(of: id)?.parent.flatMap(node(at:)) }

    /// IDs of every ancestor group, innermost first.
    func ancestors(of id: NodeID) -> [NodeID] {
        var out: [NodeID] = []
        var location = location(of: id)?.parent
        while let l = location { if let n = node(at: l) { out.append(n.id) }; location = l.parent }
        return out
    }

    /// True when the node, every ancestor group and its layer are visible and unlocked.
    func isEditable(_ id: NodeID) -> Bool {
        guard let location = location(of: id) else { return false }
        let layer = layers[location.layer]
        guard layer.isVisible, !layer.isLocked else { return false }
        var path = location.indices
        while !path.isEmpty {
            guard let n = node(at: NodeLocation(layer: location.layer, indices: path)), n.isVisible, !n.isLocked else { return false }
            path.removeLast()
        }
        return true
    }

    /// Every node, back to front, parents before their children.
    func forEachNode(_ body: (Node, _ layer: Layer) -> Void) {
        for layer in layers { for node in layer.children { node.forEachDescendant { body($0, layer) } } }
    }

    /// Total number of nodes, including groups.
    var nodeCount: Int { index.locations(for: layers).count }

    /// The given IDs sorted back to front, dropping any that are not in the document.
    func sortedByPaintOrder(_ ids: some Sequence<NodeID>) -> [NodeID] {
        ids.compactMap { id in location(of: id).map { (id, $0) } }
            .sorted { $0.1.isBehind($1.1) }.map(\.0)
    }

    /// Removes IDs whose ancestor is also in the set (moving a group already moves its children).
    func topLevel(_ ids: some Sequence<NodeID>) -> [NodeID] {
        let set = Set(ids)
        return sortedByPaintOrder(set).filter { id in !ancestors(of: id).contains(where: set.contains) }
    }
}

// MARK: - Mutation

public extension Document {
    /// Mutates one node in place. Returns false when the node is not in the document.
    /// Changing a group's children through this is allowed; the lookup index refreshes itself.
    @discardableResult
    mutating func updateNode(_ id: NodeID, _ body: (inout Node) -> Void) -> Bool {
        guard let location = location(of: id) else { return false }
        func descend(_ nodes: inout [Node], _ indices: ArraySlice<Int>) {
            guard let first = indices.first, nodes.indices.contains(first) else { return }
            if indices.count == 1 { body(&nodes[first]) } else {
                nodes[first].withChildren { descend(&$0, indices.dropFirst()) }
            }
        }
        descend(&layers[location.layer].children, location.indices[...])
        return true
    }

    /// Mutates several nodes. IDs that are missing are skipped.
    mutating func updateNodes(_ ids: some Sequence<NodeID>, _ body: (inout Node) -> Void) {
        for id in ids { updateNode(id, body) }
    }

    /// Removes nodes (and everything inside them). Returns what was removed, back to front.
    @discardableResult
    mutating func removeNodes(_ ids: some Sequence<NodeID>) -> [Node] {
        let doomed = Set(ids)
        guard !doomed.isEmpty else { return [] }
        var removed: [Node] = []
        func sweep(_ nodes: inout [Node]) {
            guard nodes.contains(where: { doomed.contains($0.id) || $0.isGroup }) else { return }
            var kept: [Node] = []
            kept.reserveCapacity(nodes.count)
            for var node in nodes {
                if doomed.contains(node.id) { removed.append(node); continue }
                if node.isGroup, node.containsAny(of: doomed) { node.withChildren { sweep(&$0) } }
                kept.append(node)
            }
            nodes = kept
        }
        for l in layers.indices { sweep(&layers[l].children) }
        return removed
    }

    /// Inserts nodes, keeping their order (the last one ends up frontmost). Returns false when the insertion
    /// point no longer exists. Inserting artwork into a clip group never displaces its mask.
    @discardableResult
    mutating func insert(_ nodes: [Node], at point: InsertionPoint) -> Bool {
        guard !nodes.isEmpty else { return true }
        switch point {
        case .topOfLayer(let id):
            guard let l = layerIndex(id) else { return false }
            layers[l].children.append(contentsOf: nodes)
        case .layer(let id, let index):
            guard let l = layerIndex(id) else { return false }
            layers[l].children.insert(contentsOf: nodes, at: clamp(index, 0, layers[l].children.count))
        case .group(let id, let index):
            guard let group = node(id)?.group else { return false }
            let front = group.isClipGroup ? max(0, group.children.count - 1) : group.children.count
            updateNode(id) { $0.withChildren { $0.insert(contentsOf: nodes, at: clamp(index, 0, front)) } }
        case .above(let id), .below(let id):
            guard let location = location(of: id), let last = location.indices.last else { return false }
            let index: Int = if case .above = point { last + 1 } else { last }
            if let parent = location.parent.flatMap(node(at:)) {
                return insert(nodes, at: .group(parent.id, index: index))
            } else {
                layers[location.layer].children.insert(contentsOf: nodes, at: clamp(index, 0, layers[location.layer].children.count))
            }
        }
        return true
    }

    /// The layer new objects go to: the given layer when it is usable, else the frontmost visible unlocked one.
    func insertionLayer(preferred: NodeID?) -> NodeID? {
        if let preferred, let layer = layer(preferred), layer.isVisible, !layer.isLocked { return preferred }
        return layers.last { $0.isVisible && !$0.isLocked }?.id
    }
}

extension Node {
    /// Whether any descendant (not the node itself) has one of these IDs.
    func containsAny(of ids: Set<NodeID>) -> Bool {
        guard case .group(let g) = content else { return false }
        return g.children.contains { ids.contains($0.id) || $0.containsAny(of: ids) }
    }
}

extension Document: Equatable {
    public static func == (a: Document, b: Document) -> Bool {
        a.artboards == b.artboards && a.layers == b.layers && a.guides == b.guides && a.swatches == b.swatches
            && a.settings == b.settings && a.colorSettings == b.colorSettings && a.assets.keys == b.assets.keys
    }
}
