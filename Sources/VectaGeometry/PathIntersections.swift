import CoreGraphics

/// An intersection between two paths, with the location on each operand.
public struct PathIntersection: Sendable, Equatable {
    /// Location on the receiving path.
    public let first: PathLocation
    /// Location on the path passed to the query.
    public let second: PathLocation

    /// Creates a result from the two operand locations.
    public init(first: PathLocation, second: PathLocation) {
        self.first = first
        self.second = second
    }

    /// Intersection point on the receiving path.
    public var point: CGPoint { first.point }
}

public extension CubicSegment {
    /// Intersections with another segment, giving the parameter on each.
    /// Coincident spans contribute their endpoints.
    func intersections(with other: CubicSegment) -> [(first: Double, second: Double)] {
        CurveEngine.intersections(self, other)
    }
}

public extension VectorPath {
    /// Intersections of the drawn segments of two paths, ordered along the receiving path.
    /// A shared anchor contributes one result. Coincident spans contribute their endpoints.
    func intersections(with other: VectorPath) -> [PathIntersection] {
        var candidates: [IndexedCurve] = []
        for (si, sub) in other.subpaths.enumerated() where sub.hasFiniteGeometry {
            for i in 0..<sub.segmentCount { candidates.append(IndexedCurve(sub.segment(at: i), subpath: si, index: i)) }
        }
        let index = CurveIndex(candidates)
        var result: [PathIntersection] = []
        for (si, sub) in subpaths.enumerated() where sub.hasFiniteGeometry {
            for i in 0..<sub.segmentCount {
                let first = IndexedCurve(sub.segment(at: i), subpath: si, index: i)
                index.visit(overlapping: first.box) { second in
                    for (t, u) in first.segment.intersections(with: second.segment) {
                        let a = canonicalIntersection(first.location(at: t), on: sub)
                        let b = canonicalIntersection(second.location(at: u), on: other.subpaths[second.subpathIndex])
                        result.append(PathIntersection(first: a, second: b))
                    }
                }
            }
        }
        result.sort { order($0) < order($1) }
        var unique: [PathIntersection] = []
        for hit in result {
            if let last = unique.last, sameLocation(last.first, hit.first), sameLocation(last.second, hit.second) { continue }
            unique.append(hit)
        }
        return unique
    }
}

private func canonicalIntersection(_ hit: PathLocation, on sub: Subpath) -> PathLocation {
    if hit.t <= 2e-10 {
        return PathLocation(subpath: hit.subpath, segment: hit.segment, t: 0, point: sub.anchors[hit.segment].point)
    }
    if hit.t >= 1 - 2e-10, sub.isClosed || hit.segment + 1 < sub.segmentCount {
        let next = (hit.segment + 1) % sub.segmentCount
        return PathLocation(subpath: hit.subpath, segment: next, t: 0, point: sub.anchors[next].point)
    }
    return hit
}

private func sameLocation(_ a: PathLocation, _ b: PathLocation) -> Bool {
    a.subpath == b.subpath && a.segment == b.segment && abs(a.t - b.t) < 2e-9
}

private func order(_ hit: PathIntersection) -> (Int, Int, Double, Int, Int, Double) {
    (hit.first.subpath, hit.first.segment, hit.first.t, hit.second.subpath, hit.second.segment, hit.second.t)
}
