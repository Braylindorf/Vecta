// Reading results out of an arrangement: labelled faces become closed contours that keep the input curves.
import CoreGraphics
import Foundation

extension BooleanEngine.Arrangement {
    typealias Vec = BooleanEngine.Vec
    typealias Curve = BooleanEngine.Curve

    /// The inputs each face is inside of, ascending, under the operands' fill rules.
    func coverage(rules: [FillRule]) -> [[Int]] {
        faceWinding.map { $0.covered(rules: rules) }
    }

    /// Labels faces by connected area: faces that share an edge (not a cutting edge) and are covered by the same
    /// inputs get one label; uncovered faces get −1. Returns the label of every face.
    func connectedLabels(coverage: [[Int]]) -> [Int] {
        var sets = BooleanEngine.UnionFind(count: faceCount)
        for (e, edge) in edges.enumerated() where !edge.isCut {
            let a = face(of: 2 * e), b = face(of: 2 * e + 1)
            if a != b, !coverage[a].isEmpty, coverage[a] == coverage[b] { sets.union(a, b) }
        }
        return (0..<faceCount).map { coverage[$0].isEmpty ? -1 : sets.find($0) }
    }

    /// The boundary of every label as closed contours: the labelled area on the left, so outer contours run
    /// counter-clockwise in a y-up frame (the direction of `VectorPath.rect` and `.ellipse`) and holes run the
    /// other way, which fills correctly with the non-zero rule. Nil when a boundary does not close, or when the
    /// contours of a label do not enclose the area of its faces (within the tolerance along their length).
    func paths(labels: [Int]) -> [Int: VectorPath]? {
        let halfCount = edges.count * 2
        func label(_ h: Int) -> Int { labels[face(of: h)] }
        func isBoundary(_ h: Int) -> Bool { label(h) >= 0 && label(h) != label(h ^ 1) }
        var visited = [Bool](repeating: false, count: halfCount)
        var contours: [Int: [(key: Int, area: Double, subpath: Subpath)]] = [:]
        var perimeter: [Int: Double] = [:]
        for start in 0..<halfCount where !visited[start] && isBoundary(start) {
            let l = label(start)
            var loop: [Int] = []
            var h = start
            repeat {
                guard !visited[h], loop.count <= halfCount else { return nil }
                visited[h] = true
                loop.append(h)
                // Turn clockwise around the vertex until the next half-edge with `l` on the left only.
                var g = clockwise(from: h ^ 1), turns = 0
                while !(label(g) == l && label(g ^ 1) != l) {
                    g = clockwise(from: g)
                    turns += 1
                    guard turns <= outgoing[origin(of: g)].count else { return nil }
                }
                h = g
            } while h != start
            if let contour = subpath(along: loop) { contours[l, default: []].append(contour) }
            perimeter[l, default: 0] += loop.reduce(0) { $0 + edges[$1 >> 1].curve.polygonLength }
        }
        // Area check: the contours of each label enclose exactly the area of its faces.
        var expected: [Int: Double] = [:]
        for f in 0..<faceCount where labels[f] >= 0 { expected[labels[f], default: 0] += faceArea[f] }
        for (l, area) in expected {
            let actual = contours[l]?.reduce(0) { $0 + $1.area } ?? 0
            let allowance = tol.snap * (perimeter[l] ?? 0) + tol.extent * tol.extent * 1e-14
            if abs(actual - area) > allowance { return nil }
        }
        return contours.mapValues { list in
            VectorPath(subpaths: list.sorted { $0.key < $1.key }.map(\.subpath))
        }
    }

    /// A run of one origin between two parameters, in the direction of travel.
    private struct Piece {
        var origin: Int
        var t0: Double, t1: Double
        var start: Int
    }

    /// The contour through `loop`, with runs of one input segment rejoined into one curve, or nil when it encloses
    /// no area. The key orders contours by the input anchors they start from.
    private func subpath(along loop: [Int]) -> (key: Int, area: Double, subpath: Subpath)? {
        var pieces: [Piece] = loop.map { h in
            let e = edges[h >> 1]
            return h & 1 == 0 ? Piece(origin: e.origin, t0: e.t0, t1: e.t1, start: e.u)
                : Piece(origin: e.origin, t0: e.t1, t1: e.t0, start: e.v)
        }
        func continues(_ a: Piece, _ b: Piece) -> Bool {
            a.origin == b.origin && a.t1 == b.t0 && (a.t1 - a.t0) * (b.t1 - b.t0) > 0
        }
        var merged: [Piece] = []
        for p in pieces {
            if let last = merged.last, continues(last, p) { merged[merged.count - 1].t1 = p.t1 } else { merged.append(p) }
        }
        if merged.count > 1, let last = merged.last, continues(last, merged[0]) {
            merged[0] = Piece(origin: last.origin, t0: last.t0, t1: merged[0].t1, start: last.start)
            merged.removeLast()
        }
        straightenJunctions(&merged)
        if merged.count == 1 {
            // A single closed run: split it so the contour has two anchors.
            let p = merged[0], mid = (p.t0 + p.t1) / 2
            let midVertex = vertices.count
            let point = origins[p.origin].curve.point(at: mid)
            pieces = [Piece(origin: p.origin, t0: p.t0, t1: mid, start: p.start),
                      Piece(origin: p.origin, t0: mid, t1: p.t1, start: midVertex)]
            return contour(pieces, extraPoint: point)
        }
        return contour(merged, extraPoint: nil)
    }

    /// Joins straight pieces that continue in a line through a vertex where other edges meet (two rectangles
    /// sharing a side unite into a four-anchor rectangle). Vertices that only this contour passes keep their
    /// anchors, so collinear anchors the user placed survive.
    private func straightenJunctions(_ pieces: inout [Piece]) {
        guard pieces.count > 2 else { return }
        func isStraight(_ p: Piece) -> Bool { p.origin < 0 || origins[p.origin].curve.isLine }
        /// Whether straight pieces from `a` through junction `b` to `c` form one line.
        func joins(_ first: Piece, _ second: Piece, end: Int) -> Bool {
            guard isStraight(first), isStraight(second), outgoing[second.start].count > 2 else { return false }
            let a = vertices[first.start], b = vertices[second.start], c = vertices[end]
            let chord = c - a, len = BooleanEngine.length(chord)
            return len > 0 && BooleanEngine.dot(b - a, chord) > 0 && BooleanEngine.dot(c - b, chord) > 0
                && abs(BooleanEngine.cross(chord, b - a)) / len <= tol.snap
        }
        var out: [Piece] = []
        out.reserveCapacity(pieces.count)
        for (i, p) in pieces.enumerated() {
            out.append(p)
            let end = pieces[(i + 1) % pieces.count].start
            while out.count >= 2, joins(out[out.count - 2], out[out.count - 1], end: end) {
                out.removeLast()
                out[out.count - 1] = Piece(origin: -1, t0: 0, t1: 1, start: out[out.count - 1].start)
            }
        }
        // Joins across the start of the loop.
        while out.count > 2 {
            if joins(out[out.count - 1], out[0], end: out[1].start) {
                out[out.count - 1] = Piece(origin: -1, t0: 0, t1: 1, start: out[out.count - 1].start)
                out.removeFirst()
            } else if joins(out[out.count - 2], out[out.count - 1], end: out[0].start) {
                out.removeLast()
                out[out.count - 1] = Piece(origin: -1, t0: 0, t1: 1, start: out[out.count - 1].start)
            } else {
                break
            }
        }
        pieces = out
    }

    private func contour(_ pieces: [Piece], extraPoint: Vec?) -> (key: Int, area: Double, subpath: Subpath)? {
        func position(_ v: Int) -> Vec { v < vertices.count ? vertices[v] : extraPoint ?? .zero }
        let n = pieces.count
        guard n >= 2 else { return nil }
        let curves = pieces.indices.map { i -> Curve in
            let a = position(pieces[i].start), b = position(pieces[(i + 1) % n].start)
            if pieces[i].origin < 0 { return Curve(line: a, b) }
            return snapped(origins[pieces[i].origin].curve.sub(pieces[i].t0, pieces[i].t1), a, b)
        }
        // Drop slivers thinner on average than the tolerance: area below half the perimeter times it.
        let area = curves.reduce(0) { $0 + $1.areaTerm }, perimeter = curves.reduce(0) { $0 + $1.polygonLength }
        guard abs(area) > tol.snap * perimeter / 2 else { return nil }
        // Start where the input started, when the contour passes an input anchor.
        var first = 0, key = Int.max
        for (i, p) in pieces.enumerated() where p.start < vertices.count && vertexOrder[p.start] < key {
            key = vertexOrder[p.start]; first = i
        }
        var anchors: [Anchor] = []
        anchors.reserveCapacity(n)
        for k in 0..<n {
            let i = (first + k) % n, previous = curves[(i - 1 + n) % n], current = curves[i]
            let point = position(pieces[i].start)
            let handleIn = previous.isLine ? point : previous.p2
            let handleOut = current.isLine ? point : current.p1
            anchors.append(anchor(at: pieces[i].start, point: point, handleIn: handleIn, handleOut: handleOut))
        }
        return (key, area, Subpath(anchors: anchors, isClosed: true))
    }

    /// The output anchor at vertex `v`: the input anchor itself when its handles are unchanged (in either
    /// direction of travel), otherwise a new anchor that is smooth where its handles are collinear.
    private func anchor(at v: Int, point: Vec, handleIn: Vec, handleOut: Vec) -> Anchor {
        let p = CGPoint(x: point.x, y: point.y)
        let hIn = CGPoint(x: handleIn.x, y: handleIn.y), hOut = CGPoint(x: handleOut.x, y: handleOut.y)
        if v < vertices.count, let original = vertexAnchor[v], original.point == p {
            if original.handleIn == hIn && original.handleOut == hOut { return original }
            if original.handleIn == hOut && original.handleOut == hIn {
                return Anchor(point: p, handleIn: hIn, handleOut: hOut, kind: original.kind)
            }
        }
        let a = handleIn - point, b = handleOut - point
        let la = BooleanEngine.length(a), lb = BooleanEngine.length(b)
        let smooth = la > tol.snap && lb > tol.snap && BooleanEngine.dot(a, b) < 0
            && abs(BooleanEngine.cross(a, b)) <= 1e-9 * la * lb
        return Anchor(point: p, handleIn: hIn, handleOut: hOut, kind: smooth ? .smooth : .corner)
    }
}
