import Metal
import VectaCore

/// Exact paint variants for one encoder and press condition. Each chunk owns its colour buffer so eviction follows the retained geometry.
final class PaintProof: @unchecked Sendable {
    let images = ProofImages()
    let engine: ColorEngine
    private var colors: [SIMD3<Float>: SIMD3<Float>] = [:]

    init(_ engine: ColorEngine) { self.engine = engine }

    /// Cache lookup uses the same bounded straight working RGB as the artwork target.
    private func value(_ key: SIMD3<Float>) throws -> SIMD3<Float> {
        guard let value = colors[key] else { throw RenderError.commandFailure("invalid proof colour") }
        return value
    }

    private func prepare(_ missing: Set<SIMD3<Float>>) throws {
        guard !missing.isEmpty else { return }
        let keys = Array(missing)
        let converted = try engine.proofs(keys.map { RGBAColor(r: Double($0.x), g: Double($0.y), b: Double($0.z)) })
        for (key, value) in zip(keys, converted) {
            colors[key] = SIMD3(Float(value.r), Float(value.g), Float(value.b))
        }
    }

    func needsColor(_ color: RGBAColor) -> Bool {
        color.inks == nil && colors[SIMD3(Float(color.r), Float(color.g), Float(color.b))] == nil
    }

    func prepareColors(_ paint: [RGBAColor]) throws {
        let keys = Set(paint.lazy.filter { $0.inks == nil }.map { SIMD3(Float($0.r), Float($0.g), Float($0.b)) })
        let missing = keys.filter { colors[$0] == nil }
        if colors.count + missing.count > 131072 {
            colors.removeAll(keepingCapacity: true)
            try prepare(keys)
        } else {
            try prepare(missing)
        }
    }

    func shown(_ color: RGBAColor) throws -> RGBAColor {
        guard color.inks == nil else { return color }
        let key = SIMD3(Float(color.r), Float(color.g), Float(color.b))
        if colors[key] == nil {
            if colors.count >= 131072 { colors.removeAll(keepingCapacity: true) }
            try prepare([key])
        }
        let value = try value(key)
        return RGBAColor(r: Double(value.x), g: Double(value.y), b: Double(value.z), a: color.a)
    }

    func needsBuffer(_ chunk: PathChunk) -> Bool { chunk.proofOwner !== self }

    func buffer(for chunk: PathChunk, heap: GeometryHeap) throws -> any MTLBuffer {
        if chunk.proofOwner === self, let existing = chunk.proofPaint { return existing }
        let source = chunk.buffer.contents().advanced(by: chunk.coverOffset)
        guard let result = heap.makeBuffer(length: chunk.itemCount * MemoryLayout<SIMD4<Float>>.stride) else {
            throw RenderError.allocation("proof paint")
        }
        let items = UnsafeBufferPointer(start: source.assumingMemoryBound(to: CoverItem.self), count: chunk.itemCount)
        let output = result.contents().bindMemory(to: SIMD4<Float>.self, capacity: chunk.itemCount)
        var missing = Set<SIMD3<Float>>()
        for item in items where item.params.x == 0 {
            let key = item.straightRGB
            if colors[key] == nil { missing.insert(key) }
        }
        // A cache trim must not discard hits needed by this same batch.
        if colors.count + missing.count > 131072 {
            colors.removeAll(keepingCapacity: true)
            missing = Set(items.filter { $0.params.x == 0 }.map(\.straightRGB))
        }
        try prepare(missing)
        var leaseIndex = 0
        for i in items.indices {
            output[i] = items[i].color
            if items[i].params.x == 0 {
                let alpha = items[i].color.w
                output[i] = SIMD4(try value(items[i].straightRGB) * alpha, alpha)
            } else if Int(items[i].params.x) & 3 != 0 {
                output[i].x = Float(try chunk.leases[leaseIndex].proofRow(using: engine))
                leaseIndex += 1
            }
        }
        chunk.proofPaint = result
        chunk.proofOwner = self
        return result
    }
}

private extension CoverItem {
    var straightRGB: SIMD3<Float> { SIMD3(gradient.x, gradient.y, gradient.z) }
}
