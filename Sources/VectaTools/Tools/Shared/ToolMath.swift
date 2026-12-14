// Small geometric helpers shared by the tools. Kept in a namespace so they never collide with extensions other
// modules add to CoreGraphics types.
import VectaCore

enum ToolMath {
    /// View points the pointer must travel before a press becomes a drag.
    static let dragThreshold = 3.0
    /// Pick radius for objects and outlines, in view points.
    static let hitRadius = 3.0
    /// Pick radius for anchors and handles, in view points.
    static let handleRadius = 5.0

    static func distance(_ a: CGPoint, _ b: CGPoint) -> Double { Double(hypot(a.x - b.x, a.y - b.y)) }

    /// Whether the pointer has moved far enough (in view space) to count as a drag.
    static func isDrag(from start: CGPoint, to now: CGPoint) -> Bool { distance(start, now) > dragThreshold }

    static func angle(of v: CGPoint) -> Double { Double(atan2(v.y, v.x)) }

    /// `angle` rounded to the nearest multiple of `stepDegrees`.
    static func snapAngle(_ angle: Double, stepDegrees: Double) -> Double {
        let step = (stepDegrees > 0 ? stepDegrees : 45) * .pi / 180
        return (angle / step).rounded() * step
    }

    /// The Shift-constrained step from the options (Illustrator's 45 degrees by default).
    static func constrainStep(_ options: ToolOptions) -> Double { options.constrainAngle > 0 ? options.constrainAngle : 45 }

    /// `p` moved onto the nearest ray from `origin` at a multiple of `stepDegrees`, keeping its projected length.
    static func constrain(_ p: CGPoint, from origin: CGPoint, stepDegrees: Double) -> CGPoint {
        let v = p - origin
        guard v.x != 0 || v.y != 0 else { return p }
        let a = snapAngle(angle(of: v), stepDegrees: stepDegrees)
        let dir = CGPoint(x: cos(a), y: sin(a))
        let length = v.x * dir.x + v.y * dir.y
        return origin + dir * length
    }

    /// The point mirrored through `center`.
    static func mirror(_ p: CGPoint, through center: CGPoint) -> CGPoint { CGPoint(x: 2 * center.x - p.x, y: 2 * center.y - p.y) }

    /// A point at `length` from `center`, opposite `toward`.
    static func opposite(of toward: CGPoint, around center: CGPoint, length: Double) -> CGPoint {
        let v = toward - center
        let l = Double(v.length)
        guard l > 1e-9 else { return center }
        return center - v * (length / l)
    }

    /// The reflection across the line through the origin at `angle` radians.
    static func reflection(axisAngle angle: Double) -> CGAffineTransform {
        CGAffineTransform(a: cos(2 * angle), b: sin(2 * angle), c: sin(2 * angle), d: -cos(2 * angle), tx: 0, ty: 0)
    }

    /// Rectangle from a fixed corner to a moving one, optionally square (Shift) and centred on the start (Option).
    static func dragRect(from start: CGPoint, to end: CGPoint, square: Bool, fromCenter: Bool) -> CGRect {
        var dx = end.x - start.x, dy = end.y - start.y
        if square {
            let side = max(abs(dx), abs(dy))
            dx = dx < 0 ? -side : side
            dy = dy < 0 ? -side : side
        }
        if fromCenter {
            return CGRect(x: start.x - abs(dx), y: start.y - abs(dy), width: abs(dx) * 2, height: abs(dy) * 2)
        }
        return CGRect(from: start, to: CGPoint(x: start.x + dx, y: start.y + dy))
    }

    /// Liang-Barsky: does segment a→b touch the rectangle?
    static func segment(_ a: CGPoint, _ b: CGPoint, intersects r: CGRect) -> Bool {
        var t0 = 0.0, t1 = 1.0
        let dx = Double(b.x - a.x), dy = Double(b.y - a.y)
        for (p, q) in [(-dx, Double(a.x - r.minX)), (dx, Double(r.maxX - a.x)), (-dy, Double(a.y - r.minY)), (dy, Double(r.maxY - a.y))] {
            if p == 0 { if q < 0 { return false } } else {
                let t = q / p
                if p < 0 { if t > t1 { return false }; t0 = max(t0, t) } else { if t < t0 { return false }; t1 = min(t1, t) }
            }
        }
        return true
    }

    /// Whether a node's outline or filled interior touches `rect` (marquee selection).
    static func node(_ node: Node, touches rect: CGRect) -> Bool {
        switch node.content {
        case .image, .text: return true
        case .group(let g):
            return g.children.contains { $0.isVisible && Self.node($0, touches: rect) }
        case .path(let p):
            for line in p.path.flattened(tolerance: 0.5) {
                let pts = line.points
                guard !pts.isEmpty else { continue }
                if pts.contains(where: rect.contains) { return true }
                let count = line.isClosed ? pts.count : pts.count - 1
                for i in 0..<max(count, 0) where segment(pts[i], pts[(i + 1) % pts.count], intersects: rect) { return true }
            }
            return node.appearance.fills.contains { $0.isVisible } && p.path.contains(rect.center, rule: p.fillRule)
        }
    }

    /// Format a length in the document's units ("120 pt", "1.25 in").
    static func format(_ points: Double, _ units: MeasurementUnit) -> String {
        let value = points / units.pointsPerUnit
        let digits = units == .points || units == .pixels ? (abs(value - value.rounded()) < 0.005 ? 0 : 2) : 2
        var text = String(format: "%.\(digits)f", value)
        if text.hasPrefix("-"), Double(text) == 0 { text.removeFirst() }
        return text + " " + units.abbreviation
    }

    static func sizeLabel(_ size: CGSize, _ units: MeasurementUnit) -> String {
        "W: \(format(abs(size.width), units))  H: \(format(abs(size.height), units))"
    }

    static func offsetLabel(_ delta: CGPoint, _ units: MeasurementUnit) -> String {
        "dX: \(format(delta.x, units))  dY: \(format(delta.y, units))"
    }

    static func degreesLabel(_ radians: Double) -> String {
        var degrees = radians * 180 / .pi
        if abs(degrees) < 0.05 { degrees = 0 }
        return String(format: "%.1f°", degrees)
    }
}
