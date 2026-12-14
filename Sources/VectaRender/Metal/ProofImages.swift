import Metal
import Synchronization
import VectaCore

/// One press condition. Keep the visible working set plus at most 64 MiB of recently used copies.
final class ProofImages {
    private struct Entry {
        let texture: any MTLTexture
        var frame: UInt64
    }

    private var cache: [AssetID: Entry] = [:]
    private var frame: UInt64 = 0
    private var pending: AssetID?
    var isPreparing: Bool { pending != nil }
    private var failure: [AssetID: String] = [:]
    private final class Completion: Sendable { let result = Mutex<Result<TextureList, Error>?>(nil) }
    private let completion = Completion()
    private static let queue = DispatchQueue(label: "Vecta image proofs", qos: .userInitiated)

    func beginFrame() {
        frame &+= 1
        if let pending, let result = completion.result.withLock({ result in defer { result = nil }; return result }) {
            switch result {
            case .success(let texture): cache[pending] = Entry(texture: texture.textures[0], frame: frame)
            case .failure(let error): failure[pending] = error.localizedDescription
            }
            self.pending = nil
        }
    }

    func endFrame() {
        let inactive = cache.filter { $0.value.frame != frame }
        var bytes = inactive.values.reduce(0) { $0 + $1.texture.allocatedSize }
        guard bytes > 64 << 20 else { return }
        for (key, entry) in inactive.sorted(by: { $0.value.frame < $1.value.frame }) {
            cache[key] = nil
            bytes -= entry.texture.allocatedSize
            if bytes <= 64 << 20 { break }
        }
    }

    func texture(_ source: any MTLTexture, id: AssetID, engine: ColorEngine, context: MetalContext,
                 notify: (@Sendable () -> Void)?) throws -> any MTLTexture {
        if let entry = cache[id] {
            cache[id]?.frame = frame
            return entry.texture
        }
        if let reason = failure[id] { throw RenderError.commandFailure(reason) }
        if let notify {
            if pending == nil {
                pending = id
                let input = TextureList([source])
                Self.queue.async { [completion] in
                    let result = Result { try TextureList([Self.prepare(input.textures[0], engine: engine, context: context)]) }
                    completion.result.withLock { $0 = result }
                    notify()
                }
            }
            return source
        }
        let made = try Self.prepare(source, engine: engine, context: context)
        cache[id] = Entry(texture: made, frame: frame)
        return made
    }

    /// Convert straight decoded working RGB, then reassociate before filtering or generating mip levels.
    static func prepare(_ source: any MTLTexture, engine: ColorEngine, context: MetalContext) throws -> any MTLTexture {
        let width = source.width, height = source.height
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: true)
        d.storageMode = .shared
        d.usage = .shaderRead
        guard let output = context.device.makeTexture(descriptor: d) else { throw RenderError.allocation("a proofed image") }
        output.label = "Vecta exact image proof"
        let rows = max(1, min(height, 65536 / width))
        var bytes = [SIMD4<UInt8>](repeating: .zero, count: width * rows)
        for y in stride(from: 0, to: height, by: rows) {
            let h = min(rows, height - y), count = width * h
            let region = MTLRegionMake2D(0, y, width, h)
            source.getBytes(&bytes, bytesPerRow: width * 4, from: region, mipmapLevel: 0)
            var rgb = [Float](repeating: 0, count: count * 3)
            for i in 0..<count where bytes[i].w > 0 {
                for c in 0..<3 { rgb[3*i+c] = Float(bytes[i][c]) / Float(bytes[i].w) }
            }
            var inks = try engine.separationConversion.convert(rgb)
            // ColorEngine.separations bounds device inks before passing them to the preview transform.
            for i in inks.indices { inks[i] = inks[i].isFinite ? min(max(0, inks[i]), 1) : 0 }
            let preview = try engine.previewConversion.convert(inks)
            for i in 0..<count {
                for c in 0..<3 {
                    let value = preview[3*i+c]
                    let bounded = value.isFinite ? min(max(0, value), 1) : 0
                    bytes[i][c] = UInt8((bounded * Float(bytes[i].w)).rounded())
                }
            }
            output.replace(region: region, mipmapLevel: 0, withBytes: &bytes, bytesPerRow: width * 4)
        }
        if output.mipmapLevelCount > 1 {
            guard let command = context.queue.makeCommandBuffer(), let blit = command.makeBlitCommandEncoder() else {
                throw RenderError.commandFailure("proof image mipmaps")
            }
            blit.generateMipmaps(for: output)
            blit.endEncoding()
            command.commit()
            command.waitUntilCompleted()
            if let error = command.error { throw error }
        }
        return output
    }
}
