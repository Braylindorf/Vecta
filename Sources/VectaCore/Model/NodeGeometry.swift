// OWNER: lead (contract). Bounds, transforms and outlines of nodes.
import CoreGraphics
import Foundation

public extension Node {
    /// Bounds of the geometry alone (no stroke width, no effects), in document space. `.null` when empty.
    var geometryBounds: CGRect {
        switch content {
        case .path(let p): return p.path.bounds
        case .group(let g):
            if g.isClipGroup, let clip = g.children.last { return clip.geometryBounds }
            return g.children.reduce(CGRect.null) { $0.unionIgnoringNull($1.geometryBounds) }
        case .text(let t): return TextLayout.cached(for: t).bounds
        case .image(let i): return CGRect(origin: .zero, size: i.size).applying(i.transform)
        }
    }

    /// Bounds of everything the node paints: geometry plus strokes and effects.
    var visualBounds: CGRect {
        var rect: CGRect
        switch content {
        case .group(let g):
            if g.isClipGroup, let clip = g.children.last { rect = clip.geometryBounds } else {
                rect = g.children.reduce(CGRect.null) { $0.unionIgnoringNull($1.visualBounds) }
            }
        default: rect = geometryBounds
        }
        guard !rect.isNull else { return rect }
        // A path's strokes are measured from their real outlines, so a right-angled corner is not padded by the
        // full miter limit. Very large paths keep the quick conservative estimate.
        if case .path(let p) = content, p.path.anchorCount <= 4000, !appearance.strokes.isEmpty {
            var painted = appearance.fills.contains { $0.isVisible } ? rect : CGRect.null
            for stroke in appearance.strokes where stroke.isVisible && stroke.width > 0 {
                var geometry = stroke.geometry
                if stroke.alignment != .center { geometry.width *= 2 }
                var bounds = p.path.stroked(geometry).bounds
                if stroke.alignment == .inside { bounds = bounds.intersection(rect) }
                for arrow in Arrowheads.paths(for: p.path, stroke: stroke) { bounds = bounds.unionIgnoringNull(arrow.bounds) }
                painted = painted.unionIgnoringNull(bounds)
            }
            if painted.isNull { painted = rect }
            let reach = appearance.effects.reduce(0) { $0 + $1.reach }
            return reach > 0 ? painted.insetBy(dx: -reach, dy: -reach) : painted
        }
        let outset = appearance.outset
        return outset > 0 ? rect.insetBy(dx: -outset, dy: -outset) : rect
    }

    /// The node's outline as one path in document space: a path's own geometry, a group's children combined,
    /// text converted to glyph outlines, an image's frame.
    var outline: VectorPath {
        switch content {
        case .path(let p): p.path
        case .group(let g): g.children.reduce(VectorPath()) { $0 + $1.outline }
        case .text(let t): TextLayout.cached(for: t).outlines
        case .image(let i): VectorPath.rect(CGRect(origin: .zero, size: i.size)).applying(i.transform)
        }
    }

    /// Applies an affine transform to the node and everything in it. Path anchors are transformed directly
    /// (geometry is baked); text and images compose it into their own transform.
    mutating func apply(_ t: CGAffineTransform, scaleStrokes: Bool = false) {
        guard !t.isIdentity else { return }
        appearance = appearance.applying(t, scaleStrokes: scaleStrokes)
        switch content {
        case .path(var p):
            p.path.apply(t)
            p.liveShape = p.liveShape?.applying(t)
            content = .path(p)
        case .group:
            withChildren { children in for i in children.indices { children[i].apply(t, scaleStrokes: scaleStrokes) } }
        case .text(var text):
            text.transform = text.transform.concatenating(t)
            content = .text(text)
        case .image(var image):
            image.transform = image.transform.concatenating(t)
            content = .image(image)
        }
    }

    func applying(_ t: CGAffineTransform, scaleStrokes: Bool = false) -> Node {
        var copy = self
        copy.apply(t, scaleStrokes: scaleStrokes)
        return copy
    }
}

public extension LiveShape {
    /// The shape after `t`, or nil when the transform cannot be expressed in the shape's parameters
    /// (shear, non-uniform scale of a rotated shape), in which case the path stops being live.
    func applying(_ t: CGAffineTransform) -> LiveShape? {
        // Decompose into rotation + scale; reject shear and reflection.
        let sx = hypot(t.a, t.b), sy = hypot(t.c, t.d)
        guard sx > 1e-9, sy > 1e-9 else { return nil }
        let dot = (t.a * t.c + t.b * t.d) / (sx * sy)
        let det = t.a * t.d - t.b * t.c
        guard abs(dot) < 1e-6, det > 0 else { return nil }
        let angle = Double(atan2(t.b, t.a))
        let uniform = abs(sx - sy) < 1e-6 * max(sx, sy)
        switch self {
        case .rectangle(let frame, let radii, let rotation):
            guard uniform || abs(rotation) < 1e-9 else { return nil }
            let c = frame.center.applying(t)
            let size = CGSize(width: frame.width * sx, height: frame.height * sy)
            return .rectangle(frame: CGRect(x: c.x - size.width / 2, y: c.y - size.height / 2, width: size.width, height: size.height),
                              cornerRadii: radii.map { $0 * Double(min(sx, sy)) }, rotation: rotation + angle)
        case .ellipse(let frame, let rotation):
            guard uniform || abs(rotation) < 1e-9 else { return nil }
            let c = frame.center.applying(t)
            let size = CGSize(width: frame.width * sx, height: frame.height * sy)
            return .ellipse(frame: CGRect(x: c.x - size.width / 2, y: c.y - size.height / 2, width: size.width, height: size.height),
                            rotation: rotation + angle)
        case .polygon(let center, let radius, let sides, let rotation):
            guard uniform else { return nil }
            return .polygon(center: center.applying(t), radius: radius * Double(sx), sides: sides, rotation: rotation + angle)
        case .star(let center, let outer, let inner, let points, let rotation):
            guard uniform else { return nil }
            return .star(center: center.applying(t), outerRadius: outer * Double(sx), innerRadius: inner * Double(sx),
                         points: points, rotation: rotation + angle)
        case .line(let a, let b):
            return .line(from: a.applying(t), to: b.applying(t))
        }
    }
}

public extension Document {
    /// Union of the geometry bounds of the given nodes. `.null` when none exist.
    func geometryBounds(of ids: some Sequence<NodeID>) -> CGRect {
        ids.reduce(CGRect.null) { $0.unionIgnoringNull(node($1)?.geometryBounds ?? .null) }
    }
    func visualBounds(of ids: some Sequence<NodeID>) -> CGRect {
        ids.reduce(CGRect.null) { $0.unionIgnoringNull(node($1)?.visualBounds ?? .null) }
    }
    /// Bounds of all visible artwork.
    var artworkBounds: CGRect {
        layers.filter(\.isVisible).reduce(CGRect.null) { rect, layer in
            layer.children.filter(\.isVisible).reduce(rect) { $0.unionIgnoringNull($1.visualBounds) }
        }
    }
    /// Bounds of every artboard.
    var artboardBounds: CGRect { artboards.reduce(CGRect.null) { $0.unionIgnoringNull($1.frame) } }
    /// The artboard under `point`, frontmost (last) first.
    func artboard(at point: CGPoint) -> Artboard? { artboards.last { $0.frame.contains(point) } }
}
