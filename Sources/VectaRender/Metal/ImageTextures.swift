// Image textures: each embedded image decoded once into a mipmapped premultiplied texture in the document's RGB
// working space (CoreGraphics converts from the image's own profile while decoding).
import CoreGraphics
import Foundation
import Metal
import VectaCore

final class ImageTextureCache {
    private let device: any MTLDevice
    private var textures: [AssetID: (texture: any MTLTexture, isPress: Bool)] = [:]
    private var failed: Set<AssetID> = []
    /// The space textures are decoded into; changing it drops every texture.
    private var space: CGColorSpace?

    init(device: any MTLDevice) { self.device = device }

    func needsDecode(_ id: AssetID, space: CGColorSpace) -> Bool {
        self.space != space || (textures[id] == nil && !failed.contains(id))
    }

    /// Adopt a worker's decoded textures on the owning canvas thread.
    func adopt(_ decoded: ImageTextureCache, space: CGColorSpace) {
        if self.space != space { removeAll() }
        self.space = space
        textures.merge(decoded.textures) { _, new in new }
        failed.formUnion(decoded.failed)
    }

    /// The texture for an asset decoded into `space`, creating it (and encoding its mipmaps on `blit`) on first
    /// use. `isPress` is true for CMYK images: their pixels are ink values, already a press colour.
    func texture(for id: AssetID, in document: Document, space: CGColorSpace,
                 blit: () -> (any MTLBlitCommandEncoder)?) -> (texture: any MTLTexture, isPress: Bool)? {
        if let current = self.space, current != space { removeAll() }
        self.space = space
        if let t = textures[id] { return t }
        guard !failed.contains(id), let asset = document.assets[id], let image = asset.cgImage, let t = make(image, space: space) else {
            failed.insert(id)
            return nil
        }
        if t.mipmapLevelCount > 1, let encoder = blit() { encoder.generateMipmaps(for: t) }
        let entry = (texture: t, isPress: image.colorSpace?.model == .cmyk || asset.colorInfo.isCMYK)
        textures[id] = entry
        return entry
    }

    /// Drops textures of assets the document no longer has.
    func retain(only ids: some Collection<AssetID>) {
        let keep = Set(ids)
        textures = textures.filter { keep.contains($0.key) }
        failed = failed.filter { keep.contains($0) }
    }

    func removeAll() { textures.removeAll(); failed.removeAll() }

    private func make(_ image: CGImage, space: CGColorSpace) -> (any MTLTexture)? {
        let limit = 16384
        let scale = min(1, Double(limit) / Double(max(image.width, image.height)))
        let w = max(1, Int((Double(image.width) * scale).rounded())), h = max(1, Int((Double(image.height) * scale).rounded()))
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: w, height: h, mipmapped: true)
        d.usage = .shaderRead
        d.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: d) else { return nil }
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let ok = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress,
                  let context = CGContext(data: base, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .high
            // Bitmap rows run top to bottom, so the image's top row lands in texture row 0.
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            texture.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: base, bytesPerRow: w * 4)
            return true
        }
        texture.label = "Vecta image"
        return ok ? texture : nil
    }
}
