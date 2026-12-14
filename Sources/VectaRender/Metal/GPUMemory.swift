// GPU memory: sub-allocated geometry buffers, per-frame transient buffers and pooled offscreen textures.
// Everything lives in shared storage so the CPU writes vertex data once and the GPU reads that same copy.
import Foundation
import Metal

/// Allocates long-lived geometry buffers: small ones sub-allocated from shared-storage heaps, large ones (most
/// chunks) as buffers of their own, whose memory returns to the system the moment the last frame using them
/// completes. Incremental scene updates replace chunks one at a time, which would leave heaps fragmented.
///
/// Chunk buffers are written once by the CPU before the GPU first reads them and never change afterwards, so
/// they skip hazard tracking.
final class GeometryHeap: @unchecked Sendable {
    private let device: any MTLDevice
    private let lock = NSLock()
    private var heaps: [any MTLHeap] = []
    private static let heapSize = 4 << 20
    private static let alignment = 256
    /// Buffers at least this long get their own allocation.
    static let ownBufferLength = 64 << 10

    init(device: any MTLDevice) { self.device = device }

    func makeBuffer(length: Int) -> (any MTLBuffer)? {
        let length = max(length, 16)
        if length >= Self.ownBufferLength {
            return device.makeBuffer(length: length, options: [.storageModeShared, .hazardTrackingModeUntracked])
        }
        lock.lock(); defer { lock.unlock() }
        // First fit from the oldest heap: holes left by replaced chunks are reused, and the newest heaps are
        // the ones that drain and can be released by `trim`.
        for heap in heaps where heap.maxAvailableSize(alignment: Self.alignment) >= length {
            if let b = heap.makeBuffer(length: length, options: [.storageModeShared, .hazardTrackingModeUntracked]) { return b }
        }
        let d = MTLHeapDescriptor()
        d.storageMode = .shared
        d.hazardTrackingMode = .untracked
        d.size = Self.heapSize
        guard let heap = device.makeHeap(descriptor: d) else { return nil }
        heap.label = "Vecta geometry"
        heaps.append(heap)
        return heap.makeBuffer(length: length, options: [.storageModeShared, .hazardTrackingModeUntracked])
    }

    /// Releases heaps that no longer hold any buffer, keeping one.
    func trim() {
        lock.lock(); defer { lock.unlock() }
        var kept: [any MTLHeap] = []
        for heap in heaps where heap.usedSize > 0 || kept.isEmpty { kept.append(heap) }
        heaps = kept
    }

    /// Bytes reserved by heaps.
    var reservedBytes: Int {
        lock.lock(); defer { lock.unlock() }
        return heaps.reduce(0) { $0 + $1.size }
    }
}

/// A bump allocator over shared buffers for data that lives for one frame (chrome, overlay, uniforms too
/// large for `setVertexBytes`). Reset only after the GPU finished the frame that used it.
final class TransientArena {
    private let device: any MTLDevice
    private var buffers: [any MTLBuffer] = []
    private var current: (any MTLBuffer)?
    private var offset = 0

    init(device: any MTLDevice) { self.device = device }

    func reset() {
        // Keep the largest buffer for the next frame.
        if let largest = (buffers + (current.map { [$0] } ?? [])).max(by: { $0.length < $1.length }) { current = largest }
        buffers.removeAll()
        offset = 0
    }

    /// Copies `values` into the arena. Returns the buffer and the byte offset of the copy.
    func push<T>(_ values: [T]) -> (buffer: any MTLBuffer, offset: Int)? {
        let bytes = max(values.count * MemoryLayout<T>.stride, 16)
        guard let target = reserve(bytes) else { return nil }
        values.withUnsafeBytes { raw in
            if let base = raw.baseAddress { target.buffer.contents().advanced(by: target.offset).copyMemory(from: base, byteCount: raw.count) }
        }
        return target
    }

    func reserve(_ bytes: Int) -> (buffer: any MTLBuffer, offset: Int)? {
        let aligned = (offset + 255) & ~255
        if let current, aligned + bytes <= current.length {
            offset = aligned + bytes
            return (current, aligned)
        }
        let size = max(bytes, (current?.length ?? 0) * 2, 1 << 20)
        guard let buffer = device.makeBuffer(length: size, options: [.storageModeShared]) else { return nil }
        buffer.label = "Vecta transient"
        if let current { buffers.append(current) }
        current = buffer
        offset = bytes
        return (buffer, 0)
    }
}

/// Reuses offscreen textures between frames. Sizes are rounded up so layers of similar size share textures.
final class TexturePool: @unchecked Sendable {
    struct Key: Hashable { var width: Int; var height: Int; var format: MTLPixelFormat; var usage: UInt }

    private let device: any MTLDevice
    private let lock = NSLock()
    private var free: [Key: [any MTLTexture]] = [:]
    private var memoryless: [Key: any MTLTexture] = [:]
    private(set) var liveBytes = 0

    init(device: any MTLDevice) { self.device = device }

    static func rounded(_ v: Int) -> Int { max(64, (v + 63) & ~63) }

    /// A texture at least `width` x `height`. Return it with `recycle` once the GPU is done with it.
    func acquire(width: Int, height: Int, format: MTLPixelFormat, usage: MTLTextureUsage) throws -> any MTLTexture {
        let key = Key(width: Self.rounded(width), height: Self.rounded(height), format: format, usage: usage.rawValue)
        lock.lock()
        if var list = free[key], let t = list.popLast() {
            free[key] = list
            lock.unlock()
            return t
        }
        lock.unlock()
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: key.width, height: key.height, mipmapped: false)
        d.usage = usage
        d.storageMode = .private
        guard let t = device.makeTexture(descriptor: d) else { throw RenderError.allocation("a \(key.width)×\(key.height) texture") }
        t.label = "Vecta layer"
        lock.lock(); liveBytes += t.allocatedSize; lock.unlock()
        return t
    }

    func recycle(_ textures: [any MTLTexture]) {
        guard !textures.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        for t in textures {
            let key = Key(width: t.width, height: t.height, format: t.pixelFormat, usage: t.usage.rawValue)
            free[key, default: []].append(t)
        }
    }

    /// A memoryless multisampled attachment (colour or stencil) of exactly this size; it costs no memory on
    /// Apple GPUs because it lives in tile memory for the duration of a pass.
    func multisampled(width: Int, height: Int, format: MTLPixelFormat) throws -> any MTLTexture {
        let key = Key(width: width, height: height, format: format, usage: MTLTextureUsage.renderTarget.rawValue)
        lock.lock(); defer { lock.unlock() }
        if let t = memoryless[key] { return t }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
        d.textureType = .type2DMultisample
        d.sampleCount = MetalContext.sampleCount
        d.usage = .renderTarget
        d.storageMode = .memoryless
        guard let t = device.makeTexture(descriptor: d) else { throw RenderError.allocation("a multisampled \(width)×\(height) target") }
        if memoryless.count > 24 { memoryless.removeAll() }
        memoryless[key] = t
        return t
    }

    /// Drops every pooled texture.
    func purge() {
        lock.lock(); defer { lock.unlock() }
        free.removeAll()
        memoryless.removeAll()
        liveBytes = 0
    }
}

/// Textures handed to a command buffer's completion handler (which runs on another thread) for recycling.
final class TextureList: @unchecked Sendable {
    let textures: [any MTLTexture]
    init(_ textures: [any MTLTexture]) { self.textures = textures }
}
