// OWNER: lead (contract). The geometry engine's public surface. Signatures are fixed; the bodies behind them
// belong to the geometry engine and may be replaced freely as long as the documented behaviour holds.
import CoreGraphics
import Foundation

public enum LineCap: String, Sendable, Codable, CaseIterable { case butt, round, square }
public enum LineJoin: String, Sendable, Codable, CaseIterable { case miter, round, bevel }

/// The geometric part of a stroke: everything needed to turn a centre line into an outline.
public struct StrokeGeometry: Sendable, Equatable {
    public var width: Double
    public var cap: LineCap
    public var join: LineJoin
    public var miterLimit: Double
    /// Alternating dash and gap lengths; empty means solid.
    public var dashes: [Double]
    public var dashPhase: Double
    /// Optional variable-width profile: width multipliers along the normalised path length (0…1), sorted by
    /// position. Empty means a constant width.
    public var widthProfile: [WidthStop]

    public init(width: Double, cap: LineCap = .butt, join: LineJoin = .miter, miterLimit: Double = 10,
                dashes: [Double] = [], dashPhase: Double = 0, widthProfile: [WidthStop] = []) {
        self.width = width; self.cap = cap; self.join = join; self.miterLimit = miterLimit
        self.dashes = dashes; self.dashPhase = dashPhase; self.widthProfile = widthProfile
    }
}

/// One stop of a variable-width stroke profile.
public struct WidthStop: Sendable, Equatable, Codable {
    /// Position along the path, 0…1 of its length.
    public var position: Double
    /// Width multiplier on the left and right of the travel direction (1 = the stroke's nominal half width).
    public var left: Double
    public var right: Double
    public init(position: Double, left: Double, right: Double) {
        self.position = position; self.left = left; self.right = right
    }
}

public enum BooleanOperation: String, Sendable, Codable, CaseIterable {
    /// Everything inside either path.
    case union
    /// Only where both overlap.
    case intersection
    /// The first path minus the second.
    case difference
    /// Everything inside exactly one of them.
    case exclusion
}

// MARK: - Bounds, flattening, containment

public extension VectorPath {
    /// The tight bounding box of the curves (not of the control points). `.null` for an empty path.
    var bounds: CGRect {
        isEmpty ? .null : CurveEngine.bounds(of: self)
    }

    /// Bounding box of every anchor and handle. Cheaper than `bounds` and always contains it.
    var controlBounds: CGRect {
        var minX = CGFloat.infinity, minY = CGFloat.infinity, maxX = -CGFloat.infinity, maxY = -CGFloat.infinity
        for sub in subpaths {
            for a in sub.anchors {
                for p in [a.point, a.handleIn, a.handleOut] {
                    minX = min(minX, p.x); minY = min(minY, p.y); maxX = max(maxX, p.x); maxY = max(maxY, p.y)
                }
            }
        }
        return minX > maxX ? .null : CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// Approximates every curve with line segments that stay within `tolerance` of it.
    /// One polyline per subpath, in order. A closed polyline does not repeat its first point.
    func flattened(tolerance: Double) -> [Polyline] {
        CurveEngine.flatten(self, tolerance: tolerance)
    }

    /// Whether `point` is inside the filled path. Open subpaths are treated as closed.
    func contains(_ point: CGPoint, rule: FillRule = .nonZero) -> Bool {
        CurveEngine.contains(point, in: self, rule: rule)
    }

    /// The closest location on the path's outline to `point`, or nil for an empty path.
    func nearestLocation(to point: CGPoint) -> PathLocation? {
        CurveEngine.nearestLocation(on: self, to: point)
    }

    /// Total arc length of every subpath.
    var length: Double {
        var total = 0.0
        for sub in subpaths where sub.hasFiniteGeometry {
            for i in 0..<sub.segmentCount { total += sub.segment(at: i).length }
        }
        return total
    }
}

// MARK: - Segment math

public extension CubicSegment {
    /// Evaluates the segment. Straight segments use a parameter linear in distance.
    func point(at t: Double) -> CGPoint {
        if t == 0 { return p0 }
        if t == 1 { return p3 }
        let a = p0.curveVector
        if isLine { return (a + t * (p3.curveVector - a)).curvePoint }
        let u = 1 - t
        return (a + (3 * u * u * t) * (c1.curveVector - a) + (3 * u * t * t) * (c2.curveVector - a)
                + (t * t * t) * (p3.curveVector - a)).curvePoint
    }

    /// First derivative (not normalised).
    func tangent(at t: Double) -> CGVector {
        let v = velocity(t)
        return CGVector(dx: v.x, dy: v.y)
    }

    /// Splits at `t` with de Casteljau.
    func split(at t: Double) -> (CubicSegment, CubicSegment) {
        func mix(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t) }
        if isLine {
            let m = mix(p0, p3)
            return (CubicSegment(p0: p0, c1: p0, c2: m, p3: m), CubicSegment(p0: m, c1: m, c2: p3, p3: p3))
        }
        let ab = mix(p0, c1), bc = mix(c1, c2), cd = mix(c2, p3)
        let abc = mix(ab, bc), bcd = mix(bc, cd), m = mix(abc, bcd)
        return (CubicSegment(p0: p0, c1: ab, c2: abc, p3: m), CubicSegment(p0: m, c1: bcd, c2: cd, p3: p3))
    }

    /// Closest point on the segment: parameter, point and distance.
    func nearest(to q: CGPoint) -> (t: Double, point: CGPoint, distance: Double) {
        CurveEngine.nearest(on: self, to: q)
    }
}

// MARK: - Editing

public extension VectorPath {
    /// Inserts an anchor at `location` without changing the path's shape. Returns the new anchor's index.
    @discardableResult
    mutating func insertAnchor(at location: PathLocation) -> AnchorIndex {
        guard subpaths.indices.contains(location.subpath), location.t.isFinite,
              (0..<subpaths[location.subpath].segmentCount).contains(location.segment) else {
            return AnchorIndex(subpath: location.subpath, anchor: location.segment)
        }
        var sub = subpaths[location.subpath]
        let i = location.segment, j = (i + 1) % sub.anchors.count
        let segment = sub.segment(at: i)
        guard segment.isFiniteCurve else { return AnchorIndex(subpath: location.subpath, anchor: i) }
        let (a, b) = segment.split(at: min(1, max(0, location.t)))
        sub.anchors[i].handleOut = a.c1
        sub.anchors[j].handleIn = b.c2
        let new = Anchor(point: a.p3, handleIn: a.c2, handleOut: b.c1, kind: segment.isLine ? .corner : .smooth)
        sub.anchors.insert(new, at: i + 1)
        subpaths[location.subpath] = sub
        return AnchorIndex(subpath: location.subpath, anchor: i + 1)
    }

    /// Cuts the path at `location`. A closed subpath opens there; an open one splits in two.
    mutating func cut(at location: PathLocation) {
        guard subpaths.indices.contains(location.subpath), location.t.isFinite,
              (0..<subpaths[location.subpath].segmentCount).contains(location.segment),
              subpaths[location.subpath].hasFiniteGeometry else { return }
        let original = subpaths[location.subpath]
        let k: Int
        if location.t <= 0 {
            k = location.segment
        } else if location.t >= 1 {
            k = (location.segment + 1) % original.anchors.count
        } else {
            k = insertAnchor(at: location).anchor
        }
        let sub = subpaths[location.subpath]
        if !sub.isClosed, k == 0 || k == sub.anchors.count - 1 { return }
        var before = sub.anchors[k], after = sub.anchors[k]
        before.handleOut = before.point; before.kind = .corner
        after.handleIn = after.point; after.kind = .corner
        if sub.isClosed {
            let rotated = [after] + sub.anchors[(k + 1)...] + sub.anchors[..<k] + [before]
            subpaths[location.subpath] = Subpath(anchors: Array(rotated), isClosed: false)
        } else {
            let first = Subpath(anchors: Array(sub.anchors[..<k]) + [before], isClosed: false)
            let second = Subpath(anchors: [after] + Array(sub.anchors[(k + 1)...]), isClosed: false)
            subpaths.replaceSubrange(location.subpath...location.subpath, with: [first, second])
        }
    }

    /// Removes anchors, keeping each subpath's remaining anchors connected. Subpaths left with fewer than two
    /// anchors are dropped.
    mutating func removeAnchors(_ indices: Set<AnchorIndex>) {
        let groups = Dictionary(grouping: indices, by: \.subpath)
        for (s, group) in groups.sorted(by: { $0.key > $1.key }) where subpaths.indices.contains(s) {
            let original = subpaths[s].anchors
            let doomed = Set(group.map(\.anchor).filter { original.indices.contains($0) })
            guard !doomed.isEmpty else { continue }
            let remaining = original.enumerated().compactMap { doomed.contains($0.offset) ? nil : $0.element }
            if remaining.count < 2 {
                subpaths.remove(at: s)
            } else {
                subpaths[s].anchors = remaining
            }
        }
    }
}

// MARK: - Stroking, booleans, offsetting, fitting

public extension VectorPath {
    /// The outline of this path stroked with `stroke`: closed contours to fill with the non-zero rule.
    /// Honours caps, joins, the miter limit, dashes and the variable-width profile.
    func stroked(_ stroke: StrokeGeometry) -> VectorPath {
        guard stroke.width > 0, !isEmpty else { return VectorPath() }
        return StrokeEngine.outline(of: self, stroke: stroke)
    }

    /// Combines two filled paths. The result is a set of closed contours to fill with the non-zero rule.
    /// Curves are preserved where the inputs had curves.
    func combined(with other: VectorPath, _ operation: BooleanOperation,
                  rule: FillRule = .nonZero, otherRule: FillRule = .nonZero) -> VectorPath {
        BooleanEngine.combine(self, rule, other, otherRule, operation)
    }

    /// Resolves self-intersections and overlaps so the result fills identically with the non-zero rule and has
    /// no crossing edges.
    func normalized(rule: FillRule = .nonZero) -> VectorPath {
        BooleanEngine.normalize(self, rule: rule)
    }

    /// Grows (positive) or shrinks (negative) a filled path by `distance`.
    func offset(by distance: Double, join: LineJoin = .miter, miterLimit: Double = 4) -> VectorPath {
        guard distance != 0, !isEmpty else { return self }
        return StrokeEngine.offset(self, by: distance, join: join, miterLimit: miterLimit)
    }

    /// Reduces the number of anchors while staying within `tolerance` of the original outline. Corners
    /// sharper than `cornerAngle` (radians of direction change) are kept as corners.
    func simplified(tolerance: Double, cornerAngle: Double = .pi / 3) -> VectorPath {
        FitEngine.simplify(self, tolerance: tolerance, cornerAngle: cornerAngle)
    }
}

/// Splits overlapping filled paths into the distinct regions they enclose (Shape Builder, Divide, Trim, Merge).
public struct PlanarRegion: Sendable, Equatable {
    /// The region's outline: closed, non-self-intersecting, holes included as further subpaths.
    public var path: VectorPath
    /// Indices (into the input array) of every input path that covers this region, ascending.
    public var sources: [Int]
    public init(path: VectorPath, sources: [Int]) { self.path = path; self.sources = sources }
}

public extension VectorPath {
    /// The planar subdivision of `paths`: every maximal region covered by the same set of inputs.
    /// Regions do not overlap, and together they cover exactly the union of the inputs.
    static func regions(of paths: [VectorPath], rules: [FillRule]) -> [PlanarRegion] {
        BooleanEngine.regions(of: paths, rules: rules)
    }
}

/// Fits smooth Bézier curves through sampled points (freehand drawing, simplification).
public enum PathFitter {
    /// A subpath that passes within `tolerance` of every input point, using as few anchors as it can.
    /// Direction changes sharper than `cornerAngle` become corner anchors.
    public static func fit(points: [CGPoint], isClosed: Bool = false, tolerance: Double,
                           cornerAngle: Double = .pi / 3) -> Subpath {
        // Sampled input carries jitter: measure corners and tangents over a few tolerances of arc length.
        FitEngine.fit(points: points, isClosed: isClosed, tolerance: tolerance, cornerAngle: cornerAngle,
                      window: tolerance * FitEngine.sampleWindow)
    }
}
