import CoreGraphics
import VectaCore

/// Simplifies the structural scopes emitted by the PDF scanner before they become editable objects.
enum PDFCleanup {
    static func clip(_ children: [Node], to clip: Node?) -> [Node] {
        guard !children.isEmpty, let clip, let shape = clip.pathContent else { return children }
        let outline = shape.path.cgPath
        let clipBounds = outline.boundingBoxOfPath
        let paintedBounds = children.reduce(CGRect.null) { $0.union(Self.paintedBounds($1)) }
        if clipBounds.contains(paintedBounds) {
            var rectangle = CGRect.zero
            if outline.isRect(&rectangle) { return children }
            // Prove containment against the actual filled path, including holes. Leave highly
            // complex clips in place to bound work on imported files.
            if shape.path.anchorCount <= 128,
               CGPath(rect: paintedBounds, transform: nil)
                .subtracting(outline.normalized(using: shape.fillRule.cgFillRule)).isEmpty {
                return children
            }
        }

        // Quartz draws a clipped, expanding shading. When the shading covers the entire clip,
        // its editable path can be the clip itself, including its original fill rule.
        if children.count == 1, var child = children.first, let shading = child.pathContent,
           child.appearance.fills.count == 1, child.appearance.fills.first?.paint.gradient != nil,
           child.appearance.strokes.isEmpty, child.appearance.effects.isEmpty {
            var rectangle = CGRect.zero
            if shading.path.cgPath.isRect(&rectangle), rectangle.contains(clipBounds) {
                child.content = .path(shape)
                return [child]
            }
        }

        return [.group(children + [clip], isClipGroup: true)]
    }

    static func paintedBounds(_ node: Node) -> CGRect {
        if let text = node.text {
            let ink = TextLayout.cached(for: text).outlines.bounds
            if !ink.isNull {
                let outset = node.appearance.outset
                return ink.insetBy(dx: -outset, dy: -outset)
            }
        }
        if let group = node.group, !group.isClipGroup {
            return group.children.reduce(CGRect.null) { $0.union(paintedBounds($1)) }
        }
        return node.visualBounds
    }

    static func singleChildGroup(_ group: Node) -> Node? {
        guard group.group?.isClipGroup == false, group.children.count == 1, var child = group.children.first else { return nil }
        if group.opacity == 1, group.blendMode == .normal { return child }
        guard child.opacity == 1, child.blendMode == .normal else { return nil }

        // An object's opacity and blend apply to its complete result, just like the wrapper.
        child.opacity = group.opacity
        child.blendMode = group.blendMode
        return child
    }

    static func joinText(_ nodes: [Node]) -> [Node] {
        var result: [Node] = []
        for node in nodes {
            if let previous = result.last, let joined = join(previous, node) {
                result[result.count - 1] = joined
            } else {
                result.append(node)
            }
        }
        return result
    }

    private static func join(_ left: Node, _ right: Node) -> Node? {
        guard let a = left.text, let b = right.text, a.runs.count == 1, b.runs.count == 1,
              let first = a.runs.first, let next = b.runs.first, first.style == next.style,
              left.appearance == right.appearance, left.blendMode == .normal, right.blendMode == .normal,
              left.opacity == 1, right.opacity == 1, left.appearance.strokes.isEmpty,
              left.appearance.fill?.opacity == 1, left.appearance.fill?.paint.solidColor?.a == 1 else { return nil }
        let x = a.transform, y = b.transform
        guard x.a == y.a, x.b == y.b, x.c == y.c, x.d == y.d, abs(x.a * x.d - x.b * x.c) > 1e-12 else { return nil }
        let origin = CGPoint(x: y.tx, y: y.ty).applying(x.inverted())
        let tolerance: CGFloat = 0.015 / max(hypot(x.a, x.b), hypot(x.c, x.d), 1)
        guard abs(origin.y) <= tolerance, origin.x > 0 else { return nil }
        let count = first.text.utf16.count, nextCount = next.text.utf16.count
        guard count + nextCount <= 512 else { return nil }
        let original = TextLayout.cached(for: a).outlines + TextLayout.cached(for: b).outlines
        for separator in ["", " "] {
            var merged = a
            merged.runs[0].text += separator + next.text
            guard matches(TextLayout.cached(for: merged).outlines, original) else { continue }
            var node = left
            node.content = .text(merged)
            return node
        }
        return nil
    }

    // Carets can sit between overlapping glyphs in a kerned pair. Compare the painted
    // outlines, so legitimate kerned joins pass and displaced or reshaped glyphs stay separate.
    private static func matches(_ a: VectorPath, _ b: VectorPath) -> Bool {
        guard a.subpaths.count == b.subpaths.count else { return false }
        func close(_ p: CGPoint, _ q: CGPoint) -> Bool { hypot(p.x - q.x, p.y - q.y) <= 0.015 }
        return zip(a.subpaths, b.subpaths).allSatisfy { x, y in
            x.isClosed == y.isClosed && x.anchors.count == y.anchors.count
                && zip(x.anchors, y.anchors).allSatisfy { p, q in
                    close(p.point, q.point) && close(p.handleIn, q.handleIn) && close(p.handleOut, q.handleOut)
                }
        }
    }
}
