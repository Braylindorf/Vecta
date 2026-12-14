// OWNER: lead (contract). The object tree. Persisted through VectaIO: keep names and raw values; add freely.
import CoreGraphics
import Foundation

/// Identifies a node, layer or artboard. Unique within a document; regenerated when content is pasted.
public struct NodeID: Sendable, Hashable, Codable, CustomStringConvertible {
    public var raw: UInt64
    public init(raw: UInt64) { self.raw = raw }
    /// A fresh random identifier.
    public static func make() -> NodeID { NodeID(raw: UInt64.random(in: 1...UInt64.max)) }
    public var description: String { String(raw, radix: 36) }
    public init(from decoder: any Decoder) throws { raw = try decoder.singleValueContainer().decode(UInt64.self) }
    public func encode(to encoder: any Encoder) throws { var c = encoder.singleValueContainer(); try c.encode(raw) }
}

/// A parametric description kept alongside a path so its shape stays editable (corner radius, point count)
/// until the anchors are edited directly. The path is always the geometry that renders.
public enum LiveShape: Sendable, Hashable, Codable {
    /// `frame` is the unrotated rectangle; `rotation` (radians) turns it about its centre.
    case rectangle(frame: CGRect, cornerRadii: [Double], rotation: Double)
    case ellipse(frame: CGRect, rotation: Double)
    case polygon(center: CGPoint, radius: Double, sides: Int, rotation: Double)
    case star(center: CGPoint, outerRadius: Double, innerRadius: Double, points: Int, rotation: Double)
    case line(from: CGPoint, to: CGPoint)

    /// The path this shape describes.
    public var path: VectorPath {
        switch self {
        case .rectangle(let frame, let radii, let rotation):
            VectorPath.roundedRect(frame, radii: radii.map { CGFloat($0) })
                .applying(CGAffineTransform(rotationAngle: rotation).around(frame.center))
        case .ellipse(let frame, let rotation):
            VectorPath.ellipse(in: frame).applying(CGAffineTransform(rotationAngle: rotation).around(frame.center))
        case .polygon(let center, let radius, let sides, let rotation):
            VectorPath.regularPolygon(center: center, radius: radius, sides: sides, rotation: rotation)
        case .star(let center, let outer, let inner, let points, let rotation):
            VectorPath.star(center: center, outerRadius: outer, innerRadius: inner, points: points, rotation: rotation)
        case .line(let a, let b):
            VectorPath.line(from: a, to: b)
        }
    }
}

public struct PathContent: Sendable, Equatable, Codable {
    /// Geometry in document space (transforms are baked into the anchors).
    public var path: VectorPath
    public var fillRule: FillRule
    /// Set while the path still matches a parametric shape; cleared by any direct anchor edit.
    public var liveShape: LiveShape?
    public init(path: VectorPath, fillRule: FillRule = .nonZero, liveShape: LiveShape? = nil) {
        self.path = path; self.fillRule = fillRule; self.liveShape = liveShape
    }
}

public struct GroupContent: Sendable, Equatable, Codable {
    /// Paint order: index 0 is at the back.
    public var children: [Node]
    /// A clipping group: the frontmost child (`children.last`) is the clipping shape and does not paint;
    /// everything else shows only inside it.
    public var isClipGroup: Bool
    public init(children: [Node] = [], isClipGroup: Bool = false) {
        self.children = children; self.isClipGroup = isClipGroup
    }
}

public struct ImageContent: Sendable, Equatable, Codable {
    public var asset: AssetID
    /// The image's natural size in points; it is drawn into (0, 0, size) and then placed by `transform`.
    public var size: CGSize
    public var transform: CGAffineTransform
    public init(asset: AssetID, size: CGSize, transform: CGAffineTransform = .identity) {
        self.asset = asset; self.size = size; self.transform = transform
    }
}

public enum NodeContent: Sendable, Equatable, Codable {
    case path(PathContent)
    case group(GroupContent)
    case text(TextContent)
    case image(ImageContent)
}

/// One object in the document: a path, group, text object or placed image.
///
/// A node is a copy-on-write value. Copies share storage until one is mutated, so document snapshots held by
/// history cost one reference per untouched node. Every mutation gives the node a fresh `revision`.
public struct Node: Sendable, Identifiable, Equatable {
    final class Storage: @unchecked Sendable {
        var id: NodeID
        var name: String
        var isVisible: Bool
        var isLocked: Bool
        var opacity: Double
        var blendMode: BlendMode
        var appearance: Appearance
        var content: NodeContent
        var revision: UInt64

        init(id: NodeID, name: String, isVisible: Bool, isLocked: Bool, opacity: Double, blendMode: BlendMode,
             appearance: Appearance, content: NodeContent, revision: UInt64) {
            self.id = id; self.name = name; self.isVisible = isVisible; self.isLocked = isLocked
            self.opacity = opacity; self.blendMode = blendMode; self.appearance = appearance
            self.content = content; self.revision = revision
        }
        func copy() -> Storage {
            Storage(id: id, name: name, isVisible: isVisible, isLocked: isLocked, opacity: opacity,
                    blendMode: blendMode, appearance: appearance, content: content, revision: revision)
        }
    }

    private var storage: Storage

    public init(id: NodeID = .make(), name: String = "", content: NodeContent, appearance: Appearance = Appearance(),
                opacity: Double = 1, blendMode: BlendMode = .normal, isVisible: Bool = true, isLocked: Bool = false) {
        storage = Storage(id: id, name: name, isVisible: isVisible, isLocked: isLocked, opacity: opacity,
                          blendMode: blendMode, appearance: appearance, content: content, revision: Revision.next())
    }

    /// Storage that is safe to write: unshared, and stamped with a new revision.
    private mutating func writable() -> Storage {
        if !isKnownUniquelyReferenced(&storage) { storage = storage.copy() }
        storage.revision = Revision.next()
        return storage
    }

    public var id: NodeID {
        get { storage.id }
        set { writable().id = newValue }
    }
    /// Changes on every mutation of this node or anything inside it. Two nodes with equal `id` and `revision`
    /// are identical, which is what caches key on.
    public var revision: UInt64 { storage.revision }
    public var name: String {
        get { storage.name }
        set { writable().name = newValue }
    }
    public var isVisible: Bool {
        get { storage.isVisible }
        set { writable().isVisible = newValue }
    }
    public var isLocked: Bool {
        get { storage.isLocked }
        set { writable().isLocked = newValue }
    }
    /// Whole-object opacity, 0…1. A group fades as one image, not child by child.
    public var opacity: Double {
        get { storage.opacity }
        set { writable().opacity = newValue }
    }
    public var blendMode: BlendMode {
        get { storage.blendMode }
        set { writable().blendMode = newValue }
    }
    /// Fills and strokes apply to paths and text; effects apply to every kind of node.
    public var appearance: Appearance {
        get { storage.appearance }
        _modify { let s = writable(); yield &s.appearance }
    }
    public var content: NodeContent {
        get { storage.content }
        _modify { let s = writable(); yield &s.content }
    }

    public static func == (a: Node, b: Node) -> Bool {
        a.storage === b.storage || (a.storage.id == b.storage.id && a.storage.revision == b.storage.revision)
    }
}

// MARK: - Convenience accessors

public extension Node {
    static func path(_ path: VectorPath, appearance: Appearance = .standard, name: String = "",
                     fillRule: FillRule = .nonZero, liveShape: LiveShape? = nil) -> Node {
        Node(name: name, content: .path(PathContent(path: path, fillRule: fillRule, liveShape: liveShape)),
             appearance: appearance)
    }
    static func shape(_ shape: LiveShape, appearance: Appearance = .standard, name: String = "") -> Node {
        .path(shape.path, appearance: appearance, name: name, liveShape: shape)
    }
    static func group(_ children: [Node], name: String = "", isClipGroup: Bool = false) -> Node {
        Node(name: name, content: .group(GroupContent(children: children, isClipGroup: isClipGroup)))
    }

    var pathContent: PathContent? {
        get { if case .path(let p) = content { p } else { nil } }
        set { if let newValue { content = .path(newValue) } }
    }
    /// The node's path when it is a path node.
    var path: VectorPath? { pathContent?.path }
    var group: GroupContent? {
        get { if case .group(let g) = content { g } else { nil } }
        set { if let newValue { content = .group(newValue) } }
    }
    var text: TextContent? {
        get { if case .text(let t) = content { t } else { nil } }
        set { if let newValue { content = .text(newValue) } }
    }
    var image: ImageContent? {
        get { if case .image(let i) = content { i } else { nil } }
        set { if let newValue { content = .image(newValue) } }
    }
    var isGroup: Bool { if case .group = content { true } else { false } }
    /// Direct children (empty unless this is a group).
    var children: [Node] { group?.children ?? [] }

    /// Mutates the children of a group in place. Does nothing for other kinds.
    mutating func withChildren(_ body: (inout [Node]) -> Void) {
        guard case .group(var g) = content else { return }
        // Drop the enum's reference first so the array is uniquely held while `body` edits it.
        content = .group(GroupContent(children: [], isClipGroup: g.isClipGroup))
        body(&g.children)
        content = .group(g)
    }

    /// A display name: the user's name, or one derived from the kind.
    var displayName: String {
        if !name.isEmpty { return name }
        switch content {
        case .path(let p):
            switch p.liveShape {
            case .rectangle: return "Rectangle"
            case .ellipse: return "Ellipse"
            case .polygon: return "Polygon"
            case .star: return "Star"
            case .line: return "Line"
            case nil: return p.path.subpaths.count > 1 ? "Compound Path" : "Path"
            }
        case .group(let g): return g.isClipGroup ? "Clip Group" : "Group"
        case .text(let t):
            let s = t.string.trimmingCharacters(in: .whitespacesAndNewlines)
            return s.isEmpty ? "Text" : String(s.prefix(32))
        case .image: return "Image"
        }
    }

    /// The node and all its descendants, depth-first, parents before children, back to front.
    func forEachDescendant(_ body: (Node) -> Void) {
        body(self)
        if case .group(let g) = content { for child in g.children { child.forEachDescendant(body) } }
    }

    /// A deep copy with fresh identifiers on this node and every descendant (paste, duplicate).
    func withNewIDs() -> Node {
        var copy = self
        copy.id = .make()
        copy.withChildren { children in children = children.map { $0.withNewIDs() } }
        return copy
    }
}

// MARK: - Codable

extension Node: Codable {
    private enum CodingKeys: String, CodingKey { case id, name, visible, locked, opacity, blend, appearance, content }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(NodeID.self, forKey: .id),
                  name: try c.decodeIfPresent(String.self, forKey: .name) ?? "",
                  content: try c.decode(NodeContent.self, forKey: .content),
                  appearance: try c.decodeIfPresent(Appearance.self, forKey: .appearance) ?? Appearance(),
                  opacity: try c.decodeIfPresent(Double.self, forKey: .opacity) ?? 1,
                  blendMode: try c.decodeIfPresent(BlendMode.self, forKey: .blend) ?? .normal,
                  isVisible: try c.decodeIfPresent(Bool.self, forKey: .visible) ?? true,
                  isLocked: try c.decodeIfPresent(Bool.self, forKey: .locked) ?? false)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        if !name.isEmpty { try c.encode(name, forKey: .name) }
        if !isVisible { try c.encode(isVisible, forKey: .visible) }
        if isLocked { try c.encode(isLocked, forKey: .locked) }
        if opacity != 1 { try c.encode(opacity, forKey: .opacity) }
        if blendMode != .normal { try c.encode(blendMode, forKey: .blend) }
        if appearance != Appearance() { try c.encode(appearance, forKey: .appearance) }
        try c.encode(content, forKey: .content)
    }
}
