// The retained scene: document artwork turned into GPU-resident batches and drawn every frame by
// `SceneEncoder` with only per-chunk transforms changing. `SceneBuilder` keeps it up to date through a
// `SceneCache`, rebuilding only the segments whose nodes changed.
import CoreGraphics
import Foundation
import Metal
import simd
import VectaCore

/// Items that share one stencil draw and one cover draw. Their cover rectangles never overlap, so their
/// winding counts stay separate and their paint order does not matter.
final class PathChunk: @unchecked Sendable {
    let buffer: any MTLBuffer
    /// Per-paint boundaries in a full chunk. Views into the same buffer need no index of their own.
    struct Member {
        let id: NodeID
        let pointEnd: Int32
        let triangles: Int32
        let primary: Bool
    }
    let members: [Member]
    let firstPoint: Int
    let pointCount: Int
    let coverOffset: Int
    let itemCount: Int
    /// Document-space point the chunk's Float coordinates are relative to.
    let origin: CGPoint
    /// Union of the items' cover rectangles, document space.
    let bounds: CGRect
    let rule: FillRule
    /// Some item uses a blend mode other than normal (programmable blending).
    let programmable: Bool
    let triangles: Int
    /// Objects whose first painted item is in this chunk (each drawn object is counted in exactly one chunk).
    let nodeCount: Int
    let rampFailure: Error?
    let leases: [RampLease]
    // The encoder or its paint worker owns this variant exclusively until preparation completes.
    weak var proofOwner: PaintProof?
    var proofPaint: (any MTLBuffer)?

    init(buffer: any MTLBuffer, pointCount: Int, coverOffset: Int, itemCount: Int, origin: CGPoint, bounds: CGRect,
         rule: FillRule, programmable: Bool, triangles: Int, nodeCount: Int, leases: [RampLease],
         members: [Member] = [], firstPoint: Int = 0) {
        self.members = members
        self.firstPoint = firstPoint
        rampFailure = leases.lazy.compactMap { lease -> Error? in
            if case .failure(let error) = lease.ordinary { return error }
            return nil
        }.first
        self.buffer = buffer; self.pointCount = pointCount; self.coverOffset = coverOffset; self.itemCount = itemCount
        self.origin = origin; self.bounds = bounds; self.rule = rule; self.programmable = programmable
        self.triangles = triangles; self.nodeCount = nodeCount; self.leases = leases
    }
}

/// Polylines drawn as constant-width lines (outline mode).
final class HairlineChunk: @unchecked Sendable {
    let buffer: any MTLBuffer
    let pointCount: Int
    let origin: CGPoint
    let bounds: CGRect
    let nodeCount: Int
    init(buffer: any MTLBuffer, pointCount: Int, origin: CGPoint, bounds: CGRect, nodeCount: Int) {
        self.buffer = buffer; self.pointCount = pointCount; self.origin = origin; self.bounds = bounds; self.nodeCount = nodeCount
    }
}

/// A placed image.
struct ImageItem: Sendable {
    var asset: AssetID
    /// Maps the image's (0, 0, size) box into document space.
    var transform: CGAffineTransform
    var size: CGSize
    var opacity: Double
    var bounds: CGRect
}

/// A node drawn into its own texture and composited once: group opacity, blend modes, effects.
final class LayerItem: @unchecked Sendable {
    let id: NodeID
    let revision: UInt64
    let scene: LayerScene
    let opacity: Double
    let blendMode: BlendMode
    let effects: [Effect]
    /// Document-space bounds of the content plus effect reach, or nil when the content moves on its own
    /// (a live transform inside), which the encoder then measures per frame.
    let bounds: CGRect?

    init(id: NodeID, revision: UInt64, scene: LayerScene, opacity: Double, blendMode: BlendMode, effects: [Effect], bounds: CGRect?) {
        self.id = id; self.revision = revision; self.scene = scene; self.opacity = opacity
        self.blendMode = blendMode; self.effects = effects; self.bounds = bounds
    }

    /// Effect reach in document points.
    var reach: Double { effects.reduce(0) { $0 + $1.reach } }
}

/// One step of drawing a layer scene. `slot` selects the live-transform class, `depth` the clip depth.
enum SceneOp: @unchecked Sendable {
    case paths(PathChunk, slot: Int, depth: Int)
    /// Pushes the clip at `depth` to `depth + 1`. The matching pop is `skip` ops further on, so a scene built
    /// from concatenated segments needs no index fixing; a nil chunk is an empty clip that hides everything up
    /// to its pop.
    case clipPush(PathChunk?, slot: Int, depth: Int, skip: Int)
    case clipPop(PathChunk?, slot: Int, depth: Int)
    case image(ImageItem, slot: Int, depth: Int)
    case layer(LayerItem, slot: Int, depth: Int)
    case hairlines(HairlineChunk, slot: Int)
}

/// The ops of one render pass: the root artwork or one isolated layer.
final class LayerScene: @unchecked Sendable {
    let ops: [SceneOp]
    /// Union of the ops' document-space bounds when every op shares the layer's own slot.
    let bounds: CGRect?
    /// Objects drawn by the ops (leaf objects: paths, text and images).
    let nodeCount: Int
    init(ops: [SceneOp], bounds: CGRect?, nodeCount: Int) { self.ops = ops; self.bounds = bounds; self.nodeCount = nodeCount }
}

/// Counts from a build, for stats, tests and benchmarks.
struct SceneCounts: Sendable {
    /// Painted items (fills, strokes, images, layers) in the scene.
    var items = 0
    var chunks = 0
    /// Chunks carried over from the previous build (whole segments or unchanged chunks of rebuilt ones).
    var reusedChunks = 0
    /// Chunks this build made.
    var builtChunks = 0
    var points = 0
    var gpuBytes = 0
    /// Shapes flattened by this build (geometry-cache misses).
    var flattened = 0
    /// Segments in the scene, and how many this build made rather than reused.
    var segments = 0
    var rebuiltSegments = 0
    /// Segments that kept their buffers and replaced just a sparse set of siblings.
    var patchedSegments = 0
    /// Nodes this build walked to make drafts (unchanged segments are not walked).
    var visitedNodes = 0
    var buildMilliseconds = 0.0
    var traverseMilliseconds = 0.0
    var flattenMilliseconds = 0.0
    var assembleMilliseconds = 0.0
}

/// A built scene.
final class Scene: @unchecked Sendable {
    let root: LayerScene
    /// Live-transform chains (node IDs, outermost first); chain 0 is the empty chain.
    let chains: [[NodeID]]
    /// The slot of each chain. Chains whose transforms were equal when they were made share a slot and are
    /// batched together; the encoder checks they still are.
    let slotOfChain: [Int]
    let slotCount: Int
    let bucket: Int
    let request: SceneRequest
    let counts: SceneCounts

    init(root: LayerScene, chains: [[NodeID]], slotOfChain: [Int], slotCount: Int, bucket: Int, request: SceneRequest,
         counts: SceneCounts) {
        self.root = root; self.chains = chains; self.slotOfChain = slotOfChain; self.slotCount = slotCount
        self.bucket = bucket; self.request = request; self.counts = counts
    }

    /// The document → document transform of every slot for these live transforms, or nil when chains that
    /// share a slot no longer move together (the scene must be rebuilt).
    func slotTransforms(live: [NodeID: CGAffineTransform]) -> [CGAffineTransform]? {
        var out = [CGAffineTransform?](repeating: nil, count: slotCount)
        for (c, chain) in chains.enumerated() {
            let t = composedTransform(chain, live: live)
            let slot = slotOfChain[c]
            if let existing = out[slot] {
                if existing != t { return nil }
            } else {
                out[slot] = t
            }
        }
        return out.map { $0 ?? .identity }
    }
}

/// Identifies a chunk by its content so an unchanged chunk survives a rebuild of its segment.
struct ChunkKey: Hashable, Sendable {
    var a: Int
    var b: Int
    var count: Int
}

/// What the scene is built from.
struct SceneRequest: @unchecked Sendable {
    var document: Document
    var bucket: Int
    var only: Set<NodeID>? = nil
    var hidden: Set<NodeID> = []
    var live: [NodeID: CGAffineTransform] = [:]
    var outlineMode = false
    var isolatedGroup: NodeID? = nil
    /// Drop objects too small to see at the bucket's scale (the canvas does; exports never do).
    var skipSubpixel = false
    /// The document's colour engine: gradients whose stops carry ink values are ramped through it. Nil when
    /// the document's profiles do not resolve (ramps then blend the stops' previews).
    var engine: ColorEngine? = nil

    /// Opacity multiplier for artwork outside the isolated group.
    static let isolationDim = 0.35

    /// Whether a scene built for `other` draws the same artwork as one built for this request, live
    /// transform values aside. Layers' children are compared by identity (the same array storage), which
    /// costs nothing on large documents; children that are equal but were copied report a difference, and the
    /// incremental build that follows finds nothing to rebuild.
    func sameArtwork(as other: SceneRequest) -> Bool {
        bucket == other.bucket && outlineMode == other.outlineMode && isolatedGroup == other.isolatedGroup
            && skipSubpixel == other.skipSubpixel && only == other.only && hidden == other.hidden
            && Set(live.keys) == Set(other.live.keys) && Self.sameLayers(document.layers, other.document.layers)
            && document.assets.keys == other.document.assets.keys && engine?.settings == other.engine?.settings
    }

    private static func sameLayers(_ a: [Layer], _ b: [Layer]) -> Bool {
        guard a.count == b.count else { return false }
        for (x, y) in zip(a, b) {
            guard x.id == y.id, x.isVisible == y.isVisible, x.opacity == y.opacity, x.children.count == y.children.count,
                  sameStorage(x.children[...], y.children[...]) else { return false }
        }
        return true
    }

    /// Whether two runs of nodes hold the same node storage in the same order (so they are equal), compared
    /// as raw references without touching the nodes.
    static func sameStorage(_ a: ArraySlice<Node>, _ b: ArraySlice<Node>) -> Bool {
        guard a.count == b.count else { return false }
        guard MemoryLayout<Node>.size == MemoryLayout<Node>.stride, !a.isEmpty else { return a.isEmpty }
        return a.withUnsafeBytes { x in b.withUnsafeBytes { y in
            x.baseAddress == y.baseAddress || memcmp(x.baseAddress!, y.baseAddress!, x.count) == 0
        } }
    }
}
