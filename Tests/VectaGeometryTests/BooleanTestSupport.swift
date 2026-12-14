import CoreGraphics
import Foundation
@testable import VectaGeometry

/// Deterministic random numbers (SplitMix64) for the seeded corpus.
struct BooleanRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
    mutating func range(_ lo: Double, _ hi: Double) -> Double { lo + (hi - lo) * unit() }
    mutating func int(_ n: Int) -> Int { Int(next() % UInt64(n)) }
}

enum BooleanFixtures {
    /// A random simple-or-not polygon around `center`: vertices at random radii and sorted or shuffled angles.
    static func polygon(_ r: inout BooleanRandom, center: CGPoint, radius: Double, count: Int,
                        selfIntersecting: Bool) -> VectorPath {
        var angles = (0..<count).map { _ in r.range(0, 2 * .pi) }
        if !selfIntersecting { angles.sort() }
        return .polygon(angles.map { a in
            let rr = radius * r.range(0.35, 1)
            return CGPoint(x: center.x + cos(a) * rr, y: center.y + sin(a) * rr)
        })
    }

    /// A smooth closed blob of cubic segments with random radii and smooth anchors.
    static func blob(_ r: inout BooleanRandom, center: CGPoint, radius: Double, count: Int) -> VectorPath {
        var anchors: [Anchor] = []
        for i in 0..<count {
            let a = 2 * Double.pi * Double(i) / Double(count) + r.range(-0.2, 0.2)
            let rr = radius * r.range(0.5, 1)
            let p = CGPoint(x: center.x + cos(a) * rr, y: center.y + sin(a) * rr)
            let tangent = CGVector(dx: -sin(a), dy: cos(a))
            let h = rr * r.range(0.15, 0.6)
            anchors.append(Anchor(point: p, handleIn: CGPoint(x: p.x - tangent.dx * h, y: p.y - tangent.dy * h),
                                  handleOut: CGPoint(x: p.x + tangent.dx * h, y: p.y + tangent.dy * h), kind: .smooth))
        }
        return VectorPath(Subpath(anchors: anchors, isClosed: true))
    }

    /// A shape with holes: an outer contour and smaller inner contours, inner ones optionally reversed.
    static func compound(_ r: inout BooleanRandom, center: CGPoint, radius: Double) -> VectorPath {
        var path = blob(&r, center: center, radius: radius, count: 5)
        for _ in 0..<(1 + r.int(2)) {
            let c = CGPoint(x: center.x + r.range(-0.3, 0.3) * radius, y: center.y + r.range(-0.3, 0.3) * radius)
            var hole = r.int(2) == 0
                ? VectorPath.ellipse(in: CGRect(x: c.x - radius * 0.15, y: c.y - radius * 0.1,
                                               width: radius * 0.3, height: radius * 0.2))
                : polygon(&r, center: c, radius: radius * 0.2, count: 5, selfIntersecting: false)
            if r.int(2) == 0 { hole = hole.reversed() }
            path = path + hole
        }
        return path
    }

    /// Any random shape.
    static func shape(_ r: inout BooleanRandom, center: CGPoint, radius: Double) -> VectorPath {
        switch r.int(6) {
        case 0: polygon(&r, center: center, radius: radius, count: 3 + r.int(8), selfIntersecting: false)
        case 1: polygon(&r, center: center, radius: radius, count: 4 + r.int(6), selfIntersecting: true)
        case 2: blob(&r, center: center, radius: radius, count: 3 + r.int(5))
        case 3: compound(&r, center: center, radius: radius)
        case 4: .ellipse(in: CGRect(x: center.x - radius, y: center.y - radius * 0.7, width: radius * 2,
                                    height: radius * 1.4))
        default: .roundedRect(CGRect(x: center.x - radius, y: center.y - radius * 0.6, width: radius * 2,
                                     height: radius * 1.2), radius: radius * 0.3)
        }
    }

    static func circle(_ x: Double, _ y: Double, _ r: Double) -> VectorPath {
        .ellipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
    }

    static func rect(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> VectorPath {
        .rect(CGRect(x: x, y: y, width: w, height: h))
    }
}

enum BooleanOracle {
    /// CoreGraphics' answer for a boolean of two paths.
    static func combine(_ a: VectorPath, _ ruleA: FillRule, _ b: VectorPath, _ ruleB: FillRule,
                        _ op: BooleanOperation) -> CGPath {
        let x = a.cgPath.normalized(using: ruleA.cgFillRule), y = b.cgPath.normalized(using: ruleB.cgFillRule)
        return switch op {
        case .union: x.union(y)
        case .intersection: x.intersection(y)
        case .difference: x.subtracting(y)
        case .exclusion: x.symmetricDifference(y)
        }
    }

    /// Antialiased coverage of `path` in `box`, `size` × `size` pixels, 0…255 per pixel.
    static func raster(_ path: CGPath, rule: CGPathFillRule = .winding, in box: CGRect, size: Int = 128) -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: size * size)
        pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: size, height: size, bitsPerComponent: 8,
                                          bytesPerRow: size, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            context.scaleBy(x: CGFloat(size) / box.width, y: CGFloat(size) / box.height)
            context.translateBy(x: -box.minX, y: -box.minY)
            context.setFillColor(gray: 1, alpha: 1)
            context.addPath(path)
            context.fillPath(using: rule)
        }
        return pixels
    }

    /// Area of the symmetric difference of two coverages, as a fraction of the larger coverage (or of the box
    /// when both are nearly empty).
    static func difference(_ a: CGPath, _ b: CGPath, in box: CGRect, size: Int = 128) -> Double {
        let ra = raster(a, in: box, size: size), rb = raster(b, in: box, size: size)
        var diff = 0, sa = 0, sb = 0
        for i in ra.indices {
            diff += abs(Int(ra[i]) - Int(rb[i])); sa += Int(ra[i]); sb += Int(rb[i])
        }
        return Double(diff) / Double(max(sa, sb, 255 * size * size / 100))
    }

    static func bounds(_ paths: [VectorPath]) -> CGRect {
        var box = CGRect.null
        for p in paths where !p.isEmpty { box = box.union(p.controlBounds) }
        return box.insetBy(dx: -box.width * 0.02 - 1e-9, dy: -box.height * 0.02 - 1e-9)
    }

    /// Exact signed area of a path (positive for counter-clockwise outer contours in a y-up frame).
    static func area(_ path: VectorPath) -> Double {
        path.subpaths.reduce(0) { sum, sub in
            sum + sub.segments.reduce(0) { $0 + BooleanEngine.Curve($1).areaTerm }
        }
    }

    /// Area of the filled region of a path under `rule`, measured with CoreGraphics normalisation.
    static func filledArea(_ path: VectorPath, rule: FillRule = .nonZero) -> Double {
        abs(area(VectorPath(cgPath: path.cgPath.normalized(using: rule.cgFillRule))))
    }

    /// Whether every contour is closed and every coordinate finite.
    static func isWellFormed(_ path: VectorPath) -> Bool {
        path.subpaths.allSatisfy { sub in
            sub.isClosed && sub.anchors.count >= 2 && sub.anchors.allSatisfy {
                $0.point.x.isFinite && $0.point.y.isFinite && $0.handleIn.x.isFinite && $0.handleOut.y.isFinite
            }
        }
    }
}

/// Corpus sizing. A routine `swift test` runs a quarter of each seeded corpus so the suite stays quick;
/// `VECTA_FULL_CORPUS=1 swift test --filter VectaGeometryTests` runs all of it (do this after any change to
/// the boolean engine).
enum BooleanCorpus {
    static let isFull = ProcessInfo.processInfo.environment["VECTA_FULL_CORPUS"] == "1"
    static func size(_ full: Int) -> Int { isFull ? full : max(1, full / 4) }
}
