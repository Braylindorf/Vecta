// Flattened geometry and its cache. Fills and stroke outlines become polylines once per (node, revision, scale
// bucket); pan, zoom within a bucket and edits to other nodes reuse them.
import CoreGraphics
import Foundation
import simd
import VectaCore

/// Polylines of one shape in Float, relative to `origin` (document space) so precision does not depend on
/// where the shape sits in the document.
final class FlatShape: @unchecked Sendable {
    let origin: CGPoint
    let points: [SIMD2<Float>]
    /// Index of each contour's first point; a contour runs to the next start (or the end).
    let starts: [Int32]
    let closed: [Bool]
    /// Exact bounds of the points, document space.
    let bounds: CGRect
    /// Triangles the stencil fan of every contour with three or more points needs.
    let fanTriangles: Int

    var contourCount: Int { starts.count }
    func contourRange(_ i: Int) -> Range<Int> {
        Int(starts[i])..<(i + 1 < starts.count ? Int(starts[i + 1]) : points.count)
    }
    var byteSize: Int { points.count * 8 + starts.count * 5 + 96 }

    /// Nil when no contour has at least two points.
    init?(_ polylines: [Polyline]) {
        var minX = Double.infinity, minY = Double.infinity, maxX = -Double.infinity, maxY = -Double.infinity
        var total = 0
        for line in polylines where line.points.count >= 2 {
            total += line.points.count
            for p in line.points {
                minX = min(minX, p.x); maxX = max(maxX, p.x); minY = min(minY, p.y); maxY = max(maxY, p.y)
            }
        }
        guard total > 0, minX.isFinite, minY.isFinite, maxX.isFinite, maxY.isFinite else { return nil }
        let origin = CGPoint(x: (minX + maxX) / 2, y: (minY + maxY) / 2)
        var points: [SIMD2<Float>] = []
        points.reserveCapacity(total)
        var starts: [Int32] = [], closed: [Bool] = []
        var triangles = 0
        for line in polylines where line.points.count >= 2 {
            starts.append(Int32(points.count))
            closed.append(line.isClosed)
            for p in line.points { points.append(SIMD2(Float(p.x - origin.x), Float(p.y - origin.y))) }
            if line.points.count >= 3 { triangles += line.points.count - 2 }
        }
        self.origin = origin
        self.points = points
        self.starts = starts
        self.closed = closed
        self.bounds = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        self.fanTriangles = triangles
    }
}

/// Scale buckets: geometry is flattened for the next power of two at or above the device scale, so it stays
/// within `devicePixelTolerance` of the curve at every zoom inside the bucket.
enum FlattenBucket {
    static let devicePixelTolerance = 0.2
    static let range = -12...12

    static func bucket(forScale scale: Double) -> Int {
        guard scale.isFinite, scale > 0 else { return 0 }
        return clamp(Int(log2(scale).rounded(.up)), range.lowerBound, range.upperBound)
    }
    static func scale(_ bucket: Int) -> Double { pow(2, Double(bucket)) }
    /// Document-space flattening tolerance.
    static func tolerance(_ bucket: Int) -> Double { devicePixelTolerance / scale(bucket) }
}

/// What a node paints: a path with a fill rule and the appearance that paints it. Text with per-run fills
/// becomes one target per run, exactly as `QuartzRenderer` paints it.
struct PaintTarget {
    var path: VectorPath
    var rule: FillRule
    var appearance: Appearance

    static func targets(of node: Node) -> [PaintTarget] {
        switch node.content {
        case .path(let p): return [PaintTarget(path: p.path, rule: p.fillRule, appearance: node.appearance)]
        case .text(let t):
            let layout = TextLayout.cached(for: t)
            if t.runs.contains(where: { $0.style.fill != nil }) {
                return t.runs.indices.compactMap { i in
                    guard i < layout.runOutlines.count else { return nil }
                    var appearance = node.appearance
                    if let fill = t.runs[i].style.fill { appearance.fills = [Fill(fill)] }
                    return PaintTarget(path: layout.runOutlines[i], rule: .nonZero, appearance: appearance)
                }
            }
            return [PaintTarget(path: layout.outlines, rule: .nonZero, appearance: node.appearance)]
        case .group, .image: return []
        }
    }

    /// The closed outline a stroke paints (non-zero), arrowheads included. Inside and outside strokes are
    /// stroked at twice the width and clipped to the fill or its complement by the caller.
    static func strokeOutline(of path: VectorPath, _ stroke: Stroke) -> VectorPath {
        var geometry = stroke.geometry
        if stroke.alignment != .center { geometry.width *= 2 }
        var outline = path.stroked(geometry)
        for arrow in Arrowheads.paths(for: path, stroke: stroke) { outline = outline + arrow }
        return outline
    }
}

/// Caches flattened shapes. Thread-safe; computing happens outside the lock.
final class GeometryStore: @unchecked Sendable {
    struct Key: Hashable, Sendable {
        var id: NodeID
        var revision: UInt64
        var bucket: Int8
        var part: UInt32

        static func fill(target: Int) -> UInt32 { UInt32(target & 0xFFF) }
        static func stroke(target: Int, stroke: Int) -> UInt32 { 0x1000_0000 | UInt32(target & 0xFFF) << 12 | UInt32(stroke & 0xFFF) }
        static let outline: UInt32 = 0x2000_0000
    }

    enum Lookup { case missing, found(FlatShape?) }

    private final class Entry {
        var shape: FlatShape?
        var generation: Int
        init(_ shape: FlatShape?, _ generation: Int) { self.shape = shape; self.generation = generation }
    }

    private let lock = NSLock()
    private var shapes: [Key: Entry] = [:]
    // Dictionary indices don't survive removal. Walk the keys backwards in bounded batches so
    // lookups and inserts can run between batches without copying the dictionary.
    private var keys: [Key] = []
    private let evictionQueue: DispatchQueue
    private var sweep: (oldest: Int, remaining: Int)?
    private var nextOldest: Int?
    private var generation = 0
    private var bytes = 0
    /// Bytes inserted since the last eviction pass, and whether one was asked for.
    private var inserted = 0
    private var evictionRequested = false
    /// Above this many bytes of flattened geometry, entries unused by recent builds are dropped.
    static let budget = 384 << 20

    init(evictionQueue: DispatchQueue = DispatchQueue(label: "Vecta geometry eviction", qos: .utility)) {
        self.evictionQueue = evictionQueue
    }

    /// Looks up many keys under one lock, marking hits as used by the current build.
    func lookup(_ keys: [Key]) -> [Lookup] {
        lock.lock(); defer { lock.unlock() }
        return keys.map { key in
            guard let entry = shapes[key] else { return .missing }
            entry.generation = generation
            return .found(entry.shape)
        }
    }

    func insert(_ results: [(Key, FlatShape?)]) {
        lock.lock(); defer { lock.unlock() }
        for (key, shape) in results {
            if let old = shapes.updateValue(Entry(shape, generation), forKey: key) {
                bytes -= old.shape?.byteSize ?? 0
            } else {
                keys.append(key)
            }
            bytes += shape?.byteSize ?? 0
            inserted += shape?.byteSize ?? 0
        }
    }

    /// Start a build without sweeping old scale buckets on the input thread. Keep the last two builds
    /// and any shapes held by scene segments. Multiple requests during a pass need just one follow-up.
    func beginGeneration() {
        lock.lock(); defer { lock.unlock() }
        generation += 1
        guard evictionRequested || bytes > Self.budget || inserted > max(16 << 20, bytes / 4) else { return }
        evictionRequested = false
        inserted = 0
        guard generation > 2, !keys.isEmpty else { return }
        if sweep != nil {
            nextOldest = generation - 2
            return
        }
        sweep = (generation - 2, keys.count)
        evictionQueue.async { [weak self] in
            while self?.evictBatch() == true {}
        }
    }

    /// Newly inserted keys and survivors already examined may move into the cleared slot.
    /// Both are safe to skip until the next pass. Recheck recency and ownership under the lock.
    private func evictBatch() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let pass = sweep else { return false }
        let lower = max(0, pass.remaining - 256)
        for i in (lower..<pass.remaining).reversed() {
            let key = keys[i]
            guard let entry = shapes[key], entry.generation < pass.oldest,
                  entry.shape == nil || isKnownUniquelyReferenced(&entry.shape) else { continue }
            bytes -= entry.shape?.byteSize ?? 0
            shapes[key] = nil
            keys.swapAt(i, keys.count - 1)
            keys.removeLast()
        }
        if lower > 0 {
            sweep = (pass.oldest, lower)
        } else if let nextOldest {
            sweep = (nextOldest, keys.count)
            self.nextOldest = nil
        } else {
            sweep = nil
        }
        return sweep != nil
    }

    /// Makes the next build run an eviction pass (a scale bucket's scene was dropped).
    func requestEviction() {
        lock.lock(); defer { lock.unlock() }
        evictionRequested = true
    }

    func removeAll() {
        lock.lock(); defer { lock.unlock() }
        shapes.removeAll()
        keys.removeAll()
        sweep?.remaining = 0
        nextOldest = nil
        evictionRequested = false
        inserted = 0
        bytes = 0
    }

    /// Bytes of flattened geometry held on the CPU.
    var shapeBytes: Int {
        lock.lock(); defer { lock.unlock() }
        return bytes
    }

    var count: Int {
        lock.lock(); defer { lock.unlock() }
        return shapes.count
    }
}
