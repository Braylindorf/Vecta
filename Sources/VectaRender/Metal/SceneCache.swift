// What a canvas keeps between scene builds so an edit rebuilds only what it touched.
//
// Every container (a document layer, or a group large enough to be worth tracking on its own) remembers the
// children it was built from and splits them into segments: runs of siblings built together into ops and
// chunks, and nested containers for large groups. The next build walks the new children array against the
// old one comparing `Node`s (identity first, then `id` + `revision`): a segment whose children are all
// unchanged keeps its ops without its nodes being visited, and only the runs that changed are rebuilt.
import CoreGraphics
import Foundation
import VectaCore

/// Build options that, when changed, invalidate everything a `SceneCache` holds.
struct SceneOptions: Equatable {
    var bucket: Int
    var only: Set<NodeID>?
    var outlineMode: Bool
    var isolatedGroup: NodeID?
    var skipSubpixel: Bool
    var colorSettings: ColorSettings?

    init(_ r: SceneRequest) {
        bucket = r.bucket; only = r.only; outlineMode = r.outlineMode; isolatedGroup = r.isolatedGroup
        skipSubpixel = r.skipSubpixel; colorSettings = r.engine?.settings
    }
}

/// The inherited state a container's children are built in.
struct BuildContext: Equatable {
    /// Live-transform chain.
    var chain: Int
    /// Clip depth.
    var depth: Int
    /// Isolation-mode opacity factor still to apply, or nil on the path down to the isolated group.
    var dim: Double?
    /// Whether the children are drawn when the build is limited to some nodes (`SceneRequest.only`).
    var included: Bool
}

/// Totals of a run of ops, combined as segments are concatenated.
struct OpsSummary {
    var bounds = CGRect.null
    var unbounded = false
    var slots = Set<Int>()
    var usesChains = false
    var items = 0
    var nodes = 0
    var chunks = 0
    var points = 0
    var gpuBytes = 0
    /// Leaves segments, nested containers' included.
    var segments = 0

    mutating func add(_ o: OpsSummary) {
        bounds = bounds.unionIgnoringNull(o.bounds)
        unbounded = unbounded || o.unbounded
        slots.formUnion(o.slots)
        usesChains = usesChains || o.usesChains
        items += o.items; nodes += o.nodes; chunks += o.chunks; points += o.points; gpuBytes += o.gpuBytes; segments += o.segments
    }

    /// The bounds a layer scene reports: nil when something is unbounded or nothing is drawn.
    var sceneBounds: CGRect? { unbounded || bounds.isNull ? nil : bounds }
}

/// The ops one build made for a run of siblings. Immutable; reused while those siblings are unchanged.
final class Segment {
    enum Kind {
        /// Consecutive siblings visited together; their items share levels and chunks.
        case leaves
        /// One large group, tracked as a container of its own.
        case nested(NestedState)
    }

    let kind: Kind
    /// Siblings covered.
    let count: Int
    let ops: [SceneOp]
    let summary: OpsSummary
    /// Path chunks made for this segment, offered by content to the build that replaces it.
    let chunks: [ChunkKey: PathChunk]
    /// The flattened shapes the segment's chunks were made from. Holding them keeps them in the geometry
    /// cache (it only evicts shapes nothing else holds), so rebuilding the segment never re-flattens them.
    let shapes: [FlatShape]
    /// At most one original segment is pinned. A later patch always starts from that same base.
    let patch: (base: Segment, revisions: [Int: UInt64])?

    init(kind: Kind, count: Int, ops: [SceneOp], summary: OpsSummary, chunks: [ChunkKey: PathChunk] = [:], shapes: [FlatShape] = [],
         patch: (base: Segment, revisions: [Int: UInt64])? = nil) {
        self.patch = patch
        self.kind = kind; self.count = count; self.ops = ops; self.summary = summary; self.chunks = chunks; self.shapes = shapes
    }

    var nested: NestedState? { if case .nested(let n) = kind { n } else { nil } }
}

/// A large group's own container and the node and context it was built from.
final class NestedState {
    let node: Node
    let context: BuildContext
    /// The context its children were built in (differs from `context` for clip groups and isolated groups).
    let innerContext: BuildContext
    let inner: ContainerState
    init(node: Node, context: BuildContext, innerContext: BuildContext, inner: ContainerState) {
        self.node = node; self.context = context; self.innerContext = innerContext; self.inner = inner
    }
}

/// A list of siblings and the segments last built from it.
final class ContainerState {
    var children: [Node] = []
    var segments: [Segment] = []
    /// The segments' ops, concatenated.
    var ops: [SceneOp] = []
    var summary = OpsSummary()
    /// Changes whenever a segment is rebuilt (the layer-texture key of a translucent document layer).
    var revision: UInt64 = 0
}

/// Everything one canvas keeps between builds at one scale bucket. Builds lock it, so a background build and
/// a main-thread build never share it at once.
final class SceneCache: @unchecked Sendable {
    let lock = NSLock()
    var options: SceneOptions?
    /// Live-transform and hidden nodes of the last build: a change to either rebuilds the segments that
    /// hold the nodes concerned.
    var live: Set<NodeID> = []
    var hidden: Set<NodeID> = []
    var chains: [[NodeID]] = [[]]
    var chainIndex: [[NodeID]: Int] = [[]: 0]
    var slotOfChain: [Int] = [0]
    /// The transform each slot had when its first chain was made.
    var slotTransforms: [CGAffineTransform] = [.identity]
    /// Document layers by ID.
    var layers: [NodeID: ContainerState] = [:]
    private var revisions: UInt64 = 0
    var compactPatches = false

    /// Snapshot flat containers for a worker. Immutable buffers are shared, mutable container state
    /// never is. A busy cache or a mutable nested container can wait for a regular scene rebuild.
    func compactingCopy() -> SceneCache? {
        guard lock.try() else { return nil }
        defer { lock.unlock() }
        guard hidden.isEmpty, live.isEmpty else { return nil }
        let copy = SceneCache()
        copy.options = options
        copy.revisions = revisions
        copy.compactPatches = true
        for (id, state) in layers {
            guard state.segments.allSatisfy({ $0.nested == nil }) else { return nil }
            let layer = ContainerState()
            layer.children = state.children
            layer.segments = state.segments
            layer.ops = state.ops
            layer.summary = state.summary
            layer.revision = state.revision
            copy.layers[id] = layer
        }
        return copy
    }

    func nextRevision() -> UInt64 { revisions &+= 1; return revisions }

    /// Forgets everything except the revision counter.
    func reset() {
        options = nil
        live = []; hidden = []
        resetChains()
        layers = [:]
    }

    func resetChains() {
        chains = [[]]; chainIndex = [[]: 0]; slotOfChain = [0]; slotTransforms = [.identity]
    }

    /// The chain extending `parent` with `id`, made (and given a slot) if new. Live chains never share slot 0,
    /// so the rest of the artwork is not rebuilt when a drag starts from the identity transform.
    func chain(_ parent: Int, appending id: NodeID, live: [NodeID: CGAffineTransform]) -> Int {
        let chain = chains[parent] + [id]
        if let i = chainIndex[chain] { return i }
        chains.append(chain)
        chainIndex[chain] = chains.count - 1
        let t = composedTransform(chain, live: live)
        if let slot = slotTransforms.indices.dropFirst().first(where: { slotTransforms[$0] == t }) {
            slotOfChain.append(slot)
        } else {
            slotTransforms.append(t)
            slotOfChain.append(slotTransforms.count - 1)
        }
        return chains.count - 1
    }

    /// Brings each slot's transform up to date. False when chains that share a slot no longer move together
    /// (their segments must be rebuilt).
    func refreshSlots(live: [NodeID: CGAffineTransform]) -> Bool {
        var current = [CGAffineTransform?](repeating: nil, count: slotTransforms.count)
        current[0] = .identity
        for (c, chain) in chains.enumerated() where c > 0 {
            let t = composedTransform(chain, live: live)
            let slot = slotOfChain[c]
            if let existing = current[slot] {
                if existing != t { return false }
            } else {
                current[slot] = t
            }
        }
        slotTransforms = current.map { $0 ?? .identity }
        return true
    }
}
