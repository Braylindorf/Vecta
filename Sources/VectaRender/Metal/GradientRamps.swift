// Gradient colour ramps: one texture row per distinct stop list (and colour settings, for stops with inks).
// Texel i holds the gradient's colour at t = i / (width - 1), so the shader reproduces the CPU ramp exactly at
// every texel centre and interpolates linearly between them, as CoreGraphics does between stops.
import CoreGraphics
import Foundation
import Metal
import VectaCore

/// Keeps a gradient's ramp rows alive while a chunk refers to them.
final class RampLease: @unchecked Sendable {
    /// The row drawn normally.
    let ordinary: Result<Int, Error>
    /// A failed lease carries a placeholder index solely for assembling the chunk. Drawing reports its error.
    var row: Int { (try? ordinary.get()) ?? 0 }
    let gradient: Gradient
    let isPress: Bool
    private let owner: GradientRamps
    private var variant: Int?

    init(ordinary: Result<Int, Error>, gradient: Gradient, isPress: Bool, owner: GradientRamps) {
        self.ordinary = ordinary
        self.gradient = gradient
        self.isPress = isPress
        self.owner = owner
    }

    func proofRow(using engine: ColorEngine) throws -> Int {
        if gradient.stops.allSatisfy({ $0.color.inks != nil }) { return row }
        if let variant { return variant }
        let made = try owner.proofRow(gradient, engine: engine)
        variant = made
        return made
    }

    deinit {
        if case .success(let row) = ordinary { owner.release(row) }
        if let variant { owner.release(variant) }
    }
}

/// A shared atlas of gradient ramps, `width` premultiplied half-float texels per row. Thread-safe.
final class GradientRamps: @unchecked Sendable {
    static let width = 1024
    private static let maxRows = 16384
    static let format = MTLPixelFormat.rgba16Float

    private struct Key: Hashable {
        var stops: [GradientStop]
        /// Profiles and conversion settings, for stops with inks (their blend depends on the press profile).
        var color: String?
        var proofed: Bool
    }

    private let device: any MTLDevice
    private let lock = NSLock()
    private var atlas: any MTLTexture
    private var rowOf: [Key: Int] = [:]
    private var keyOf: [Int: Key] = [:]
    private var references: [Int] = []
    private var nextUnused = 0

    init(device: any MTLDevice) throws {
        self.device = device
        atlas = try Self.makeAtlas(device: device, rows: 64)
        references = Array(repeating: 0, count: 64)
    }

    /// The current atlas texture. Rows never move when it grows, so a row index stays valid.
    var texture: any MTLTexture {
        lock.lock(); defer { lock.unlock() }
        return atlas
    }

    /// The straight-alpha colours of `gradient`'s ramp, `width` samples at t = i / (width - 1): through the
    /// colour engine when a stop has inks (ink values blend, then are previewed), else the stops' RGB blend.
    static func colors(_ gradient: Gradient, engine: ColorEngine?) throws -> [RGBAColor] {
        if let engine, gradient.stops.contains(where: { $0.color.inks != nil }) {
            return try engine.ramp(gradient, count: width)
        }
        return (0..<width).map { gradient.color(at: Double($0) / Double(width - 1)) }
    }

    /// A lease on the rows holding `gradient`'s ramps, drawing them if needed.
    func lease(for gradient: Gradient, engine: ColorEngine?) -> RampLease {
        let inks = gradient.stops.filter { $0.color.inks != nil }.count
        let usesEngine = engine != nil && inks > 0
        let color = usesEngine ? engine.map(Self.colorKey) : nil
        let row = Result {
            try acquire(Key(stops: gradient.stops, color: color, proofed: false)) { try Self.colors(gradient, engine: engine) }
        }
        return RampLease(ordinary: row, gradient: gradient, isPress: usesEngine, owner: self)
    }

    fileprivate func proofRow(_ gradient: Gradient, engine: ColorEngine) throws -> Int {
        return try acquire(Key(stops: gradient.stops, color: Self.colorKey(engine), proofed: true)) {
            let ramp = try engine.ramp(gradient, count: Self.width)
            return try engine.proofs(ramp)
        }
    }

    private static func colorKey(_ engine: ColorEngine) -> String {
        let s = engine.settings
        return "\(engine.rgbProfile.digest) \(engine.cmykProfile.digest) \(s.intent.rawValue) \(s.blackPointCompensation)"
    }

    private func retain(_ key: Key) -> Int? {
        guard let row = rowOf[key] else { return nil }
        references[row] += 1
        return row
    }

    /// Colour conversion runs outside the atlas lock so other windows can bind existing rows.
    private func acquire(_ key: Key, colors: () throws -> [RGBAColor]) throws -> Int {
        if let row = lock.withLock({ retain(key) }) { return row }
        let samples = try colors()
        lock.lock(); defer { lock.unlock() }
        if let row = retain(key) { return row }
        let row = try allocateRow()
        if let old = keyOf[row] { rowOf[old] = nil }
        rowOf[key] = row
        keyOf[row] = key
        references[row] += 1
        draw(samples, into: row)
        return row
    }

    fileprivate func release(_ row: Int) {
        lock.lock(); defer { lock.unlock() }
        if references.indices.contains(row) { references[row] = max(0, references[row] - 1) }
    }

    /// Lock held. A row nobody references: never used ones first, then recycled ones, growing the atlas.
    private func allocateRow() throws -> Int {
        if nextUnused < references.count { nextUnused += 1; return nextUnused - 1 }
        if let free = references.firstIndex(of: 0) { return free }
        if references.count < Self.maxRows, let bigger = try? Self.makeAtlas(device: device, rows: references.count * 2) {
            // Shared storage: copy the existing rows on the CPU. In-flight frames keep the old texture.
            let bytesPerRow = Self.width * 8
            var buffer = [UInt8](repeating: 0, count: bytesPerRow * references.count)
            buffer.withUnsafeMutableBytes { raw in
                guard let base = raw.baseAddress else { return }
                atlas.getBytes(base, bytesPerRow: bytesPerRow, from: MTLRegionMake2D(0, 0, Self.width, references.count), mipmapLevel: 0)
                bigger.replace(region: MTLRegionMake2D(0, 0, Self.width, references.count), mipmapLevel: 0,
                               withBytes: base, bytesPerRow: bytesPerRow)
            }
            atlas = bigger
            references += Array(repeating: 0, count: references.count)
            nextUnused += 1
            return nextUnused - 1
        }
        throw RenderError.allocation("a gradient ramp row")
    }

    private func draw(_ colors: [RGBAColor], into row: Int) {
        var texels = [UInt16]()
        texels.reserveCapacity(Self.width * 4)
        for c in colors.prefix(Self.width) {
            let p = c.premultiplied()
            for v in [p.x, p.y, p.z, p.w] { texels.append(Float16(v).bitPattern) }
        }
        while texels.count < Self.width * 4 { texels.append(0) }
        texels.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            atlas.replace(region: MTLRegionMake2D(0, row, Self.width, 1), mipmapLevel: 0, withBytes: base, bytesPerRow: Self.width * 8)
        }
    }

    /// The premultiplied texels of `row`, for tests.
    func texels(row: Int) -> [SIMD4<Float>] {
        lock.lock(); defer { lock.unlock() }
        var bits = [UInt16](repeating: 0, count: Self.width * 4)
        bits.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            atlas.getBytes(base, bytesPerRow: Self.width * 8, from: MTLRegionMake2D(0, row, Self.width, 1), mipmapLevel: 0)
        }
        return (0..<Self.width).map { i in
            SIMD4((0..<4).map { Float(Float16(bitPattern: bits[i * 4 + $0])) })
        }
    }

    private static func makeAtlas(device: any MTLDevice, rows: Int) throws -> any MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: rows, mipmapped: false)
        d.usage = .shaderRead
        d.storageMode = .shared
        guard let t = device.makeTexture(descriptor: d) else { throw RenderError.allocation("the gradient atlas") }
        t.label = "Vecta gradient ramps"
        return t
    }
}
