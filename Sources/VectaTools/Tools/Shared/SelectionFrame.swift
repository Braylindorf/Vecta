// The Selection tool's bounding box, which may be rotated. A box keeps the angle of what is selected when that
// angle is known: a single live rectangle, ellipse, polygon or star, text or image carries its own rotation, and
// the objects the Selection, Rotate or other transform tools last turned keep the angle they were turned to (one
// remembered set per window). That memory holds while those objects are unchanged except by those tools; editing
// them any other way (anchors, commands, undo) drops it, as does a transform that leaves the box upright, and the
// box falls back to the objects' own angle or to upright.
import VectaCore

@MainActor
struct SelectionFrame: Equatable {
    /// The box in its own upright space.
    var box: CGRect
    /// Radians the box is turned by (about the document origin).
    var angle: Double

    var toDocument: CGAffineTransform { CGAffineTransform(rotationAngle: angle) }
    var toLocal: CGAffineTransform { CGAffineTransform(rotationAngle: -angle) }
    var isRotated: Bool { abs(remainder(angle, .pi / 2)) > 1e-9 }

    /// The box's corners in the document, clockwise from its top-left.
    var corners: [CGPoint] {
        [CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.minY), CGPoint(x: box.maxX, y: box.maxY),
         CGPoint(x: box.minX, y: box.maxY)].map { $0.applying(toDocument) }
    }
    var center: CGPoint { CGPoint(x: box.midX, y: box.midY).applying(toDocument) }
    var outline: VectorPath { .polygon(corners) }

    /// A handle's position in the document.
    func point(_ handle: BoxHandle) -> CGPoint { handle.point(in: box).applying(toDocument) }

    /// The frame after a transform that keeps it a rotated rectangle (a move, a rotation, a scale along its axes).
    func applying(_ t: CGAffineTransform) -> SelectionFrame? {
        let a = point(.topLeft).applying(t), b = point(.topRight).applying(t), d = point(.bottomLeft).applying(t)
        let across = b - a, down = d - a
        guard Double(across.length) > 1e-9, Double(down.length) > 1e-9,
              abs(Double(across.x * down.x + across.y * down.y)) <= 1e-6 * Double(across.length * down.length),
              Double(across.x * down.y - across.y * down.x) > 0 else { return nil }
        let turned = atan2(Double(across.y), Double(across.x))
        let origin = a.applying(CGAffineTransform(rotationAngle: -turned))
        return SelectionFrame(box: CGRect(x: origin.x, y: origin.y, width: across.length, height: down.length), angle: turned)
    }

    // MARK: Memory

    private struct Memory {
        var nodes: [NodeID]
        var revisions: [UInt64]
        var angle: Double
    }

    private static var memories: [(key: ObjectIdentifier, memory: Memory)] = []

    /// Remembers that the selected objects now stand at `angle` (after a tool rotated or reshaped them).
    static func remember(angle: Double, for context: any ToolContext) {
        let key = ObjectIdentifier(context)
        memories.removeAll { $0.key == key }
        let nodes = context.document.topLevel(context.selection.nodes)
        guard abs(remainder(angle, 2 * .pi)) > 1e-9 else { return }
        let revisions = nodes.map { context.document.node($0)?.revision ?? 0 }
        memories.append((key, Memory(nodes: nodes, revisions: revisions, angle: angle)))
        if memories.count > 8 { memories.removeFirst() }
    }

    /// Forgets the remembered angle.
    static func forget(_ context: any ToolContext) {
        let key = ObjectIdentifier(context)
        memories.removeAll { $0.key == key }
    }

    /// The angle the tools left the current selection at, if it still applies.
    private static func rememberedAngle(_ context: any ToolContext, nodes: [NodeID]) -> Double? {
        let key = ObjectIdentifier(context)
        guard let memory = memories.first(where: { $0.key == key })?.memory, memory.nodes == nodes,
              memory.revisions == nodes.map({ context.document.node($0)?.revision ?? 0 }) else { return nil }
        return memory.angle
    }

    // MARK: The current frame

    /// The frame of the selection's top-level objects, or nil for an empty selection.
    static func current(_ context: any ToolContext) -> SelectionFrame? {
        let document = context.document
        let nodes = document.topLevel(context.selection.nodes)
        guard !nodes.isEmpty else { return nil }
        let angle = rememberedAngle(context, nodes: nodes)
            ?? (nodes.count == 1 ? document.node(nodes[0]).flatMap(ownAngle) : nil)
            ?? 0
        // A quarter turn leaves the box upright.
        if abs(remainder(angle, .pi / 2)) < 1e-9 {
            let bounds = ToolSupport.selectionBounds(context)
            return bounds.isNull ? nil : SelectionFrame(box: bounds, angle: 0)
        }
        let back = CGAffineTransform(rotationAngle: -angle)
        let box = nodes.reduce(CGRect.null) { rect, id in
            guard let node = document.node(id) else { return rect }
            return rect.unionIgnoringNull(uprightBounds(of: node, undoing: back))
        }
        return box.isNull ? nil : SelectionFrame(box: box, angle: angle)
    }

    /// The rotation an object carries itself, when it has one.
    static func ownAngle(_ node: Node) -> Double? {
        switch node.content {
        case .path(let p):
            switch p.liveShape {
            case .rectangle(_, _, let r)?, .ellipse(_, let r)?, .polygon(_, _, _, let r)?, .star(_, _, _, _, let r)?: return r
            default: return nil
            }
        case .text(let t): return atan2(Double(t.transform.b), Double(t.transform.a))
        case .image(let i): return atan2(Double(i.transform.b), Double(i.transform.a))
        case .group: return nil
        }
    }

    /// The bounds of a node's geometry after `back` turns it upright.
    private static func uprightBounds(of node: Node, undoing back: CGAffineTransform) -> CGRect {
        switch node.content {
        case .path(let p): return p.path.applying(back).bounds
        case .group(let g):
            if g.isClipGroup, let clip = g.children.last { return uprightBounds(of: clip, undoing: back) }
            return g.children.filter(\.isVisible).reduce(CGRect.null) { $0.unionIgnoringNull(uprightBounds(of: $1, undoing: back)) }
        case .text(let t):
            return VectorPath.rect(TextLayout.cached(for: t).localBounds).applying(t.transform).applying(back).controlBounds
        case .image: return OverlayKit.outline(of: node).applying(back).controlBounds
        }
    }
}
