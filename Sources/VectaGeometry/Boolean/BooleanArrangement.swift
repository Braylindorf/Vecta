// The planar arrangement every boolean operation is read from: all inputs split at every intersection into
// one graph of vertices and curved edges, with the faces between them and each face's winding per input.
import Dispatch
import Foundation

extension BooleanEngine {
    /// One input of an arrangement.
    struct Input {
        var path: VectorPath
        /// Index of the filled operand, or nil for a cutting path that divides faces without filling them.
        /// Open subpaths of filled operands are closed with a straight line; a cutting path stays open.
        var operand: Int?
    }

    /// The inputs split into a planar graph, its faces, and the windings of every face.
    ///
    /// Building it runs in stages: input segments are split into x- and y-monotone pieces (which cannot
    /// self-intersect), every pair of pieces whose boxes meet is intersected (in parallel for large inputs),
    /// intersection points, anchors and nearby points are merged into vertices within `tol.snap`, pieces are
    /// routed through vertices they pass within `tol.snap` of, pieces become edges between vertices, and
    /// coincident edges merge into one that carries the winding change of each. Edges are then ordered around
    /// every vertex, faces are traced, faces of nested components are linked to the face that encloses them,
    /// and windings are propagated across edges from each component's outside. Any contradiction met on the
    /// way (a face reached with two different windings) is recorded in `failure`.
    final class Arrangement {
        /// A segment as it came from the input.
        struct Origin {
            var curve: Curve
            /// Filled operand index, or −1 for a cutting path.
            var operand: Int
            var startNode: Int
            var endNode: Int
        }

        /// A point that may become a vertex: an anchor, a monotone split point or one end of an intersection.
        struct Node {
            var position: Vec
            var anchor: Anchor?
            /// Input order of the anchor (input, subpath, anchor), or Int.max for points the engine made.
            var order: Int
        }

        /// A monotone piece of an origin: what intersection runs on.
        struct Item {
            var origin: Int
            var t0: Double, t1: Double
            var curve: Curve
            var box: Box
            var startNode: Int, endNode: Int
        }

        /// An edge between two vertices. `t0 < t1` locate it on its origin, which runs the same way.
        struct Edge {
            var u: Int, v: Int
            var curve: Curve
            /// Winding gained by the face on the left of `curve` over the face on its right, per operand.
            var tally: Tally
            var origin: Int
            var t0: Double, t1: Double
            var isCut: Bool
        }

        let tol: Tolerance
        private(set) var origins: [Origin] = []
        private var nodes: [Node] = []
        private var items: [Item] = []

        private(set) var vertices: [Vec] = []
        private(set) var vertexAnchor: [Anchor?] = []
        private(set) var vertexOrder: [Int] = []
        private(set) var edges: [Edge] = []
        /// Outgoing half-edges of every vertex, counter-clockwise (in a y-up frame). Half-edge 2e runs along
        /// edge e, 2e + 1 against it.
        private(set) var outgoing: [[Int]] = []
        private var slot: [Int] = []
        /// Face cycle of every half-edge (the face on its left), and the merged face each cycle belongs to.
        private(set) var cycle: [Int] = []
        private(set) var faceOfCycle: [Int] = []
        private(set) var faceCount = 0
        /// Winding of every face per operand.
        private(set) var faceWinding: [Tally] = []
        /// Signed area of every face: its outer boundary minus the components nested in it.
        private(set) var faceArea: [Double] = []
        /// Why the arrangement cannot be trusted, if it cannot.
        private(set) var failure: String?

        init(_ inputs: [Input]) {
            var curves: [Curve] = []
            for input in inputs { for sub in input.path.subpaths { curves.append(contentsOf: sub.segments.map(Curve.init)) } }
            tol = Tolerance(curves: curves)
            collect(inputs)
            makeItems()
            guard let hits = intersectItems() else {
                failure = "intersection budget exceeded"
                return
            }
            makeVertices(hits)
            routeThroughNearbyVertices()
            makeEdges()
            mergeCoincidentEdges()
            buildTopology()
        }

        // MARK: Inputs

        private func collect(_ inputs: [Input]) {
            var order = 0
            for input in inputs {
                let operand = input.operand ?? -1
                for sub in input.path.subpaths {
                    let anchors = sub.anchors
                    let n = anchors.count
                    defer { order += n }
                    guard n >= 2, anchors.allSatisfy({ isFinite($0) }) else { continue }
                    let first = nodes.count
                    for (i, a) in anchors.enumerated() {
                        nodes.append(Node(position: Vec(a.point.x, a.point.y), anchor: a, order: order + i))
                    }
                    var segments: [(Curve, Int, Int)] = (0..<sub.segmentCount).map {
                        (Curve(sub.segment(at: $0)), first + $0, first + ($0 + 1) % n)
                    }
                    if !sub.isClosed, input.operand != nil, anchors[n - 1].point != anchors[0].point {
                        segments.append((Curve(line: nodes[first + n - 1].position, nodes[first].position),
                                         first + n - 1, first))
                    }
                    for (curve, s, e) in segments where !curve.isPoint {
                        origins.append(Origin(curve: curve, operand: operand, startNode: s, endNode: e))
                    }
                }
            }
        }

        private func isFinite(_ a: Anchor) -> Bool {
            a.point.x.isFinite && a.point.y.isFinite && a.handleIn.x.isFinite && a.handleIn.y.isFinite
                && a.handleOut.x.isFinite && a.handleOut.y.isFinite
        }

        private func makeItems() {
            for (o, origin) in origins.enumerated() {
                let c = origin.curve
                var cuts: [Double] = []
                for t in (c.extrema(axis: 0) + c.extrema(axis: 1)).sorted() where t - (cuts.last ?? 0) > 1e-9 && t < 1 - 1e-9 {
                    cuts.append(t)
                }
                var start = 0.0, startNode = origin.startNode
                for end in cuts + [1] {
                    let endNode: Int
                    if end == 1 {
                        endNode = origin.endNode
                    } else {
                        endNode = nodes.count
                        nodes.append(Node(position: c.point(at: end), anchor: nil, order: .max))
                    }
                    let piece = c.sub(start, end)
                    items.append(Item(origin: o, t0: start, t1: end, curve: piece, box: piece.controlBox,
                                      startNode: startNode, endNode: endNode))
                    start = end
                    startNode = endNode
                }
            }
        }

        // MARK: Intersections

        private struct PairHits {
            var a: Int32, b: Int32
            var hits: [Hit]
            var overlap: Bool
        }

        /// Pairs of pieces whose boxes come within twice the tolerance of each other.
        private var candidatePairs: [(Int32, Int32)] = []

        /// Every intersection between pieces, or nil when a pair exceeded its work budget.
        private func intersectItems() -> [PairHits]? {
            let slack = tol.snap * 2
            let order = items.indices.sorted { items[$0].box.minX < items[$1].box.minX }
            var candidates: [(Int32, Int32)] = []
            for (k, i) in order.enumerated() {
                let bi = items[i].box
                var m = k + 1
                while m < order.count, items[order[m]].box.minX <= bi.maxX + slack {
                    let j = order[m]
                    m += 1
                    let bj = items[j].box
                    guard bi.minY <= bj.maxY + slack, bj.minY <= bi.maxY + slack else { continue }
                    let a = items[i], b = items[j]
                    if a.origin == b.origin && (a.endNode == b.startNode || b.endNode == a.startNode) { continue }
                    candidates.append((Int32(min(i, j)), Int32(max(i, j))))
                }
            }
            candidatePairs = candidates
            let curves = items.map(\.curve)
            let tol = self.tol
            let pairs = candidates
            let chunkSize = 64
            let chunkCount = (pairs.count + chunkSize - 1) / chunkSize
            var results = [[PairHits]?](repeating: [], count: chunkCount)
            let work: @Sendable (Int) -> [PairHits]? = { chunk in
                var local: [PairHits] = []
                for p in pairs[(chunk * chunkSize)..<min(pairs.count, (chunk + 1) * chunkSize)] {
                    guard let meeting = intersections(curves[Int(p.0)], curves[Int(p.1)], tol: tol) else { return nil }
                    if !meeting.hits.isEmpty {
                        local.append(PairHits(a: p.0, b: p.1, hits: meeting.hits, overlap: meeting.overlap))
                    }
                }
                return local
            }
            if chunkCount > 4 {
                results.withUnsafeMutableBufferPointer { buffer in
                    let out = SendableBuffer(buffer)
                    DispatchQueue.concurrentPerform(iterations: chunkCount) { chunk in out[chunk] = work(chunk) }
                }
            } else {
                for chunk in 0..<chunkCount { results[chunk] = work(chunk) }
            }
            var all: [PairHits] = []
            for r in results {
                guard let r else { return nil }
                all.append(contentsOf: r)
            }
            return all
        }

        // MARK: Vertices

        private func makeVertices(_ pairHits: [PairHits]) {
            var parent = UnionFind(count: nodes.count)
            var splits = [[(u: Double, node: Int)]](repeating: [], count: items.count)
            func node(_ item: Int, _ u: Double) -> Int {
                if u <= 0 { return items[item].startNode }
                if u >= 1 { return items[item].endNode }
                let n = nodes.count
                nodes.append(Node(position: items[item].curve.point(at: u), anchor: nil, order: .max))
                parent.grow(to: nodes.count)
                splits[item].append((u, n))
                return n
            }
            overlapping = Set(pairHits.filter(\.overlap).map { SIMD2($0.a, $0.b) })
            for p in pairHits {
                for h in p.hits {
                    let a = node(Int(p.a), h.s), b = node(Int(p.b), h.t)
                    parent.union(a, b)
                }
            }
            // Merge every pair of points closer than `snap`, through a hash grid of snap-sized cells.
            let cell = tol.snap
            var grid: [SIMD2<Int64>: [Int32]] = [:]
            func key(_ p: Vec) -> SIMD2<Int64> {
                let x = (p.x / cell).rounded(.down), y = (p.y / cell).rounded(.down)
                let limit = 4.0e18
                return SIMD2(Int64(max(-limit, min(limit, x))), Int64(max(-limit, min(limit, y))))
            }
            for (i, n) in nodes.enumerated() {
                let k = key(n.position)
                for dx in -1...1 {
                    for dy in -1...1 {
                        guard let bucket = grid[k &+ SIMD2(Int64(dx), Int64(dy))] else { continue }
                        for j in bucket where distance(nodes[Int(j)].position, n.position) <= cell {
                            parent.union(i, Int(j))
                        }
                    }
                }
                grid[k, default: []].append(Int32(i))
            }
            // One vertex per class; an anchor fixes the position, otherwise the mean of the class.
            var vertexOfRoot = [Int](repeating: -1, count: nodes.count)
            var sums: [Vec] = [], counts: [Int] = []
            nodeVertex = [Int](repeating: 0, count: nodes.count)
            for (i, n) in nodes.enumerated() {
                let r = parent.find(i)
                if vertexOfRoot[r] < 0 {
                    vertexOfRoot[r] = vertices.count
                    vertices.append(n.position); vertexAnchor.append(nil); vertexOrder.append(.max)
                    sums.append(.zero); counts.append(0)
                }
                let v = vertexOfRoot[r]
                nodeVertex[i] = v
                sums[v] += n.position; counts[v] += 1
                if n.anchor != nil && n.order < vertexOrder[v] {
                    vertexOrder[v] = n.order; vertexAnchor[v] = n.anchor; vertices[v] = n.position
                }
            }
            for v in vertices.indices where vertexAnchor[v] == nil { vertices[v] = sums[v] / Double(counts[v]) }
            displaced = [Bool](repeating: false, count: vertices.count)
            for (i, n) in nodes.enumerated() where distance(n.position, vertices[nodeVertex[i]]) > tol.snap * 1e-3 {
                displaced[nodeVertex[i]] = true
            }
            itemStops = items.indices.map { i in
                [(u: 0.0, v: nodeVertex[items[i].startNode])] + splits[i].map { (u: $0.u, v: nodeVertex[$0.node]) }
                    + [(u: 1.0, v: nodeVertex[items[i].endNode])]
            }
        }

        private var nodeVertex: [Int] = []
        /// Vertices that moved off a curve they were found on: merged points, overlap ends, points absorbed by
        /// an anchor. Only these can make an edge pass near a vertex without meeting it.
        private var displaced: [Bool] = []
        /// Candidate pairs found to coincide along a stretch.
        private var overlapping: Set<SIMD2<Int32>> = []
        /// The vertices along every piece, with their parameters on it.
        private var itemStops: [[(u: Double, v: Int)]] = []

        /// Routes every piece through each displaced vertex that lies within the tolerance of it but is not on
        /// it yet.
        ///
        /// Merging points into a vertex, and the ends of overlaps, move geometry by up to the tolerance. A curve
        /// that passes that close to a moved vertex could then cross the edges at it without meeting them, so it
        /// is split at the vertex instead (the "hot pixel" rule of snap rounding). Every such pair of a vertex
        /// and a piece is found through the candidate pairs, because the vertex lies on a piece whose box comes
        /// within twice the tolerance of the other. A vertex that sits exactly where its curves cross moves
        /// nothing, so it needs no routing, except onto a piece that coincides with one of those curves.
        private func routeThroughNearbyVertices() {
            let eps = tol.snap
            var members = itemStops.map { Set($0.map(\.v)) }
            var additions = [[(u: Double, v: Int)]](repeating: [], count: items.count)
            func check(_ item: Int, _ vertex: Int) {
                let c = items[item].curve, p = vertices[vertex]
                // Pieces are monotone, so the box of their ends bounds them, and a point within `eps` of one
                // lies within about `eps` of it straight across in x or in y (whichever the curve is flatter in).
                guard p.x >= min(c.p0.x, c.p3.x) - eps, p.x <= max(c.p0.x, c.p3.x) + eps,
                      p.y >= min(c.p0.y, c.p3.y) - eps, p.y <= max(c.p0.y, c.p3.y) + eps,
                      !members[item].contains(vertex) else { return }
                let across = min(BooleanEngine.gap(c, axis: 0, at: p), BooleanEngine.gap(c, axis: 1, at: p))
                guard across <= eps * 4 else { return }
                let n = c.nearest(to: p)
                guard n.distance <= eps else { return }
                members[item].insert(vertex)
                additions[item].append((n.t, vertex))
            }
            for (a, b) in candidatePairs {
                let i = Int(a), j = Int(b)
                // A piece that coincides with another carries every vertex of its partner.
                let all = overlapping.contains(SIMD2(a, b))
                for stop in itemStops[j] where all || displaced[stop.v] { check(i, stop.v) }
                for stop in itemStops[i] where all || displaced[stop.v] { check(j, stop.v) }
            }
            for i in items.indices where !additions[i].isEmpty { itemStops[i].append(contentsOf: additions[i]) }
        }

        // MARK: Edges

        private func makeEdges() {
            for (i, item) in items.enumerated() {
                let stops = itemStops[i].sorted { $0.u < $1.u }
                let origin = origins[item.origin]
                for k in 0..<(stops.count - 1) {
                    let a = stops[k], b = stops[k + 1]
                    let va = a.v, vb = b.v
                    guard va != vb else { continue }
                    let t0 = a.u <= 0 ? item.t0 : item.t0 + a.u * (item.t1 - item.t0)
                    let t1 = b.u >= 1 ? item.t1 : item.t0 + b.u * (item.t1 - item.t0)
                    let curve = snapped(origin.curve.sub(t0, t1), vertices[va], vertices[vb])
                    edges.append(Edge(u: va, v: vb, curve: curve,
                                      tally: origin.operand >= 0 ? Tally(input: origin.operand, count: 1) : Tally(),
                                      origin: item.origin, t0: t0, t1: t1, isCut: origin.operand < 0))
                }
            }
        }

        /// Moves the ends of `c` onto `a` and `b`, carrying the adjacent handles along.
        func snapped(_ c: Curve, _ a: Vec, _ b: Vec) -> Curve {
            if c.isLine { return Curve(line: a, b) }
            var out = c
            let da = a - c.p0, db = b - c.p3
            out.p0 = a; out.p1 += da; out.p2 += db; out.p3 = b
            return out
        }

        /// Merges edges that join the same vertices along the same curve (within `tol.snap`).
        private func mergeCoincidentEdges() {
            var groups: [SIMD2<Int32>: [Int]] = [:]
            for (i, e) in edges.enumerated() {
                groups[SIMD2(Int32(min(e.u, e.v)), Int32(max(e.u, e.v))), default: []].append(i)
            }
            var alive = [Bool](repeating: true, count: edges.count)
            for (_, group) in groups where group.count > 1 {
                for x in 0..<group.count where alive[group[x]] {
                    for y in (x + 1)..<group.count where alive[group[y]] {
                        let i = group[x], j = group[y]
                        guard let sameDirection = coincidence(edges[i], edges[j]) else { continue }
                        edges[i].tally = edges[i].tally.adding(edges[j].tally, times: sameDirection ? 1 : -1)
                        edges[i].isCut = edges[i].isCut && edges[j].isCut
                        alive[j] = false
                    }
                }
            }
            edges = edges.indices.filter { alive[$0] }.map { edges[$0] }
        }

        /// Whether two edges between the same vertices coincide, and if so whether they run the same way.
        private func coincidence(_ a: Edge, _ b: Edge) -> Bool? {
            if a.u != a.v && a.curve.isLine && b.curve.isLine { return a.u == b.u }
            for k in 1...3 {
                if b.curve.nearest(to: a.curve.point(at: Double(k) / 4)).distance > tol.snap { return nil }
            }
            let mid = a.curve.nearest(to: b.curve.point(at: 0.5))
            guard mid.distance <= tol.snap else { return nil }
            if a.u != a.v { return a.u == b.u }
            return dot(a.curve.derivative(at: mid.t), b.curve.derivative(at: 0.5)) > 0
        }

        // MARK: Topology

        func halfCurve(_ h: Int) -> Curve { h & 1 == 0 ? edges[h >> 1].curve : edges[h >> 1].curve.reversed }
        func origin(of h: Int) -> Int { h & 1 == 0 ? edges[h >> 1].u : edges[h >> 1].v }

        /// The face (merged across nesting) on the left of half-edge `h`.
        func face(of h: Int) -> Int { faceOfCycle[cycle[h]] }

        /// The next outgoing half-edge clockwise from `h` around its origin vertex.
        func clockwise(from h: Int) -> Int {
            let list = outgoing[origin(of: h)]
            return list[(slot[h] - 1 + list.count) % list.count]
        }

        /// The half-edge after `h` on the boundary of its left face.
        func next(_ h: Int) -> Int { clockwise(from: h ^ 1) }

        private func buildTopology() {
            let halfCount = edges.count * 2
            outgoing = Array(repeating: [], count: vertices.count)
            for e in edges.indices {
                outgoing[edges[e].u].append(2 * e)
                outgoing[edges[e].v].append(2 * e + 1)
            }
            for v in outgoing.indices where outgoing[v].count > 1 { outgoing[v] = sortedAround(v) }
            slot = [Int](repeating: 0, count: halfCount)
            for list in outgoing { for (i, h) in list.enumerated() { slot[h] = i } }

            // Trace face cycles.
            cycle = [Int](repeating: -1, count: halfCount)
            var cycleArea: [Double] = [], cycleStart: [Int] = []
            for h in 0..<halfCount where cycle[h] < 0 {
                let id = cycleArea.count
                var area = 0.0, g = h, steps = 0
                repeat {
                    guard cycle[g] < 0 else { failure = "face tracing met a used half-edge"; return }
                    cycle[g] = id
                    area += halfCurve(g).areaTerm
                    g = next(g)
                    steps += 1
                } while g != h && steps <= halfCount
                guard g == h else { failure = "face cycle did not close"; return }
                cycleArea.append(area); cycleStart.append(h)
            }
            let cycleCount = cycleArea.count

            // Components and the outer cycle of each (the most negative area).
            var components = UnionFind(count: vertices.count)
            for e in edges { components.union(e.u, e.v) }
            var outerOf: [Int: Int] = [:]
            for c in 0..<cycleCount {
                let comp = components.find(origin(of: cycleStart[c]))
                if let o = outerOf[comp], cycleArea[o] <= cycleArea[c] { continue }
                outerOf[comp] = c
            }

            // Each component's outside: its winding from the other components, and the face enclosing it.
            var faceLinks = UnionFind(count: cycleCount + 1)
            let unbounded = cycleCount
            var cycleWinding = [Tally?](repeating: nil, count: cycleCount)
            let index = outerOf.count > 1 ? WindingIndex(edges.indices.map { (edges[$0].curve, $0) }) : nil
            // Probe from each component's rightmost vertex (edges are x-monotone, so no point of the component,
            // and nothing nested inside it, lies further right): the first crossing is the enclosing face.
            var rightmost: [Int: Int] = [:]
            if index != nil {
                for v in vertices.indices where !outgoing[v].isEmpty {
                    let comp = components.find(v)
                    if let r = rightmost[comp], vertices[r].x >= vertices[v].x { continue }
                    rightmost[comp] = v
                }
            }
            for (comp, outer) in outerOf {
                guard let index, let probeVertex = rightmost[comp] else { cycleWinding[outer] = Tally(); continue }
                let probe = vertices[probeVertex]
                var winding = Tally()
                let crossings = index.crossings(at: probe).filter { components.find(edges[$0.owner].u) != comp }
                for crossing in crossings {
                    winding = winding.adding(edges[crossing.owner].tally, times: Int32(crossing.sign))
                }
                cycleWinding[outer] = winding
                // The first crossing borders the enclosing face. Crossings at the same point (the ray meets a
                // vertex) are told apart as if the ray ran infinitesimally higher, as the half-open count does.
                var enclosing = unbounded
                if let first = crossings.min(by: { $0.x < $1.x }) {
                    var nearest = first
                    let tied = crossings.filter { $0.x <= first.x + tol.snap * 4 }
                    if tied.count > 1 {
                        let rise = tied.reduce(Double.infinity) { min($0, $1.yMax - probe.y) } * 1e-3
                        var best = Double.infinity
                        for crossing in tied {
                            let x = BooleanEngine.x(of: crossing.piece, atY: probe.y + rise)
                            if x < best { best = x; nearest = crossing }
                        }
                    }
                    let e = nearest.owner
                    enclosing = cycle[nearest.sign > 0 ? 2 * e : 2 * e + 1]
                }
                faceLinks.union(outer, enclosing)
            }

            // Propagate windings across edges inside each component.
            var queue = Array(outerOf.values)
            while let c = queue.popLast() {
                guard let w = cycleWinding[c] else { continue }
                var h = cycleStart[c], steps = 0
                repeat {
                    let other = cycle[h ^ 1]
                    let across = w.adding(edges[h >> 1].tally, times: h & 1 == 0 ? -1 : 1)
                    if let known = cycleWinding[other] {
                        if known != across { failure = "inconsistent windings"; return }
                    } else {
                        cycleWinding[other] = across
                        queue.append(other)
                    }
                    h = next(h)
                    steps += 1
                } while h != cycleStart[c] && steps <= halfCount
            }

            // Merge each outer cycle with the face around it.
            var faceOfRoot = [Int: Int]()
            faceOfCycle = [Int](repeating: 0, count: cycleCount)
            faceWinding = []
            faceArea = []
            for c in 0..<cycleCount {
                let root = faceLinks.find(c)
                if let f = faceOfRoot[root] {
                    faceOfCycle[c] = f
                    faceArea[f] += cycleArea[c]
                    if faceWinding[f] != (cycleWinding[c] ?? Tally()) { failure = "nested face winding mismatch"; return }
                } else {
                    let f = faceWinding.count
                    faceOfRoot[root] = f
                    faceOfCycle[c] = f
                    faceWinding.append(cycleWinding[c] ?? Tally())
                    faceArea.append(cycleArea[c])
                }
            }
            if let f = faceOfRoot[faceLinks.find(unbounded)], !faceWinding[f].isZero {
                failure = "unbounded face has winding"
            }
            faceCount = faceWinding.count
        }

        /// The outgoing half-edges of `v` in counter-clockwise order.
        ///
        /// Half-edges sort by the direction they leave in. Directions closer than 1e-4 radians (tangent
        /// curves, overlaps that end at the vertex, crossings snapped into it) are ordered by where each curve
        /// first leaves a circle around the vertex whose radius is half the shortest of them: edges do not cross
        /// between vertices, so that order is the order at the vertex.
        private func sortedAround(_ v: Int) -> [Int] {
            let center = vertices[v]
            let list = outgoing[v].map { h -> (h: Int, angle: Double) in
                let d = halfCurve(h).startDirection(minimum: tol.snap * 1e-3)
                return (h, atan2(d.y, d.x))
            }.sorted { $0.angle < $1.angle }
            let n = list.count
            let threshold = 1e-4
            func gap(_ i: Int) -> Double {
                i == 0 ? list[0].angle + 2 * .pi - list[n - 1].angle : list[i].angle - list[i - 1].angle
            }
            guard let start = (0..<n).first(where: { gap($0) >= threshold }) else {
                return refine(list.map(\.h), around: center)
            }
            var out: [Int] = [], cluster: [Int] = []
            for k in 0..<n {
                let i = (start + k) % n
                if k > 0 && gap(i) >= threshold {
                    out.append(contentsOf: cluster.count > 1 ? refine(cluster, around: center) : cluster)
                    cluster = []
                }
                cluster.append(list[i].h)
            }
            out.append(contentsOf: cluster.count > 1 ? refine(cluster, around: center) : cluster)
            return out
        }

        /// Orders half-edges that leave `center` in nearly the same direction, counter-clockwise.
        private func refine(_ cluster: [Int], around center: Vec) -> [Int] {
            let curves = cluster.map(halfCurve)
            var radius = Double.infinity
            for c in curves {
                var reach = distance(c.p3, center)
                if reach <= tol.snap {
                    for k in 1..<16 { reach = max(reach, distance(c.point(at: Double(k) / 16), center)) }
                }
                radius = min(radius, reach / 2)
            }
            let base = curves[0].startDirection(minimum: tol.snap * 1e-3)
            let keys = curves.map { c -> Double in
                let w = exitPoint(c, from: center, radius: radius) - center
                return atan2(cross(base, w), dot(base, w))
            }
            return cluster.indices.sorted { keys[$0] != keys[$1] ? keys[$0] < keys[$1] : cluster[$0] < cluster[$1] }
                .map { cluster[$0] }
        }

        /// Where `c` first gets `radius` away from `center`.
        private func exitPoint(_ c: Curve, from center: Vec, radius: Double) -> Vec {
            let steps = 32
            var previous = 0.0
            for k in 1...steps {
                let t = Double(k) / Double(steps)
                if distance(c.point(at: t), center) >= radius {
                    var lo = previous, hi = t
                    for _ in 0..<48 {
                        let m = (lo + hi) / 2
                        if distance(c.point(at: m), center) >= radius { hi = m } else { lo = m }
                    }
                    return c.point(at: hi)
                }
                previous = t
            }
            return c.p3
        }
    }

    /// Disjoint sets with path halving.
    struct UnionFind {
        private var parent: [Int]

        init(count: Int) { parent = Array(0..<count) }

        mutating func grow(to count: Int) {
            while parent.count < count { parent.append(parent.count) }
        }

        mutating func find(_ x: Int) -> Int {
            var x = x
            while parent[x] != x {
                parent[x] = parent[parent[x]]
                x = parent[x]
            }
            return x
        }

        mutating func union(_ a: Int, _ b: Int) {
            let ra = find(a), rb = find(b)
            if ra != rb { parent[max(ra, rb)] = min(ra, rb) }
        }
    }

    /// A buffer that parallel workers write disjoint slots of.
    struct SendableBuffer<Element>: @unchecked Sendable {
        let base: UnsafeMutableBufferPointer<Element>
        init(_ base: UnsafeMutableBufferPointer<Element>) { self.base = base }
        subscript(i: Int) -> Element {
            get { base[i] }
            nonmutating set { base[i] = newValue }
        }
    }
}
