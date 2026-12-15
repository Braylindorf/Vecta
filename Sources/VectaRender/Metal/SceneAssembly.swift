// One round of segment building: the drafts of the segments rebuilt in one container, their geometry (looked
// up or flattened together on a bounded set of worker threads), paint-order levels, spatial splits and chunks.
import CoreGraphics
import Foundation
import Metal
import VectaCore

/// What a draft's geometry comes from.
enum GeometrySource {
    case path(VectorPath)
    case stroke(VectorPath, Stroke)
}

struct GeometryRequest {
    var key: GeometryStore.Key
    var source: GeometrySource
}

/// A node painted into its own texture, collected while its parent segment is visited.
final class LayerDraft {
    let id: NodeID
    let revision: UInt64
    let opacity: Double
    let blend: BlendMode
    let effects: [Effect]
    let chain: Int
    var drafts: [Draft] = []
    init(id: NodeID, revision: UInt64, opacity: Double, blend: BlendMode, effects: [Effect], chain: Int) {
        self.id = id; self.revision = revision; self.opacity = opacity; self.blend = blend; self.effects = effects; self.chain = chain
    }
}

struct PathDraft {
    var geometry: Int
    var rule: FillRule
    var paint: Paint
    var opacity: Double
    var blend: BlendMode
    var chain: Int
    var depth: Int
    /// Which fill or stroke of the target this is (part of the chunk content key).
    var variant = 0
    /// The node's first painted item: it counts the node as drawn.
    var primary = false
}

enum Draft {
    /// Index into `pathDrafts` (kept out of the enum so moving drafts around copies no paint).
    case path(Int)
    case image(ImageItem, chain: Int, depth: Int)
    case layer(LayerDraft, depth: Int)
    case clipPush(geometry: Int, rule: FillRule, chain: Int, depth: Int)
    case clipPop
    case hairline(geometry: Int, chain: Int)
}

final class SegmentBatch {
    unowned let builder: SceneBuilder
    /// Chunks of the segments being replaced, reusable by content.
    let previous: [ChunkKey: PathChunk]
    private(set) var requests: [GeometryRequest] = []
    private var requestIndex: [GeometryStore.Key: Int] = [:]
    private(set) var shapes: [FlatShape?] = []
    var pathDrafts: [PathDraft] = []

    /// A leaves segment being visited.
    struct Pending {
        var drafts: [Draft] = []
        var count = 0
        var items = 0
        var usesChains = false
        var requests: Range<Int> = 0..<0
    }
    var pending: [Pending] = []

    /// Chunks of the segment being assembled.
    private var built: [ChunkKey: PathChunk] = [:]
    private var summary = OpsSummary()

    init(builder: SceneBuilder, previous: [ChunkKey: PathChunk] = [:]) {
        self.builder = builder
        self.previous = previous
    }

    func addDraft(_ draft: PathDraft) -> Int {
        pathDrafts.append(draft)
        return pathDrafts.count - 1
    }

    var requestCount: Int { requests.count }

    func geometry(_ node: Node, part: UInt32, source: () -> GeometrySource) -> Int {
        let key = GeometryStore.Key(id: node.id, revision: node.revision, bucket: Int8(builder.request.bucket), part: part)
        if let i = requestIndex[key] { return i }
        requests.append(GeometryRequest(key: key, source: source()))
        requestIndex[key] = requests.count - 1
        return requests.count - 1
    }

    /// The geometry of a node's outline (`Node.outline`), sharing the fill's entry where they coincide.
    func outlineGeometry(_ node: Node) -> Int {
        switch node.content {
        case .path(let p): return geometry(node, part: GeometryStore.Key.fill(target: 0)) { .path(p.path) }
        case .text(let t) where !t.runs.contains(where: { $0.style.fill != nil }):
            return geometry(node, part: GeometryStore.Key.fill(target: 0)) { .path(TextLayout.cached(for: t).outlines) }
        default: return geometry(node, part: GeometryStore.Key.outline) { .path(node.outline) }
        }
    }

    // MARK: Geometry

    private final class ResultBox: @unchecked Sendable {
        let pointer: UnsafeMutableBufferPointer<FlatShape?>
        init(count: Int) {
            pointer = .allocate(capacity: count)
            pointer.initialize(repeating: nil)
        }
        deinit { pointer.deinitialize(); pointer.deallocate() }
    }

    private struct Job: @unchecked Sendable {
        var source: GeometrySource
    }

    /// Fetches cached shapes and flattens the rest in parallel (bounded by the machine's cores).
    func resolveGeometry() {
        guard shapes.count < requests.count else { return }
        let first = shapes.count
        let lookups = builder.store.lookup(requests[first...].map(\.key))
        shapes.append(contentsOf: repeatElement(nil, count: lookups.count))
        var missing: [Int] = []
        for (k, lookup) in lookups.enumerated() {
            switch lookup {
            case .found(let shape): shapes[first + k] = shape
            case .missing: missing.append(first + k)
            }
        }
        guard !missing.isEmpty else { return }
        builder.counts.flattened += missing.count
        let jobs = missing.map { Job(source: requests[$0].source) }
        let results = ResultBox(count: jobs.count)
        let tolerance = builder.tolerance
        let batch = 32
        let batches = (jobs.count + batch - 1) / batch
        DispatchQueue.concurrentPerform(iterations: batches) { b in
            for k in (b * batch)..<min(jobs.count, (b + 1) * batch) {
                results.pointer[k] = Self.flatten(jobs[k].source, tolerance: tolerance)
            }
        }
        var inserts: [(GeometryStore.Key, FlatShape?)] = []
        inserts.reserveCapacity(missing.count)
        for (k, i) in missing.enumerated() {
            shapes[i] = results.pointer[k]
            inserts.append((requests[i].key, results.pointer[k]))
        }
        builder.store.insert(inserts)
    }

    private static func flatten(_ source: GeometrySource, tolerance: Double) -> FlatShape? {
        switch source {
        case .path(let path):
            return path.isEmpty ? nil : FlatShape(path.flattened(tolerance: tolerance))
        case .stroke(let path, let stroke):
            let outline = PaintTarget.strokeOutline(of: path, stroke)
            return outline.isEmpty ? nil : FlatShape(outline.flattened(tolerance: tolerance))
        }
    }

    // MARK: Segments

    /// Turns a visited leaves segment into its ops. Geometry must be resolved.
    func makeSegment(_ p: Pending) -> Segment {
        built = [:]
        summary = OpsSummary()
        var ops: [SceneOp] = []
        let (bounds, unbounded, slots) = assemble(p.drafts, into: &ops)
        summary.bounds = bounds
        summary.unbounded = unbounded
        summary.slots = slots
        summary.usesChains = p.usesChains
        summary.segments = 1
        let pinned = shapes[p.requests].compactMap { $0 }
        let segment = Segment(kind: .leaves, count: p.count, ops: ops, summary: summary, chunks: built, shapes: pinned)
        built = [:]
        return segment
    }

    /// A clip's chunk for a nested clip group: its ops and summary go to the caller.
    func clipChunk(_ geometry: Int, rule: FillRule, chain: Int, depth: Int) -> (PathChunk?, OpsSummary) {
        built = [:]
        summary = OpsSummary()
        let clip = addDraft(PathDraft(geometry: geometry, rule: rule, paint: .solid(.clear), opacity: 0, blend: .normal,
                                      chain: chain, depth: depth, variant: -1))
        let chunk = shapes[geometry].flatMap { _ in makePathChunk([clip], rule: rule, programmable: false) }
        return (chunk, summary)
    }

    // MARK: Assembly

    private enum RunKind {
        case path(Int)
        case image(ImageItem)
        case layer(LayerItem)
        case hairline(FlatShape)
    }

    private struct RunItem {
        var kind: RunKind
        var bounds: CGRect?
    }

    /// Turns drafts into ops. Returns the ops' bounds (null when nothing), whether some op is unbounded, and
    /// the slots the ops use.
    private func assemble(_ drafts: [Draft], into ops: inout [SceneOp]) -> (CGRect, Bool, Set<Int>) {
        var run: [RunItem] = []
        var runSlot = -1, runDepth = -1
        var pushes: [(index: Int, chunk: PathChunk?, slot: Int, depth: Int)] = []
        var slots = Set<Int>()
        var bounds = CGRect.null
        var unbounded = false
        let slotOfChain = builder.cache.slotOfChain
        let margin = builder.margin

        func flush() {
            if !run.isEmpty { emitRun(run, slot: runSlot, depth: runDepth, into: &ops) }
            run.removeAll(keepingCapacity: true)
        }
        func join(_ slot: Int, _ depth: Int, _ item: RunItem) {
            if slot != runSlot || depth != runDepth { flush(); runSlot = slot; runDepth = depth }
            run.append(item)
            slots.insert(slot)
            if let b = item.bounds { bounds = bounds.unionIgnoringNull(b) } else { unbounded = true }
        }

        for draft in drafts {
            switch draft {
            case .path(let index):
                let d = pathDrafts[index]
                guard let shape = shapes[d.geometry] else { continue }
                if builder.request.skipSubpixel, max(shape.bounds.width, shape.bounds.height) < builder.minimumSize { continue }
                join(slotOfChain[d.chain], d.depth, RunItem(kind: .path(index), bounds: shape.bounds.insetBy(dx: -margin, dy: -margin)))
            case .image(let item, let chain, let depth):
                join(slotOfChain[chain], depth, RunItem(kind: .image(item), bounds: item.bounds.insetBy(dx: -margin, dy: -margin)))
            case .layer(let draft, let depth):
                var inner: [SceneOp] = []
                let nodesBefore = summary.nodes
                let (innerBounds, innerUnbounded, used) = assemble(draft.drafts, into: &inner)
                guard !inner.isEmpty else { continue }
                let slot = slotOfChain[draft.chain]
                let reach = draft.effects.reduce(0) { $0 + $1.reach }
                let sceneBounds = innerUnbounded || innerBounds.isNull ? nil : innerBounds
                let itemBounds = used == [slot] ? sceneBounds?.insetBy(dx: -reach - margin, dy: -reach - margin) : nil
                let item = LayerItem(id: draft.id, revision: draft.revision,
                                     scene: LayerScene(ops: inner, bounds: sceneBounds, nodeCount: summary.nodes - nodesBefore),
                                     opacity: draft.opacity, blendMode: draft.blend, effects: draft.effects, bounds: itemBounds)
                join(slot, depth, RunItem(kind: .layer(item), bounds: itemBounds))
                slots.formUnion(used)
            case .clipPush(let geometry, let rule, let chain, let depth):
                flush(); runSlot = -1
                let slot = slotOfChain[chain]
                slots.insert(slot)
                let clip = addDraft(PathDraft(geometry: geometry, rule: rule, paint: .solid(.clear), opacity: 0, blend: .normal,
                                              chain: chain, depth: depth, variant: -1))
                let chunk = shapes[geometry].flatMap { _ in makePathChunk([clip], rule: rule, programmable: false) }
                ops.append(.clipPush(chunk, slot: slot, depth: depth, skip: 0))
                pushes.append((ops.count - 1, chunk, slot, depth))
            case .clipPop:
                flush(); runSlot = -1
                guard let push = pushes.popLast() else { continue }
                ops.append(.clipPop(push.chunk, slot: push.slot, depth: push.depth))
                ops[push.index] = .clipPush(push.chunk, slot: push.slot, depth: push.depth, skip: ops.count - 1 - push.index)
            case .hairline(let geometry, let chain):
                guard let shape = shapes[geometry] else { continue }
                join(slotOfChain[chain], 0, RunItem(kind: .hairline(shape), bounds: shape.bounds))
            }
        }
        flush()
        return (bounds, unbounded, slots)
    }

    /// Emits one run (shared slot and clip depth) level by level.
    private func emitRun(_ items: [RunItem], slot: Int, depth: Int, into ops: inout [SceneOp]) {
        // Flat per-item arrays, so sorting and splitting never copy enum payloads.
        var bounds = [CGRect](repeating: .null, count: items.count)
        var points = [Int](repeating: 0, count: items.count)
        var group = [Int](repeating: -1, count: items.count)   // even-odd bit | programmable bit, -1 for others
        var hairlines: [Int] = []
        var painted: [Int] = []
        for (i, item) in items.enumerated() {
            bounds[i] = item.bounds ?? .null
            switch item.kind {
            case .hairline(let s): hairlines.append(i); points[i] = s.points.count
            case .path(let index):
                let d = pathDrafts[index]
                painted.append(i); points[i] = shapes[d.geometry]?.points.count ?? 0
                group[i] = (d.rule == .evenOdd ? 1 : 0) | (d.blend == .normal ? 0 : 2)
            default: painted.append(i)
            }
        }
        if !hairlines.isEmpty {
            for group in split(hairlines, bounds: bounds, points: points) {
                if let chunk = makeHairlineChunk(group.compactMap { i -> FlatShape? in
                    if case .hairline(let s) = items[i].kind { return s }
                    return nil
                }) { ops.append(.hairlines(chunk, slot: slot)) }
            }
        }
        guard !painted.isEmpty else { return }
        summary.items += painted.count
        let levels = LevelAssigner.assign(painted.map { items[$0].bounds })
        // Stable bucket sort by level.
        let levelCount = Int(levels.max() ?? 0) + 1
        var byLevel = [[Int]](repeating: [], count: levelCount)
        for (k, i) in painted.enumerated() { byLevel[Int(levels[k])].append(i) }
        for members in byLevel where !members.isEmpty {
            var groups: [[Int]] = [[], [], [], []]   // index: even-odd bit | programmable bit
            var others: [Int] = []
            for i in members {
                if group[i] >= 0 { groups[group[i]].append(i) } else { others.append(i) }
            }
            for (key, members) in groups.enumerated() where !members.isEmpty {
                for part in split(members, bounds: bounds, points: points) {
                    let chunkMembers = part.compactMap { i -> Int? in
                        if case .path(let index) = items[i].kind { return index }
                        return nil
                    }
                    if let chunk = makePathChunk(chunkMembers, rule: key & 1 == 1 ? .evenOdd : .nonZero, programmable: key & 2 == 2) {
                        ops.append(.paths(chunk, slot: slot, depth: depth))
                    }
                }
            }
            for i in others {
                switch items[i].kind {
                case .image(let item):
                    ops.append(.image(item, slot: slot, depth: depth))
                    summary.nodes += 1
                case .layer(let item): ops.append(.layer(item, slot: slot, depth: depth))
                default: break
                }
            }
        }
    }

    /// Splits items into spatially compact groups small enough for one chunk (median cuts along the longer
    /// side).
    private func split(_ indices: [Int], bounds: [CGRect], points: [Int]) -> [[Int]] {
        var out: [[Int]] = []
        var stack = [indices]
        let maxExtent = builder.maxExtent
        while let group = stack.popLast() {
            var minX = Double.infinity, minY = Double.infinity, maxX = -Double.infinity, maxY = -Double.infinity
            var total = 0
            for i in group {
                let b = bounds[i]
                total += points[i]
                guard !b.isNull else { continue }
                minX = min(minX, b.minX); minY = min(minY, b.minY); maxX = max(maxX, b.maxX); maxY = max(maxY, b.maxY)
            }
            let extent = minX <= maxX ? max(maxX - minX, maxY - minY) : 0
            let fits = group.count <= SceneBuilder.maxItemsPerChunk && total <= SceneBuilder.maxPointsPerChunk && extent <= maxExtent
            if fits || group.count == 1 { out.append(group); continue }
            let horizontal = maxX - minX >= maxY - minY
            let keyed = group.map { i -> (Double, Int) in
                let b = bounds[i]
                return (b.isNull ? 0 : (horizontal ? b.midX : b.midY), i)
            }.sorted { $0.0 < $1.0 }
            let half = keyed.count / 2
            stack.append(keyed[half...].map(\.1))
            stack.append(keyed[..<half].map(\.1))
        }
        return out
    }

    // MARK: Chunks

    /// A content key from node revisions: a node's revision changes with its geometry and appearance, so
    /// (id, revision, part, variant) plus the effective opacity identify an item's look.
    private func chunkKey(_ members: [Int], rule: FillRule, programmable: Bool) -> ChunkKey {
        var a: UInt64 = 0x51_7C_C1_B7_27_22_0A_95, b: UInt64 = 0x2F_9B_3E_11_C2_B2_AE_35
        @inline(__always) func mix(_ v: UInt64) {
            a = (a ^ v) &* 0x9E37_79B9_7F4A_7C15; a ^= a >> 29
            b = (b &+ v) &* 0xBF58_476D_1CE4_E5B9; b ^= b >> 31
        }
        mix((rule == .evenOdd ? 1 : 0) | (programmable ? 2 : 0))
        for m in members {
            let d = pathDrafts[m]
            let key = requests[d.geometry].key
            mix(key.id.raw)
            mix(key.revision)
            mix(UInt64(UInt8(bitPattern: key.bucket)) << 32 | UInt64(key.part))
            mix(UInt64(bitPattern: Int64(d.variant)) << 1 | (d.primary ? 1 : 0))
            mix(d.opacity.bitPattern)
            mix(UInt64(d.blend.shaderIndex))
        }
        return ChunkKey(a: Int(bitPattern: UInt(a)), b: Int(bitPattern: UInt(b)), count: members.count)
    }

    private func count(_ chunk: PathChunk) {
        summary.chunks += 1
        summary.points += chunk.pointCount
        summary.gpuBytes += chunk.buffer.length
        summary.nodes += chunk.nodeCount
    }

    private func makePathChunk(_ draftIndices: [Int], rule: FillRule, programmable: Bool) -> PathChunk? {
        let key = chunkKey(draftIndices, rule: rule, programmable: programmable)
        if let hit = built[key] ?? previous[key] {
            built[key] = hit
            count(hit)
            return hit
        }
        let members = draftIndices.compactMap { i -> (FlatShape, PathDraft)? in
            let d = pathDrafts[i]
            return shapes[d.geometry].map { ($0, d) }
        }
        let margin = builder.margin
        var union = CGRect.null
        var pointCount = 0, triangles = 0, nodes = 0
        for (shape, draft) in members {
            union = union.unionIgnoringNull(shape.bounds.insetBy(dx: -margin, dy: -margin))
            pointCount += shape.points.count
            triangles += shape.fanTriangles
            if draft.primary { nodes += 1 }
        }
        guard pointCount > 0, pointCount <= PathPoint.maxPerChunk, !union.isNull else { return nil }
        let origin = CGPoint(x: union.midX, y: union.midY)
        let coverOffset = (pointCount * MemoryLayout<PathPoint>.stride + 255) & ~255
        let length = coverOffset + members.count * MemoryLayout<CoverItem>.stride
        let context = builder.context
        guard let buffer = context.geometryHeap.makeBuffer(length: length) else { return nil }
        buffer.label = "Vecta path chunk"
        let points = buffer.contents().bindMemory(to: PathPoint.self, capacity: pointCount)
        let covers = buffer.contents().advanced(by: coverOffset).bindMemory(to: CoverItem.self, capacity: members.count)
        var leases: [RampLease] = []
        var boundaries: [PathChunk.Member] = []
        boundaries.reserveCapacity(members.count)
        var next = 0
        for (m, (shape, draft)) in members.enumerated() {
            let dx = shape.origin.x - origin.x, dy = shape.origin.y - origin.y
            shape.points.withUnsafeBufferPointer { source in
                for c in 0..<shape.contourCount {
                    let range = shape.contourRange(c)
                    let start = UInt32(next)
                    let n = range.count
                    for k in 0..<n {
                        let p = source[range.lowerBound + k]
                        var info = start
                        if n < 3 || k == 0 || k >= n - 1 { info |= PathPoint.noTriangle }
                        points[next] = PathPoint(x: Float(Double(p.x) + dx), y: Float(Double(p.y) + dy), info: info)
                        next += 1
                    }
                }
            }
            let b = shape.bounds.insetBy(dx: -margin, dy: -margin)
            var item = CoverItem(bounds: SIMD4(Float(b.minX - origin.x), Float(b.minY - origin.y), Float(b.maxX - origin.x), Float(b.maxY - origin.y)),
                                 color: .zero, gradient: .zero,
                                 params: SIMD4(0, 1, 0, Float(draft.blend.shaderIndex)))
            switch draft.paint {
            case .solid(let color):
                item.color = color.premultiplied(draft.opacity)
                item.gradient = SIMD4(Float(clamp(color.r, 0, 1)), Float(clamp(color.g, 0, 1)), Float(clamp(color.b, 0, 1)), 0)
                if color.inks != nil { item.params.x = CoverItem.pressFlag }
            case .gradient(let g):
                let lease = context.ramps.lease(for: g, engine: builder.request.engine)
                leases.append(lease)
                item.color = SIMD4(0, 0, 0, Float(clamp(draft.opacity, 0, 1)))
                item.gradient = SIMD4(Float(g.start.x - origin.x), Float(g.start.y - origin.y),
                                      Float(g.end.x - origin.x), Float(g.end.y - origin.y))
                item.params.x = (g.kind == .linear ? 1 : 2) + (lease.isPress ? CoverItem.pressFlag : 0)
                item.params.y = Float(g.aspectRatio)
                item.params.z = Float(lease.row)
            }
            covers[m] = item
            boundaries.append(.init(id: requests[draft.geometry].key.id, pointEnd: Int32(next),
                                    triangles: Int32(shape.fanTriangles), primary: draft.primary))
        }
        let chunk = PathChunk(buffer: buffer, pointCount: pointCount, coverOffset: coverOffset, itemCount: members.count,
                              origin: origin, bounds: union, rule: rule, programmable: programmable, triangles: triangles,
                              nodeCount: nodes, leases: leases, members: boundaries)
        built[key] = chunk
        builder.counts.builtChunks += 1
        count(chunk)
        return chunk
    }

    private func makeHairlineChunk(_ shapes: [FlatShape]) -> HairlineChunk? {
        var union = CGRect.null
        var pointCount = 0
        for s in shapes { union = union.unionIgnoringNull(s.bounds); pointCount += s.points.count }
        guard pointCount > 0, !union.isNull,
              let buffer = builder.context.geometryHeap.makeBuffer(length: pointCount * MemoryLayout<PathPoint>.stride) else { return nil }
        buffer.label = "Vecta outline chunk"
        let origin = CGPoint(x: union.midX, y: union.midY)
        let points = buffer.contents().bindMemory(to: PathPoint.self, capacity: pointCount)
        var next = 0
        for shape in shapes {
            let dx = shape.origin.x - origin.x, dy = shape.origin.y - origin.y
            for c in 0..<shape.contourCount {
                let range = shape.contourRange(c)
                let start = UInt32(next)
                for (k, p) in zip(0..., shape.points[range]) {
                    var info = start
                    if k == range.count - 1 { info |= shape.closed[c] ? PathPoint.segmentClose : PathPoint.segmentNone }
                    points[next] = PathPoint(x: Float(Double(p.x) + dx), y: Float(Double(p.y) + dy), info: info)
                    next += 1
                }
            }
        }
        let chunk = HairlineChunk(buffer: buffer, pointCount: pointCount, origin: origin, bounds: union, nodeCount: shapes.count)
        builder.counts.builtChunks += 1
        summary.chunks += 1
        summary.points += pointCount
        summary.gpuBytes += buffer.length
        summary.nodes += shapes.count
        return chunk
    }
}
