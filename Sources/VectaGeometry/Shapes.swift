// OWNER: lead (contract). Shape constructors used by tools, importers and tests.
import CoreGraphics
import Foundation

/// Circle approximation constant: handle length for a quarter arc of radius 1.
public let kappa: CGFloat = 0.5522847498307936

public extension VectorPath {
    static func line(from a: CGPoint, to b: CGPoint) -> VectorPath {
        VectorPath(Subpath(anchors: [Anchor(a), Anchor(b)], isClosed: false))
    }

    static func polygon(_ points: [CGPoint], closed: Bool = true) -> VectorPath {
        VectorPath(Subpath(anchors: points.map { Anchor($0) }, isClosed: closed))
    }

    static func rect(_ r: CGRect) -> VectorPath {
        polygon([CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
                 CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)])
    }

    /// A rectangle with circular corners. Radii are clamped to half the shorter side.
    /// Order: top-left, top-right, bottom-right, bottom-left (y down).
    static func roundedRect(_ r: CGRect, radii: [CGFloat]) -> VectorPath {
        let limit = min(r.width, r.height) / 2
        let rr = (0..<4).map { i in max(0, min(i < radii.count ? radii[i] : (radii.last ?? 0), limit)) }
        if rr.allSatisfy({ $0 == 0 }) { return rect(r) }
        var anchors: [Anchor] = []
        // Each corner contributes two anchors: where the arc starts and where it ends, going clockwise on screen.
        func corner(_ corner: CGPoint, _ radius: CGFloat, _ inDir: CGVector, _ outDir: CGVector) {
            if radius == 0 { anchors.append(Anchor(corner)); return }
            let start = CGPoint(x: corner.x - inDir.dx * radius, y: corner.y - inDir.dy * radius)
            let end = CGPoint(x: corner.x + outDir.dx * radius, y: corner.y + outDir.dy * radius)
            let k = radius * (1 - kappa)
            anchors.append(Anchor(point: start, handleIn: start,
                                  handleOut: CGPoint(x: corner.x - inDir.dx * k, y: corner.y - inDir.dy * k)))
            anchors.append(Anchor(point: end,
                                  handleIn: CGPoint(x: corner.x + outDir.dx * k, y: corner.y + outDir.dy * k),
                                  handleOut: end))
        }
        corner(CGPoint(x: r.minX, y: r.minY), rr[0], CGVector(dx: 0, dy: -1), CGVector(dx: 1, dy: 0))
        corner(CGPoint(x: r.maxX, y: r.minY), rr[1], CGVector(dx: 1, dy: 0), CGVector(dx: 0, dy: 1))
        corner(CGPoint(x: r.maxX, y: r.maxY), rr[2], CGVector(dx: 0, dy: 1), CGVector(dx: -1, dy: 0))
        corner(CGPoint(x: r.minX, y: r.maxY), rr[3], CGVector(dx: -1, dy: 0), CGVector(dx: 0, dy: -1))
        return VectorPath(Subpath(anchors: anchors, isClosed: true))
    }

    static func roundedRect(_ r: CGRect, radius: CGFloat) -> VectorPath {
        roundedRect(r, radii: [radius, radius, radius, radius])
    }

    /// An ellipse made of four smooth anchors (top, right, bottom, left).
    static func ellipse(in r: CGRect) -> VectorPath {
        let cx = r.midX, cy = r.midY, rx = r.width / 2, ry = r.height / 2
        let kx = rx * kappa, ky = ry * kappa
        let top = Anchor(point: CGPoint(x: cx, y: r.minY), handleIn: CGPoint(x: cx - kx, y: r.minY),
                         handleOut: CGPoint(x: cx + kx, y: r.minY), kind: .smooth)
        let right = Anchor(point: CGPoint(x: r.maxX, y: cy), handleIn: CGPoint(x: r.maxX, y: cy - ky),
                           handleOut: CGPoint(x: r.maxX, y: cy + ky), kind: .smooth)
        let bottom = Anchor(point: CGPoint(x: cx, y: r.maxY), handleIn: CGPoint(x: cx + kx, y: r.maxY),
                            handleOut: CGPoint(x: cx - kx, y: r.maxY), kind: .smooth)
        let left = Anchor(point: CGPoint(x: r.minX, y: cy), handleIn: CGPoint(x: r.minX, y: cy + ky),
                          handleOut: CGPoint(x: r.minX, y: cy - ky), kind: .smooth)
        return VectorPath(Subpath(anchors: [top, right, bottom, left], isClosed: true))
    }

    /// A regular polygon. `rotation` 0 puts the first vertex straight up.
    static func regularPolygon(center: CGPoint, radius: CGFloat, sides: Int, rotation: CGFloat = 0) -> VectorPath {
        let n = max(sides, 3)
        return polygon((0..<n).map { i in
            let a = rotation - .pi / 2 + 2 * .pi * CGFloat(i) / CGFloat(n)
            return CGPoint(x: center.x + cos(a) * radius, y: center.y + sin(a) * radius)
        })
    }

    /// A star with `points` tips alternating between the outer and inner radius.
    static func star(center: CGPoint, outerRadius: CGFloat, innerRadius: CGFloat, points: Int,
                     rotation: CGFloat = 0) -> VectorPath {
        let n = max(points, 3)
        return polygon((0..<(n * 2)).map { i in
            let a = rotation - .pi / 2 + .pi * CGFloat(i) / CGFloat(n)
            let r = i.isMultiple(of: 2) ? outerRadius : innerRadius
            return CGPoint(x: center.x + cos(a) * r, y: center.y + sin(a) * r)
        })
    }
}
