// Builds a `Scene` from a document, incrementally: walks the tree in paint order (matching QuartzRenderer) but
// only into the runs of siblings that changed since the cache's last build, flattens missing geometry on a
// bounded set of worker threads and assembles the changed segments into chunks.
import CoreGraphics
import Foundation
import Metal
import VectaCore

final class SceneBuilder {
    let request: SceneRequest
    let context: MetalContext
    let store: GeometryStore
    let cache: SceneCache
    let tolerance: Double
    let margin: Double
    let minimumSize: Double
    let maxExtent: Double
    private let isolatedAncestors: Set<NodeID>
    private let selectionAncestors: Set<NodeID>
    /// Nodes whose live-transform or hidden status changed: segments holding them are rebuilt.
    private var dirty: Set<NodeID> = []
    /// Patch only transitions between live transform sets. A visibility change needs the normal diff.
    private var canPatch = false
    /// The chain table was reset: segments that use a live chain are rebuilt.
    private var resetChains = false
    var counts = SceneCounts()

    static let maxItemsPerChunk = 2048
    static let maxPointsPerChunk = 1 << 20
    /// A leaves segment closes once it holds this many painted items. Rebuilding one costs a millisecond or
    /// two in release builds; larger segments batch into fewer draws.
    static let segmentItems = 4096
    /// A group with at least this many descendants is tracked as its own container, so an edit inside it
    /// rebuilds a segment of it rather than all of it.
    static let nestedNodes = 768
    /// A run of changed siblings smaller than this (in estimated items) is rebuilt together with a
    /// neighbouring segment, so repeated small inserts do not fragment the scene into tiny batches.
    static let mergeItems = 256
    /// Items visited before a batch's geometry is resolved and its segments assembled.
    static let batchItems = 32_768

    /// Builds a scene. Safe to call off the main thread. `cache` holds what the last build at this request's
    /// options made; only what changed since is rebuilt. Pass a fresh cache for a one-off build.
    static func build(_ request: SceneRequest, context: MetalContext, store: GeometryStore, cache: SceneCache = SceneCache()) -> Scene {
        cache.lock.lock()
        defer { cache.compactPatches = false; cache.lock.unlock() }
        return SceneBuilder(request: request, context: context, store: store, cache: cache).build()
    }

    private init(request: SceneRequest, context: MetalContext, store: GeometryStore, cache: SceneCache) {
        self.request = request
        selectionAncestors = Set(request.only?.flatMap { request.document.ancestors(of: $0) } ?? [])
        self.context = context
        self.store = store
        self.cache = cache
        let scale = FlattenBucket.scale(request.bucket)
        tolerance = FlattenBucket.tolerance(request.bucket)
        // Cover rectangles grow by about a device pixel so rounding never leaves a counted sample uncovered.
        margin = 1 / scale
        minimumSize = 0.3 / scale
        // Float keeps about 7 digits: bound how far a chunk's points sit from its origin at this scale.
        maxExtent = max(256, 800_000 / scale)
        if let isolated = request.isolatedGroup { isolatedAncestors = Set(request.document.ancestors(of: isolated)) } else { isolatedAncestors = [] }
    }

    private var traverseSeconds = 0.0, flattenSeconds = 0.0, assembleSeconds = 0.0

    private func build() -> Scene {
        let start = CFAbsoluteTimeGetCurrent()
        store.beginGeneration()
        let options = SceneOptions(request)
        if cache.options != options {
            cache.reset()
            cache.options = options
        }
        let liveKeys = Set(request.live.keys)
        dirty = liveKeys.symmetricDifference(cache.live).union(request.hidden.symmetricDifference(cache.hidden))
        canPatch = dirty.count >= 32 && request.hidden.isEmpty && cache.hidden.isEmpty
        if liveKeys != cache.live || !cache.refreshSlots(live: request.live) {
            cache.resetChains()
            resetChains = true
        }
        cache.live = liveKeys
        cache.hidden = request.hidden

        var ops: [SceneOp] = []
        var summary = OpsSummary()
        var layers: [NodeID: ContainerState] = [:]
        let top = BuildContext(chain: 0, depth: 0, dim: request.isolatedGroup == nil ? 1 : nil, included: request.only == nil)
        for layer in request.document.layers where layer.isVisible {
            let state = cache.layers[layer.id] ?? ContainerState()
            layers[layer.id] = state
            let changed = update(state, children: layer.children, context: top)
            guard layer.opacity < 1, !request.outlineMode else {
                ops.append(contentsOf: state.ops)
                summary.add(state.summary)
                continue
            }
            if changed || state.revision == 0 { state.revision = cache.nextRevision() }
            guard !state.ops.isEmpty else { continue }
            let inner = state.summary
            let bounds = inner.slots == [0] ? inner.sceneBounds?.insetBy(dx: -margin, dy: -margin) : nil
            let item = LayerItem(id: layer.id, revision: state.revision,
                                 scene: LayerScene(ops: state.ops, bounds: inner.sceneBounds, nodeCount: inner.nodes),
                                 opacity: layer.opacity, blendMode: .normal, effects: [], bounds: bounds)
            ops.append(.layer(item, slot: 0, depth: 0))
            var outer = inner
            outer.bounds = bounds ?? .null
            outer.unbounded = bounds == nil
            outer.slots.insert(0)
            outer.items += 1
            summary.add(outer)
        }
        cache.layers = layers

        counts.items = summary.items
        counts.chunks = summary.chunks
        counts.reusedChunks = summary.chunks - counts.builtChunks
        counts.points = summary.points
        counts.gpuBytes = summary.gpuBytes
        counts.segments = summary.segments
        counts.traverseMilliseconds = traverseSeconds * 1000
        counts.flattenMilliseconds = flattenSeconds * 1000
        counts.assembleMilliseconds = assembleSeconds * 1000
        counts.buildMilliseconds = (CFAbsoluteTimeGetCurrent() - start) * 1000
        return Scene(root: LayerScene(ops: ops, bounds: summary.sceneBounds, nodeCount: summary.nodes),
                     chains: cache.chains, slotOfChain: cache.slotOfChain, slotCount: cache.slotTransforms.count,
                     bucket: request.bucket, request: request, counts: counts)
    }

    // MARK: Containers

    private enum Step {
        case reuse(Int, Range<Int>)
        case patch(Int, Segment)
        case nested(Int, at: Int)
        case rebuild(Range<Int>)
    }

    private struct NodeKey: Hashable {
        var id: NodeID
        var revision: UInt64
    }

    /// Brings a container up to date with `new`. Returns whether anything in it was rebuilt.
    @discardableResult
    private func update(_ state: ContainerState, children new: [Node], context: BuildContext) -> Bool {
        let old = state.segments, oldChildren = state.children
        var starts: [Int] = []
        starts.reserveCapacity(old.count)
        var total = 0
        for s in old { starts.append(total); total += s.count }

        func matches(_ k: Int, _ pos: Int) -> Bool {
            let s = old[k]
            if cache.compactPatches && s.patch != nil { return false }
            if let nested = s.nested { return new[pos].id == nested.node.id }
            guard pos + s.count <= new.count, !(resetChains && s.summary.usesChains) else { return false }
            let base = starts[k]
            if !SceneRequest.sameStorage(new[pos..<(pos + s.count)], oldChildren[base..<(base + s.count)]) {
                for i in 0..<s.count where new[pos + i] != oldChildren[base + i] { return false }
            }
            return dirty.isEmpty || !Self.containsAny(oldChildren[base..<(base + s.count)], dirty)
        }

        // Walk the new children against the old segments; resynchronise after a mismatch by looking each new
        // child up among the old segments' first children.
        var steps: [Step] = []
        var leafStarts: [NodeKey: Int]?
        var nestedStarts: [NodeID: Int] = [:]
        var pos = 0, k = 0, unmatched = 0
        while pos < new.count {
            if k < old.count, matches(k, pos) {
                if unmatched < pos { steps.append(.rebuild(unmatched..<pos)) }
                if old[k].nested != nil { steps.append(.nested(k, at: pos)) } else { steps.append(.reuse(k, pos..<(pos + old[k].count))) }
                pos += old[k].count
                k += 1
                unmatched = pos
                continue
            }
            if canPatch, k < old.count, pos == starts[k], oldChildren.count == new.count,
               let replacement = patch(old[k], start: pos, previous: oldChildren, current: new, context: context) {
                if unmatched < pos { steps.append(.rebuild(unmatched..<pos)) }
                steps.append(.patch(k, replacement))
                pos += old[k].count
                k += 1
                unmatched = pos
                continue
            }
            if k < old.count {
                if leafStarts == nil {
                    var leaves: [NodeKey: Int] = [:]
                    for (j, s) in old.enumerated() {
                        if let n = s.nested { nestedStarts[n.node.id] = j } else if s.count > 0 {
                            let first = oldChildren[starts[j]]
                            leaves[NodeKey(id: first.id, revision: first.revision)] = j
                        }
                    }
                    leafStarts = leaves
                }
                let node = new[pos]
                if let t = nestedStarts[node.id] ?? leafStarts?[NodeKey(id: node.id, revision: node.revision)], t > k, matches(t, pos) {
                    k = t
                    continue
                }
            }
            pos += 1
        }
        if unmatched < new.count { steps.append(.rebuild(unmatched..<new.count)) }
        steps = Self.mergeSmallRebuilds(steps, old: old)

        var reused = Set<Int>()
        for step in steps {
            switch step {
            case .reuse(let j, _), .nested(let j, _), .patch(let j, _): reused.insert(j)
            case .rebuild: break
            }
        }
        var previousChunks: [ChunkKey: PathChunk] = [:]
        var oldNested: [NodeID: Segment] = [:]
        for (j, s) in old.enumerated() where !reused.contains(j) {
            if let n = s.nested { oldNested[n.node.id] = s } else { previousChunks.merge(s.chunks) { a, _ in a } }
        }

        // Rebuilt runs are visited into batches; a batch's geometry is resolved and its segments assembled
        // once it holds `batchItems` items, so a first build of a large document never holds every draft.
        var slots: [Segment?] = []
        slots.reserveCapacity(steps.count)
        var changed = false
        var batch = SegmentBatch(builder: self, previous: previousChunks)
        var waiting: [(slot: Int, pending: Int)] = []
        var batchItems = 0
        var otherSeconds = 0.0
        func flush() {
            guard !waiting.isEmpty else { return }
            let start = CFAbsoluteTimeGetCurrent()
            var t0 = start
            batch.resolveGeometry()
            flattenSeconds += CFAbsoluteTimeGetCurrent() - t0
            t0 = CFAbsoluteTimeGetCurrent()
            for (slot, p) in waiting {
                slots[slot] = batch.makeSegment(batch.pending[p])
                counts.rebuiltSegments += 1
            }
            let t1 = CFAbsoluteTimeGetCurrent()
            assembleSeconds += t1 - t0
            otherSeconds += t1 - start
            waiting = []
            batchItems = 0
            batch = SegmentBatch(builder: self, previous: previousChunks)
        }
        let traverseStart = CFAbsoluteTimeGetCurrent()
        for step in steps {
            switch step {
            case .reuse(let j, _):
                slots.append(old[j])
            case .patch(_, let segment):
                slots.append(segment)
                counts.patchedSegments += 1
                changed = true
            case .nested(let j, let at):
                let t0 = CFAbsoluteTimeGetCurrent()
                let segment = updateNested(new[at], context: context, previous: old[j])
                otherSeconds += CFAbsoluteTimeGetCurrent() - t0
                if segment !== old[j] { changed = true }
                slots.append(segment)
            case .rebuild(let range):
                changed = true
                var current: SegmentBatch.Pending?
                func close() {
                    guard var p = current else { return }
                    p.requests = p.requests.lowerBound..<batch.requestCount
                    batch.pending.append(p)
                    slots.append(nil)
                    waiting.append((slots.count - 1, batch.pending.count - 1))
                    batchItems += p.items
                    current = nil
                    if batchItems >= Self.batchItems { flush() }
                }
                for i in range {
                    let child = new[i]
                    if child.isGroup, oldNested[child.id] != nil || Self.reaches(child, Self.nestedNodes) {
                        close()
                        let t0 = CFAbsoluteTimeGetCurrent()
                        slots.append(updateNested(child, context: context, previous: oldNested.removeValue(forKey: child.id)))
                        otherSeconds += CFAbsoluteTimeGetCurrent() - t0
                        continue
                    }
                    if current == nil { current = SegmentBatch.Pending(requests: batch.requestCount..<batch.requestCount) }
                    var drafts = current!.drafts
                    current!.drafts = []
                    let before = drafts.count
                    var usesChains = current!.usesChains
                    visit(child, chain: context.chain, depth: context.depth, dim: context.dim, included: context.included,
                          into: &drafts, batch: batch, usesChains: &usesChains)
                    current!.items += drafts.count - before
                    current!.drafts = drafts
                    current!.usesChains = usesChains
                    current!.count += 1
                    if current!.items >= Self.segmentItems { close() }
                }
                close()
            }
        }
        flush()
        traverseSeconds += CFAbsoluteTimeGetCurrent() - traverseStart - otherSeconds
        guard changed || old.count != slots.count else {
            state.children = new
            return false
        }

        let t0 = CFAbsoluteTimeGetCurrent()
        let segments = slots.compactMap { $0 }
        var ops: [SceneOp] = []
        var summary = OpsSummary()
        for segment in segments {
            ops.append(contentsOf: segment.ops)
            summary.add(segment.summary)
        }
        assembleSeconds += CFAbsoluteTimeGetCurrent() - t0
        state.children = new
        state.segments = segments
        state.ops = ops
        state.summary = summary
        return true
    }

    /// Joins a rebuild of fewer than `mergeItems` estimated items with a neighbouring leaves segment.
    private static func mergeSmallRebuilds(_ steps: [Step], old: [Segment]) -> [Step] {
        func small(_ r: Range<Int>) -> Bool { r.count * 2 < mergeItems }
        var out: [Step] = []
        for step in steps {
            out.append(step)
            guard out.count >= 2 else { continue }
            switch (out[out.count - 2], out[out.count - 1]) {
            case (.reuse(let j, let a), .rebuild(let b)) where small(b) && old[j].summary.items + b.count * 2 <= segmentItems,
                 (.rebuild(let a), .reuse(let j, let b)) where small(a) && old[j].summary.items + a.count * 2 <= segmentItems:
                out.removeLast(2)
                if case .rebuild(let before)? = out.last, before.upperBound == a.lowerBound {
                    out.removeLast()
                    out.append(.rebuild(before.lowerBound..<b.upperBound))
                } else {
                    out.append(.rebuild(a.lowerBound..<b.upperBound))
                }
            default: break
            }
        }
        return out
    }

    /// Whether `node` has at least `limit` descendants (stops counting there).
    private static func reaches(_ node: Node, _ limit: Int) -> Bool {
        var n = 0
        func walk(_ node: Node) -> Bool {
            guard case .group(let g) = node.content else { return false }
            n += g.children.count
            if n >= limit { return true }
            for child in g.children where child.isGroup { if walk(child) { return true } }
            return false
        }
        return walk(node)
    }

    /// Whether any of `nodes` or their descendants has one of `ids`.
    private static func containsAny(_ nodes: ArraySlice<Node>, _ ids: Set<NodeID>) -> Bool {
        for node in nodes {
            if ids.contains(node.id) { return true }
            if case .group(let g) = node.content, containsAny(g.children[...], ids) { return true }
        }
        return false
    }

    // MARK: Nested groups

    /// The segment for a large group: its own container wrapped in its clip, or composited as a layer.
    private func updateNested(_ node: Node, context: BuildContext, previous: Segment?) -> Segment {
        let prior = previous?.nested
        if let previous, let prior, prior.node == node, prior.context == context, dirty.isEmpty,
           !(resetChains && previous.summary.usesChains) {
            return previous
        }
        counts.visitedNodes += 1
        guard case .group(let g) = node.content else {
            // The ID now names a node that is not a group: build it as a one-node leaves segment.
            let batch = SegmentBatch(builder: self)
            var drafts: [Draft] = []
            var usesChains = false
            visit(node, chain: context.chain, depth: context.depth, dim: context.dim, included: context.included,
                  into: &drafts, batch: batch, usesChains: &usesChains)
            batch.resolveGeometry()
            counts.rebuiltSegments += 1
            return batch.makeSegment(SegmentBatch.Pending(drafts: drafts, count: 1, items: drafts.count, usesChains: usesChains,
                                                          requests: 0..<batch.requestCount))
        }
        let keep = prior?.node.id == node.id ? prior?.inner : nil
        let included = context.included || (request.only?.contains(node.id) ?? true)
        guard node.isVisible, !request.hidden.contains(node.id), included || selectionAncestors.contains(node.id) else {
            let state = NestedState(node: node, context: context, innerContext: context, inner: keep ?? ContainerState())
            return Segment(kind: .nested(state), count: 1, ops: [], summary: OpsSummary())
        }
        var chain = context.chain
        if request.live[node.id] != nil { chain = cache.chain(chain, appending: node.id, live: request.live) }
        let (own, children) = dims(node, context.dim)
        let isolate = !request.outlineMode && (node.opacity < 1 || node.blendMode != .normal || !node.appearance.effects.isEmpty)
        let overflow = !request.outlineMode && context.depth >= StencilStates.maxClipDepth && g.isClipGroup
        let asLayer = isolate || overflow
        let base = asLayer ? 0 : context.depth
        let clip = g.isClipGroup && !request.outlineMode ? g.children.last : nil
        let innerContext = BuildContext(chain: chain, depth: base + (clip == nil ? 0 : 1),
                                        dim: asLayer ? (children == nil ? nil : 1) : children, included: included)
        let inner = prior?.innerContext == innerContext ? keep ?? ContainerState() : ContainerState()
        update(inner, children: clip == nil ? g.children : Array(g.children.dropLast()), context: innerContext)

        var ops = inner.ops
        var summary = inner.summary
        if chain != 0 { summary.usesChains = true }
        var pinned: [FlatShape] = []
        if let clip {
            var clipChain = chain
            if request.live[clip.id] != nil { clipChain = cache.chain(chain, appending: clip.id, live: request.live) }
            let batch = SegmentBatch(builder: self)
            let geometry = batch.outlineGeometry(clip)
            batch.resolveGeometry()
            let (chunk, clipSummary) = batch.clipChunk(geometry, rule: clip.pathContent?.fillRule ?? .nonZero, chain: clipChain, depth: base)
            pinned = batch.shapes.compactMap { $0 }
            let slot = cache.slotOfChain[clipChain]
            ops = [.clipPush(chunk, slot: slot, depth: base, skip: ops.count + 1)] + ops + [.clipPop(chunk, slot: slot, depth: base)]
            summary.slots.insert(slot)
            summary.chunks += clipSummary.chunks; summary.points += clipSummary.points; summary.gpuBytes += clipSummary.gpuBytes
            if clipChain != 0 { summary.usesChains = true }
        }
        if asLayer, !ops.isEmpty {
            let slot = cache.slotOfChain[chain]
            let effects = isolate ? node.appearance.effects : []
            let reach = effects.reduce(0) { $0 + $1.reach }
            let bounds = summary.slots == [slot] ? summary.sceneBounds?.insetBy(dx: -reach - margin, dy: -reach - margin) : nil
            let item = LayerItem(id: node.id, revision: node.revision,
                                 scene: LayerScene(ops: ops, bounds: summary.sceneBounds, nodeCount: summary.nodes),
                                 opacity: (isolate ? node.opacity : 1) * (children == nil ? 1 : own),
                                 blendMode: isolate ? node.blendMode : .normal, effects: effects, bounds: bounds)
            ops = [.layer(item, slot: slot, depth: context.depth)]
            summary.bounds = bounds ?? .null
            summary.unbounded = bounds == nil
            summary.slots.insert(slot)
            summary.items += 1
        }
        let state = NestedState(node: node, context: context, innerContext: innerContext, inner: inner)
        return Segment(kind: .nested(state), count: 1, ops: ops, summary: summary, shapes: pinned)
    }

    /// The isolation-mode opacity of a node itself and of its children (nil on the path to the isolated group).
    private func dims(_ node: Node, _ dim: Double?) -> (own: Double, children: Double?) {
        if let dim { return (dim, dim) }
        if node.id == request.isolatedGroup { return (1, 1) }
        if isolatedAncestors.contains(node.id) { return (1, nil) }
        return (SceneRequest.isolationDim, SceneRequest.isolationDim)
    }

    // MARK: Traversal

    /// Visits a node in paint order. `dim` is the isolation-mode opacity factor still to apply, or nil while
    /// on the path down to the isolated group.
    func visit(_ node: Node, chain: Int, depth: Int, dim: Double?, included: Bool, into drafts: inout [Draft],
               batch: SegmentBatch, usesChains: inout Bool) {
        counts.visitedNodes += 1
        guard node.isVisible, !request.hidden.contains(node.id) else { return }
        let included = included || (request.only?.contains(node.id) ?? true)
        // Ancestors supply compositing and clipping without including unselected siblings.
        guard included || selectionAncestors.contains(node.id) else { return }
        var chain = chain
        if request.live[node.id] != nil { chain = cache.chain(chain, appending: node.id, live: request.live) }
        if chain != 0 { usesChains = true }
        let (own, children) = dims(node, dim)

        let isolate = !request.outlineMode && (node.opacity < 1 || node.blendMode != .normal || !node.appearance.effects.isEmpty)
        let overflow = !request.outlineMode && depth >= StencilStates.maxClipDepth && needsClip(node)
        if isolate || overflow {
            // Dimming applies to the composite unless the isolated group is inside.
            let factor = children == nil ? 1 : own
            let draft = LayerDraft(id: node.id, revision: node.revision, opacity: (isolate ? node.opacity : 1) * factor,
                                   blend: isolate ? node.blendMode : .normal, effects: isolate ? node.appearance.effects : [], chain: chain)
            emit(node, chain: chain, depth: 0, own: 1, children: children == nil ? nil : 1, included: included, into: &draft.drafts, batch: batch, usesChains: &usesChains)
            drafts.append(.layer(draft, depth: depth))
            return
        }
        emit(node, chain: chain, depth: depth, own: own, children: children, included: included, into: &drafts, batch: batch, usesChains: &usesChains)
    }

    private func needsClip(_ node: Node) -> Bool {
        switch node.content {
        case .group(let g): return g.isClipGroup
        case .path, .text: return node.appearance.strokes.contains { $0.isVisible && $0.width > 0 && $0.alignment != .center }
        case .image: return false
        }
    }

    private func emit(_ node: Node, chain: Int, depth: Int, own: Double, children: Double?, included: Bool,
                      into drafts: inout [Draft], batch: SegmentBatch, usesChains: inout Bool) {
        // Keep path, stroke and text temporaries out of every ancestor's stack frame.
        guard let g = node.group else {
            emitLeaf(node, chain: chain, depth: depth, own: own, into: &drafts, batch: batch)
            return
        }
        if g.isClipGroup, !request.outlineMode, let clip = g.children.last {
            var clipChain = chain
            if request.live[clip.id] != nil { clipChain = cache.chain(chain, appending: clip.id, live: request.live); usesChains = true }
            let rule = clip.pathContent?.fillRule ?? .nonZero
            drafts.append(.clipPush(geometry: batch.outlineGeometry(clip), rule: rule, chain: clipChain, depth: depth))
            for child in g.children.dropLast() {
                visit(child, chain: chain, depth: depth + 1, dim: children, included: included, into: &drafts, batch: batch, usesChains: &usesChains)
            }
            drafts.append(.clipPop)
        } else {
            for child in g.children {
                visit(child, chain: chain, depth: depth, dim: children, included: included, into: &drafts, batch: batch, usesChains: &usesChains)
            }
        }
    }

    private func emitLeaf(_ node: Node, chain: Int, depth: Int, own: Double,
                          into drafts: inout [Draft], batch: SegmentBatch) {
        switch node.content {
        case .path, .text:
            if request.outlineMode {
                drafts.append(.hairline(geometry: batch.outlineGeometry(node), chain: chain))
                return
            }
            var primary = true
            for (t, target) in PaintTarget.targets(of: node).enumerated() {
                var fillGeometry: Int?
                func fill() -> Int {
                    if let fillGeometry { return fillGeometry }
                    let g = batch.geometry(node, part: GeometryStore.Key.fill(target: t)) { .path(target.path) }
                    fillGeometry = g
                    return g
                }
                for (index, f) in target.appearance.fills.enumerated() where f.isVisible && f.opacity > 0 {
                    drafts.append(.path(batch.addDraft(PathDraft(geometry: fill(), rule: target.rule, paint: f.paint, opacity: f.opacity * own,
                                                                 blend: f.blendMode, chain: chain, depth: depth, variant: index, primary: primary))))
                    primary = false
                }
                for (s, stroke) in target.appearance.strokes.enumerated() where stroke.isVisible && stroke.width > 0 && stroke.opacity > 0 {
                    let part = GeometryStore.Key.stroke(target: t, stroke: s)
                    let g = batch.geometry(node, part: part) { .stroke(target.path, stroke) }
                    var item = PathDraft(geometry: g, rule: .nonZero, paint: stroke.paint, opacity: stroke.opacity * own,
                                         blend: stroke.blendMode, chain: chain, depth: depth, variant: 10_000 + s, primary: primary)
                    primary = false
                    switch stroke.alignment {
                    case .center:
                        drafts.append(.path(batch.addDraft(item)))
                    case .inside, .outside:
                        // Inside paints where the fill is (depth + 1); outside where it is not (depth).
                        if stroke.alignment == .inside { item.depth = depth + 1 }
                        drafts.append(.clipPush(geometry: fill(), rule: target.rule, chain: chain, depth: depth))
                        drafts.append(.path(batch.addDraft(item)))
                        drafts.append(.clipPop)
                    }
                }
            }
        case .image(let i):
            if request.outlineMode {
                drafts.append(.hairline(geometry: batch.outlineGeometry(node), chain: chain))
                return
            }
            guard request.document.assets[i.asset] != nil else { return }
            let box = CGRect(origin: .zero, size: i.size).applying(i.transform)
            drafts.append(.image(ImageItem(asset: i.asset, transform: i.transform, size: i.size, opacity: own, bounds: box),
                                 chain: chain, depth: depth))
        case .group: break
        }
    }
}
