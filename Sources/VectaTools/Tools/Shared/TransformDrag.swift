// Dragging a transform onto selected objects: a display-only live transform during the drag, baked into the
// geometry on release. Holding Option leaves the originals in place and transforms copies instead.
import VectaCore

@MainActor
final class TransformDrag {
    /// The top-level objects being transformed (a group moves its members).
    let originals: [NodeID]
    /// Copies inserted for an Option-drag; empty otherwise.
    private(set) var copies: [NodeID] = []
    private(set) var transform: CGAffineTransform = .identity

    var isCopying: Bool { !copies.isEmpty }
    /// The objects the transform applies to right now.
    var targets: [NodeID] { isCopying ? copies : originals }

    init(selection: [NodeID], in document: Document) {
        originals = document.topLevel(selection).filter { document.isEditable($0) }
    }

    /// Switches between transforming the originals and transforming copies of them (Option).
    func setCopying(_ copying: Bool, _ context: any ToolContext) {
        guard copying != isCopying, !originals.isEmpty else { return }
        if copying {
            context.setLiveTransform(nil, for: originals)
            var made: [NodeID] = []
            for id in originals {
                guard let node = context.document.node(id) else { continue }
                let copy = node.withNewIDs()
                if context.document.insert([copy], at: .above(id)) { made.append(copy.id) }
            }
            copies = made
        } else {
            context.setLiveTransform(nil, for: copies)
            context.document.removeNodes(copies)
            copies = []
        }
        context.setLiveTransform(transform, for: targets)
    }

    /// Shows `t` on the targets without touching their geometry.
    func update(_ t: CGAffineTransform, _ context: any ToolContext) {
        transform = t
        context.setLiveTransform(t, for: targets)
    }

    /// Bakes the transform into the targets and selects them. Returns false when nothing changed.
    @discardableResult
    func bake(_ context: any ToolContext, scaleStrokes: Bool) -> Bool {
        context.setLiveTransform(nil, for: originals + copies)
        let ids = targets
        let changed = !transform.isIdentity || isCopying
        if !transform.isIdentity {
            let t = transform
            context.document.updateNodes(ids) { node in
                let shape = node.pathContent?.liveShape
                node.apply(t, scaleStrokes: scaleStrokes)
                // A rotated rectangle or ellipse scaled along its own axes is still that shape.
                if let shape, node.pathContent?.liveShape == nil, let kept = Self.alongAxes(shape, t) {
                    node.pathContent?.liveShape = kept
                    node.pathContent?.path = kept.path
                }
            }
        }
        if isCopying { context.selection.set(ids) }
        return changed
    }

    /// Drops the live transform and any copies.
    func discard(_ context: any ToolContext) {
        context.setLiveTransform(nil, for: originals + copies)
        if isCopying { context.document.removeNodes(copies); copies = [] }
        transform = .identity
    }

    /// A rotated rectangle or ellipse after a transform that scales it along its own axes (what a rotated bounding
    /// box does), or nil when the transform shears or flips it.
    static func alongAxes(_ shape: LiveShape, _ t: CGAffineTransform) -> LiveShape? {
        let frame: CGRect, rotation: Double
        switch shape {
        case .rectangle(let f, _, let r), .ellipse(let f, let r): frame = f; rotation = r
        default: return nil
        }
        let linear = CGAffineTransform(a: t.a, b: t.b, c: t.c, d: t.d, tx: 0, ty: 0)
        let m = CGAffineTransform(rotationAngle: rotation).concatenating(linear).concatenating(CGAffineTransform(rotationAngle: -rotation))
        let scale = max(abs(m.a), abs(m.d), 1e-12)
        guard abs(m.b) <= scale * 1e-9, abs(m.c) <= scale * 1e-9, m.a > 0, m.d > 0 else { return nil }
        let center = frame.center.applying(t)
        let size = CGSize(width: frame.width * m.a, height: frame.height * m.d)
        let placed = CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height)
        switch shape {
        case .rectangle(_, let radii, _): return .rectangle(frame: placed, cornerRadii: radii.map { $0 * Double(min(m.a, m.d)) }, rotation: rotation)
        default: return .ellipse(frame: placed, rotation: rotation)
        }
    }
}
