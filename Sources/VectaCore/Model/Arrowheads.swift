// OWNER: lead (contract). Arrowhead geometry shared by both renderers, the exporters and Outline Stroke.
import CoreGraphics
import Foundation

/// Arrowhead outlines for the ends of open subpaths.
public enum Arrowheads {
    /// Closed paths (document space) for the start and end arrowheads of every open subpath.
    public static func paths(for path: VectorPath, stroke: Stroke) -> [VectorPath] {
        guard stroke.startArrow != .none || stroke.endArrow != .none else { return [] }
        var out: [VectorPath] = []
        for sub in path.subpaths where !sub.isClosed && sub.anchors.count >= 2 {
            let first = sub.segment(at: 0), last = sub.segment(at: sub.segmentCount - 1)
            if stroke.startArrow != .none {
                let d = first.tangent(at: 0.001)
                if let p = head(stroke.startArrow, tip: first.p0, direction: CGVector(dx: -d.dx, dy: -d.dy), stroke: stroke) { out.append(p) }
            }
            if stroke.endArrow != .none {
                if let p = head(stroke.endArrow, tip: last.p3, direction: last.tangent(at: 0.999), stroke: stroke) { out.append(p) }
            }
        }
        return out
    }

    static func head(_ kind: Arrowhead, tip: CGPoint, direction: CGVector, stroke: Stroke) -> VectorPath? {
        let length = hypot(direction.dx, direction.dy)
        guard length > 0 else { return nil }
        let size = max(stroke.width, 0.25) * 4 * stroke.arrowScale
        // Unit shapes point along +x with the tip at the origin and extend back to x = -1.
        let unit: VectorPath
        switch kind {
        case .none: return nil
        case .triangle: unit = .polygon([CGPoint(x: 0.35, y: 0), CGPoint(x: -1, y: -0.55), CGPoint(x: -1, y: 0.55)])
        case .stealth: unit = .polygon([CGPoint(x: 0.35, y: 0), CGPoint(x: -1, y: -0.55), CGPoint(x: -0.6, y: 0), CGPoint(x: -1, y: 0.55)])
        case .openTriangle:
            unit = VectorPath.polygon([CGPoint(x: -1, y: -0.6), CGPoint(x: 0, y: 0), CGPoint(x: -1, y: 0.6)], closed: false)
                .stroked(StrokeGeometry(width: 0.25, cap: .round, join: .miter))
        case .circle: unit = .ellipse(in: CGRect(x: -0.5, y: -0.5, width: 1, height: 1))
        case .square: unit = .rect(CGRect(x: -0.5, y: -0.5, width: 1, height: 1))
        case .bar: unit = .rect(CGRect(x: -0.125, y: -0.6, width: 0.25, height: 1.2))
        }
        let angle = atan2(direction.dy, direction.dx)
        return unit.applying(CGAffineTransform(translationX: tip.x, y: tip.y).rotated(by: angle).scaledBy(x: size, y: size))
    }
}
