// Offscreen rendering with the canvas pipeline: raster export, clipboard images, thumbnails. Supersampled by
// accumulating jittered multisampled frames, tiled so any output size fits in GPU memory.
import CoreGraphics
import Foundation
import Metal
import VectaCore

/// Anti-aliasing sample sets. Each frame rasterizes with four programmable sample positions; over 16 frames
/// they fill an 8 × 8 grid evenly, so accumulating frames converges on exact box-filtered coverage (what
/// CoreGraphics computes analytically) without moving the geometry or the shading point.
enum SamplePattern {
    static let frames = 16
    /// Visit order of the 4 × 4 local offsets: the first frames spread over the pixel, later ones fill in.
    private static let order: [(Int, Int)] = [(0, 0), (2, 2), (2, 0), (0, 2), (1, 1), (3, 3), (3, 1), (1, 3),
                                              (1, 0), (3, 2), (3, 0), (1, 2), (0, 1), (2, 3), (2, 1), (0, 3)]
    /// Per-quadrant rotation of the local offset so frame 0 is a rotated grid.
    private static let ax = [3, 3, 0, 0], by = [0, 2, 1, 3]

    /// The four sample positions of frame `index` (wrapping after 16).
    static func positions(frame index: Int) -> [MTLSamplePosition] {
        let (a, b) = order[index % frames]
        return (0..<4).map { q in
            let gx = (q & 1) * 4 + (a + ax[q]) % 4
            let gy = (q >> 1) * 4 + (b + by[q]) % 4
            return MTLSamplePosition(x: Float(2 * gx + 1) / 16, y: Float(2 * gy + 1) / 16)
        }
    }
}

/// Sub-pixel offsets used instead of sample positions on GPUs without programmable sample positions. Each
/// 4× MSAA sample owns about a quarter of the pixel, so offsets stay within ±¼ pixel.
enum Jitter {
    /// `count` offsets in device pixels; the first is zero.
    static func offsets(_ count: Int) -> [CGPoint] {
        var out = [CGPoint.zero]
        var i = 1
        while out.count < count {
            out.append(CGPoint(x: (halton(i, 2) - 0.5) * 0.5, y: (halton(i, 3) - 0.5) * 0.5))
            i += 1
        }
        return out
    }

    static func halton(_ index: Int, _ base: Int) -> Double {
        var f = 1.0, r = 0.0, i = index
        while i > 0 { f /= Double(base); r += f * Double(i % base); i /= base }
        return r
    }
}

enum OffscreenRenderer {
    static let samples = SamplePattern.frames
    static let tileSize = 2048

    /// Renders `options.region` of the document to a premultiplied RGBA image in the document's RGB working
    /// space. Proofing needs both document profiles and throws the
    /// colour engine's error when they do not resolve.
    static func image(of document: Document, options: ArtworkRenderOptions, context: MetalContext,
                      samples: Int = samples) throws -> CGImage {
        let (width, height) = options.pixelSize
        let store = GeometryStore()
        let engine = options.proofColors ? try ColorEngine(document: document) : try? ColorEngine(document: document)
        let proof = options.proofColors ? engine.map(PaintProof.init) : nil
        let space = try engine?.canvasColorSpace ?? document.colorSettings.rgbProfile.resolved(as: .rgb).colorSpace
        let request = SceneRequest(document: document, bucket: FlattenBucket.bucket(forScale: options.scale), only: options.only, engine: engine)
        let scene = SceneBuilder.build(request, context: context, store: store)
        guard let slots = scene.slotTransforms(live: [:]) else { throw RenderError.commandFailure("inconsistent scene") }
        let pool = TexturePool(device: context.device)
        let encoder = SceneEncoder(context: context, pool: pool, images: ImageTextureCache(device: context.device))
        let clear = try options.background.map { c -> MTLClearColor in
            let p = (try proof?.shown(c) ?? c).premultiplied()
            return MTLClearColor(red: Double(p.x), green: Double(p.y), blue: Double(p.z), alpha: Double(p.w))
        } ?? MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)

        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let base = CGAffineTransform(translationX: -options.region.minX, y: -options.region.minY)
            .concatenating(CGAffineTransform(scaleX: options.scale, y: options.scale))
        let frames = max(1, samples)
        let programmable = context.device.areProgrammableSamplePositionsSupported
        let offsets = Jitter.offsets(frames)
        let tile = min(tileSize, max(width, height))
        let sample = try pool.acquire(width: tile, height: tile, format: .bgra8Unorm, usage: [.renderTarget, .shaderRead])
        let accumulation = try pool.acquire(width: tile, height: tile, format: .rgba32Float, usage: [.renderTarget, .shaderRead])
        let readbackDescriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: tile, height: tile, mipmapped: false)
        readbackDescriptor.usage = .renderTarget
        readbackDescriptor.storageMode = .shared
        guard let readback = context.device.makeTexture(descriptor: readbackDescriptor) else { throw RenderError.allocation("a readback texture") }

        for ty in stride(from: 0, to: height, by: tile) {
            for tx in stride(from: 0, to: width, by: tile) {
                let w = min(tile, width - tx), h = min(tile, height - ty)
                guard let commands = context.queue.makeCommandBuffer() else { throw RenderError.commandFailure("no command buffer") }
                commands.label = "export tile"
                var recycle: [any MTLTexture] = []
                for n in 0..<frames {
                    let jitter = programmable ? .zero : offsets[n]
                    let device = base.concatenating(CGAffineTransform(translationX: -Double(tx) + jitter.x, y: -Double(ty) + jitter.y))
                    var target = SceneEncoder.Target(device: device, width: w, height: h, clear: clear, space: space, proof: proof)
                    if programmable { target.samplePositions = SamplePattern.positions(frame: n) }
                    let result = try encoder.encode(scene, document: document, slots: slots, target: target, resolve: sample, commands: commands)
                    recycle += result.textures
                    try accumulate(sample, into: accumulation, weight: 1 / Double(n + 1), first: n == 0, context: context, commands: commands)
                }
                try copy(accumulation, into: readback, context: context, commands: commands)
                commands.commit()
                commands.waitUntilCompleted()
                if let error = commands.error { throw RenderError.commandFailure("\(error)") }
                pool.recycle(recycle)
                pixels.withUnsafeMutableBytes { raw in
                    readback.getBytes(raw.baseAddress!.advanced(by: (ty * width + tx) * 4), bytesPerRow: width * 4,
                                      from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
                }
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                                  space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { throw RenderError.allocation("a \(width)×\(height) image") }
        return image
    }

    /// Blends `sample` into `accumulation` with `weight` (a running average of jittered frames).
    static func accumulate(_ sample: any MTLTexture, into accumulation: any MTLTexture, weight: Double, first: Bool,
                           context: MetalContext, commands: any MTLCommandBuffer) throws {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = accumulation
        pass.colorAttachments[0].loadAction = first ? .clear : .load
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { throw RenderError.commandFailure("no render encoder") }
        encoder.label = "accumulate"
        encoder.setRenderPipelineState(try context.pipeline(.accumulate, TargetFormat(color: accumulation.pixelFormat, sampleCount: 1, stencil: false)))
        let w = Float(first ? 1 : weight)
        encoder.setBlendColor(red: w, green: w, blue: w, alpha: w)
        encoder.setFragmentTexture(sample, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }

    /// Copies `source` 1:1 into `target` (format conversion happens on store).
    static func copy(_ source: any MTLTexture, into target: any MTLTexture, context: MetalContext, commands: any MTLCommandBuffer) throws {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { throw RenderError.commandFailure("no render encoder") }
        encoder.label = "resolve"
        encoder.setRenderPipelineState(try context.pipeline(.copy, TargetFormat(color: target.pixelFormat, sampleCount: 1, stencil: false)))
        encoder.setFragmentTexture(source, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }
}
