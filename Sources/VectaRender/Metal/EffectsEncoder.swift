// Live effects on an isolated layer's texture: separable Gaussian blurs in our own compute kernels (run at
// reduced resolution for wide blurs), then one compose pass per effect.
import Foundation
import Metal
import VectaCore

struct EffectsEncoder {
    let context: MetalContext
    let pool: TexturePool
    /// When proofing colours, effect colours defined in RGB are shown through this press condition.
    var proof: PaintProof? = nil

    /// Every blur amount in the model is the Gaussian's standard deviation in points, as in QuartzRenderer.
    static func sigma(forBlur blur: Double) -> Double { blur }

    /// Applies `effects` in order to the `width` x `height` region of `content`. `scale` is device pixels per
    /// document point. Returns the result (the input when there is nothing to do); textures it used are added
    /// to `used` so the caller recycles them after the GPU finishes.
    func apply(_ effects: [Effect], to content: any MTLTexture, width: Int, height: Int, scale: Double,
               commands: any MTLCommandBuffer, used: inout [any MTLTexture]) throws -> any MTLTexture {
        var current = content
        for effect in effects {
            let color: RGBAColor, offset: CGPoint, sigma: Double, kind: UInt32
            switch effect {
            case .dropShadow(let o, let blur, let c): color = c; offset = o; sigma = Self.sigma(forBlur: blur); kind = 0
            case .outerGlow(let blur, let c): color = c; offset = .zero; sigma = Self.sigma(forBlur: blur); kind = 0
            case .innerShadow(let o, let blur, let c): color = c; offset = o; sigma = Self.sigma(forBlur: blur); kind = 1
            case .feather(let radius): color = .black; offset = .zero; sigma = Self.sigma(forBlur: radius); kind = 2
            case .gaussianBlur(let radius): color = .black; offset = .zero; sigma = Self.sigma(forBlur: radius); kind = 3
            }
            if kind == 3 && sigma * scale < 0.2 { continue }
            let shown = try proof?.shown(color) ?? color
            let (blurred, factor) = try blur(current, width: width, height: height, sigma: sigma * scale, commands: commands, used: &used)
            let output = try pool.acquire(width: width, height: height, format: .rgba16Float, usage: [.shaderRead, .shaderWrite])
            used.append(output)
            var params = EffectParams(color: shown.premultiplied(),
                                      offset: SIMD2(Float(offset.x * scale), Float(offset.y * scale)),
                                      blurUV: SIMD2(1 / Float(factor * blurred.width), 1 / Float(factor * blurred.height)),
                                      kind: kind)
            guard let encoder = commands.makeComputeCommandEncoder() else { throw RenderError.commandFailure("no compute encoder") }
            encoder.label = "effect"
            encoder.setComputePipelineState(try context.compute("effect_compose"))
            encoder.setTexture(current, index: 0)
            encoder.setTexture(blurred, index: 1)
            encoder.setTexture(output, index: 2)
            encoder.setBytes(&params, length: MemoryLayout<EffectParams>.stride, index: 0)
            dispatch(encoder, width: width, height: height)
            encoder.endEncoding()
            current = output
        }
        return current
    }

    private func dispatch(_ encoder: any MTLComputeCommandEncoder, width: Int, height: Int) {
        encoder.dispatchThreads(MTLSize(width: max(width, 1), height: max(height, 1), depth: 1),
                                threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
    }

    /// Blurs the `width` x `height` region of `source` with standard deviation `sigma` pixels. Returns the
    /// blurred texture and its downsampling factor.
    func blur(_ source: any MTLTexture, width: Int, height: Int, sigma: Double, commands: any MTLCommandBuffer,
              used: inout [any MTLTexture]) throws -> (any MTLTexture, Int) {
        guard sigma >= 0.25 else { return (source, 1) }
        // Keep the kernel short: run wide blurs at a fraction of the resolution after a box prefilter.
        var factor = 1
        while sigma / Double(factor) > 6, width / (factor * 2) >= 2 || height / (factor * 2) >= 2 { factor *= 2 }
        guard let encoder = commands.makeComputeCommandEncoder() else { throw RenderError.commandFailure("no compute encoder") }
        encoder.label = "blur"
        var input = source
        var logical = SIMD2<Int32>(Int32(width), Int32(height))
        if factor > 1 {
            let w = (width + factor - 1) / factor, h = (height + factor - 1) / factor
            let small = try pool.acquire(width: w, height: h, format: .rgba16Float, usage: [.shaderRead, .shaderWrite])
            used.append(small)
            var params = SIMD4<Int32>(Int32(factor), Int32(width), Int32(height), 0)
            encoder.setComputePipelineState(try context.compute("downsample_box"))
            encoder.setTexture(source, index: 0)
            encoder.setTexture(small, index: 1)
            encoder.setBytes(&params, length: MemoryLayout<SIMD4<Int32>>.stride, index: 0)
            dispatch(encoder, width: small.width, height: small.height)
            input = small
            logical = SIMD2(Int32(w), Int32(h))
        }
        // The box prefilter already contributes (f² − 1) / 12 of variance per axis.
        let f = Double(factor)
        let s = max((sigma * sigma - (f * f - 1) / 12).squareRoot(), 0.25) / f
        let radius = min(Int((3 * s).rounded(.up)), 63)
        var weights = (-radius...radius).map { i in Float(exp(-Double(i * i) / (2 * s * s))) }
        let total = weights.reduce(0, +)
        weights = weights.map { $0 / total }
        let middle = try pool.acquire(width: input.width, height: input.height, format: .rgba16Float, usage: [.shaderRead, .shaderWrite])
        let output = try pool.acquire(width: input.width, height: input.height, format: .rgba16Float, usage: [.shaderRead, .shaderWrite])
        used.append(middle); used.append(output)
        encoder.setComputePipelineState(try context.compute("blur_pass"))
        encoder.setBytes(&weights, length: weights.count * MemoryLayout<Float>.stride, index: 0)
        var horizontal = SIMD4<Int32>(Int32(radius), 1, logical.x, logical.y)
        encoder.setTexture(input, index: 0)
        encoder.setTexture(middle, index: 1)
        encoder.setBytes(&horizontal, length: MemoryLayout<SIMD4<Int32>>.stride, index: 1)
        dispatch(encoder, width: middle.width, height: middle.height)
        // The horizontal pass wrote every texel of `middle` (tails included), so all of it is meaningful.
        var vertical = SIMD4<Int32>(Int32(radius), 0, Int32(middle.width), Int32(middle.height))
        encoder.setTexture(middle, index: 0)
        encoder.setTexture(output, index: 1)
        encoder.setBytes(&vertical, length: MemoryLayout<SIMD4<Int32>>.stride, index: 1)
        dispatch(encoder, width: output.width, height: output.height)
        encoder.endEncoding()
        return (output, factor)
    }
}
