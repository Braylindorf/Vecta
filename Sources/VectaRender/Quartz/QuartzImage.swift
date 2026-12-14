import CoreGraphics
import Foundation
import ImageIO
import VectaCore

enum QuartzImage {
    static func draw(_ asset: ImageAsset, content: ImageContent, colors: QuartzColor, in context: CGContext) {
        let decoded: (CGImage, CGImagePropertyOrientation)?
        if let proof = colors.proof {
            decoded = proof.image(for: asset.id) {
                guard let image = asset.cgImage else { return nil }
                // ImageIO's orientation pass can return an RGB thumbnail of a CMYK original.
                guard image.colorSpace?.model != .cmyk, !asset.colorInfo.isCMYK else { return image }
                return (try? proofed(image, engine: proof.engine)) ?? image
            }.map { ($0, .up) }
        } else {
            decoded = colors.destination == .print ? original(asset) : asset.cgImage.map { ($0, .up) }
        }
        guard let (source, orientation) = decoded else { return }
        let image: CGImage
        if !colors.embedProfiles, let space = source.colorSpace, let device = QuartzColor.deviceSpace(for: space) {
            image = source.copy(colorSpace: device) ?? source
        } else {
            image = source
        }
        context.concatenate(content.transform)
        context.scaleBy(x: content.size.width, y: content.size.height)
        context.concatenate(transform(for: orientation))
        context.translateBy(x: 0, y: 1)
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    private static func proofed(_ image: CGImage, engine: ColorEngine) throws -> CGImage? {
        let width = image.width, height = image.height
        // Keep precision through profile conversion and unpremultiplication, even for low-alpha pixels.
        let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
        guard width > 0, height > 0, width < Int.max / 8 / height,
              let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 16,
                                     bytesPerRow: width * 8, space: engine.rgbProfile.colorSpace, bitmapInfo: info),
              let data = bitmap.data else { return nil }
        bitmap.setBlendMode(.copy)
        bitmap.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = data.assumingMemoryBound(to: UInt16.self)
        let count = width * height
        let batchSize = 65_536
        var rgb: [Float] = []
        rgb.reserveCapacity(min(count, batchSize) * 3)
        for start in stride(from: 0, to: count, by: batchSize) {
            let end = min(count, start + batchSize)
            rgb.removeAll(keepingCapacity: true)
            for i in start..<end {
                let offset = i * 4
                let alpha = Float(pixels[offset + 3])
                let scale = alpha > 0 ? 1 / alpha : 0
                rgb.append(Float(pixels[offset]) * scale)
                rgb.append(Float(pixels[offset + 1]) * scale)
                rgb.append(Float(pixels[offset + 2]) * scale)
            }
            var inks = try engine.separationConversion.convert(rgb)
            for i in inks.indices { inks[i] = unit(inks[i]) }
            let proof = try engine.previewConversion.convert(inks)
            for i in start..<end {
                let offset = i * 4, j = (i - start) * 3
                let alpha = Float(pixels[offset + 3])
                for channel in 0..<3 {
                    pixels[offset + channel] = UInt16((unit(proof[j + channel]) * alpha).rounded())
                }
            }
        }
        return bitmap.makeImage()
    }

    private static func unit(_ value: Float) -> Float {
        value.isFinite ? min(max(value, 0), 1) : 0
    }

    // ImageIO's oriented thumbnail path can change the pixel colour model. Orient the full-size
    // original with the drawing transform instead, so an ink image reaches Quartz as ink.
    private static func original(_ asset: ImageAsset) -> (CGImage, CGImagePropertyOrientation)? {
        guard let source = CGImageSourceCreateWithData(asset.data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let value = (properties?[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value ?? 1
        return (image, CGImagePropertyOrientation(rawValue: value) ?? .up)
    }

    private static func transform(for orientation: CGImagePropertyOrientation) -> CGAffineTransform {
        switch orientation {
        case .up: .identity
        case .upMirrored: CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 1, ty: 0)
        case .down: CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: 1, ty: 1)
        case .downMirrored: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: 1)
        case .leftMirrored: CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0)
        case .right: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 1, ty: 0)
        case .rightMirrored: CGAffineTransform(a: 0, b: -1, c: -1, d: 0, tx: 1, ty: 1)
        case .left: CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 1)
        @unknown default: .identity
        }
    }
}
