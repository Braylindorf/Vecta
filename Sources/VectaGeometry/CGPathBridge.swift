// OWNER: lead (contract). Conversion between VectorPath and CGPath, for CoreGraphics, CoreText and PDF.
import CoreGraphics
import Foundation

public extension VectorPath {
    /// The path as a CGPath. Straight segments become lines, the rest cubic curves.
    var cgPath: CGPath {
        let out = CGMutablePath()
        for sub in subpaths where !sub.anchors.isEmpty {
            out.move(to: sub.anchors[0].point)
            for i in 0..<sub.segmentCount {
                let s = sub.segment(at: i)
                if s.isLine { out.addLine(to: s.p3) } else { out.addCurve(to: s.p3, control1: s.c1, control2: s.c2) }
            }
            if sub.isClosed { out.closeSubpath() }
        }
        return out
    }

    /// Builds a path from any CGPath. Quadratic curves are raised to cubics.
    init(cgPath: CGPath) {
        var subpaths: [Subpath] = []
        var current: Subpath?
        var start = CGPoint.zero
        func finish(closed: Bool) {
            guard var sub = current else { return }
            current = nil
            if closed, sub.anchors.count > 1, let last = sub.anchors.last, let first = sub.anchors.first,
               abs(last.point.x - first.point.x) < 1e-9, abs(last.point.y - first.point.y) < 1e-9 {
                // The closing element returned to the start: fold the duplicate anchor into the first one.
                sub.anchors[0].handleIn = last.hasHandleIn ? last.handleIn : sub.anchors[0].point
                sub.anchors.removeLast()
            }
            sub.isClosed = closed
            if !sub.anchors.isEmpty { subpaths.append(sub) }
        }
        cgPath.applyWithBlock { element in
            let e = element.pointee
            switch e.type {
            case .moveToPoint:
                finish(closed: false)
                start = e.points[0]
                current = Subpath(anchors: [Anchor(start)], isClosed: false)
            case .addLineToPoint:
                if current == nil { current = Subpath(anchors: [Anchor(start)], isClosed: false) }
                current?.anchors.append(Anchor(e.points[0]))
            case .addQuadCurveToPoint:
                if current == nil { current = Subpath(anchors: [Anchor(start)], isClosed: false) }
                let n = current!.anchors.count - 1
                let p0 = current!.anchors[n].point, q = e.points[0], p3 = e.points[1]
                current!.anchors[n].handleOut = CGPoint(x: p0.x + (q.x - p0.x) * 2 / 3, y: p0.y + (q.y - p0.y) * 2 / 3)
                current!.anchors.append(Anchor(point: p3,
                    handleIn: CGPoint(x: p3.x + (q.x - p3.x) * 2 / 3, y: p3.y + (q.y - p3.y) * 2 / 3), handleOut: p3))
            case .addCurveToPoint:
                if current == nil { current = Subpath(anchors: [Anchor(start)], isClosed: false) }
                let n = current!.anchors.count - 1
                current!.anchors[n].handleOut = e.points[0]
                current!.anchors.append(Anchor(point: e.points[2], handleIn: e.points[1], handleOut: e.points[2]))
            case .closeSubpath:
                finish(closed: true)
            @unknown default:
                break
            }
        }
        finish(closed: false)
        self.init(subpaths: subpaths)
    }
}

public extension FillRule {
    var cgFillRule: CGPathFillRule { self == .evenOdd ? .evenOdd : .winding }
}
