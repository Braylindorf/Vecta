import CoreGraphics
import Foundation
import VectaCore
import VectaRender

/// The bitmap layout shared by whole-image and banded exports.
struct RasterLayout {
    let engine: ColorEngine
    let cmyk: Bool
    let bits: Int
    let opaque: Bool
    let cmykAlpha: Bool
    let embedProfiles: Bool
    let useDisplayRenderer: Bool

    private var bytesPerSample: Int { bits / 8 }
    var bytesPerPixel: Int { (cmykAlpha ? 5 : 4) * bytesPerSample }
    private var space: CGColorSpace { cmyk ? engine.cmykProfile.colorSpace : engine.rgbProfile.colorSpace }

    var encodingSpace: CGColorSpace {
        if embedProfiles { return space }
        return cmyk ? CGColorSpaceCreateDeviceCMYK() : CGColorSpaceCreateDeviceRGB()
    }

    private var byteOrder: CGBitmapInfo { bits == 16 ? .byteOrder16Little : [] }

    var bitmapInfo: CGBitmapInfo {
        let alpha: CGImageAlphaInfo = cmyk ? (cmykAlpha ? .last : .none) : .premultipliedLast
        return CGBitmapInfo(rawValue: alpha.rawValue).union(byteOrder)
    }

    func image(width: Int, height: Int, provider: CGDataProvider) -> CGImage? {
        CGImage(width: width, height: height, bitsPerComponent: bits, bitsPerPixel: bytesPerPixel * 8,
                bytesPerRow: width * bytesPerPixel, space: encodingSpace, bitmapInfo: bitmapInfo,
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    func renderImage(_ document: Document, options: ArtworkRenderOptions, width: Int, height: Int) throws -> CGImage? {
        if cmykAlpha {
            let data = try renderBand(document, options: options, width: width, rows: height, firstRow: 0)
            guard let provider = CGDataProvider(data: data as CFData) else { return nil }
            return image(width: width, height: height, provider: provider)
        }
        let rendered = if useDisplayRenderer {
            try displayImage(document, options: options)
        } else {
            bitmap(document, options: options, width: width, rows: height, firstRow: 0, process: cmyk)?.makeImage()
        }
        guard let rendered else { return nil }
        return embedProfiles ? rendered : rendered.copy(colorSpace: encodingSpace)
    }

    func renderBand(_ document: Document, options: ArtworkRenderOptions, width: Int, rows: Int, firstRow: Int) throws -> Data {
        guard let bitmap = bitmap(document, options: options, width: width, rows: rows, firstRow: firstRow, process: cmyk),
              let samples = bitmap.data else { throw IOError.writeFailed("A band of the image could not be rendered.") }
        let count = width * rows
        guard cmykAlpha else { return Data(bytes: samples, count: count * bytesPerPixel) }

        // Quartz offers four CMYK channels without alpha. Render over zero-ink paper, then
        // recover straight ink values with a second pass that supplies only the alpha channel.
        guard let alphaBitmap = self.bitmap(document, options: options, width: width, rows: rows, firstRow: firstRow, process: false),
              let alpha = alphaBitmap.data else { throw IOError.writeFailed("Transparency could not be rendered for CMYK TIFF.") }
        return bits == 8
            ? pack(samples.assumingMemoryBound(to: UInt8.self), alpha.assumingMemoryBound(to: UInt8.self), count: count)
            : pack(samples.assumingMemoryBound(to: UInt16.self), alpha.assumingMemoryBound(to: UInt16.self), count: count)
    }

    private func pack<T: FixedWidthInteger & UnsignedInteger>(_ inks: UnsafePointer<T>, _ rgba: UnsafePointer<T>, count: Int) -> Data {
        var data = Data(count: count * bytesPerPixel)
        let maxSample = UInt64(T.max)
        data.withUnsafeMutableBytes { raw in
            let output = raw.bindMemory(to: T.self)
            for index in 0..<count {
                let input = index * 4
                let target = index * 5
                let alpha = rgba[input + 3]
                output[target + 4] = alpha
                if alpha == .max {
                    for channel in 0..<4 { output[target + channel] = inks[input + channel] }
                } else if alpha > 0 {
                    let coverage = UInt64(alpha)
                    for channel in 0..<4 {
                        let straight = (UInt64(inks[input + channel]) * maxSample + coverage / 2) / coverage
                        output[target + channel] = T(clamping: straight)
                    }
                }
            }
        }
        return data
    }

    private func displayImage(_ document: Document, options: ArtworkRenderOptions) throws -> CGImage? {
        var render = options
        if opaque {
            let color = render.background ?? .white
            render.background = RGBAColor.white.mixed(with: color, min(max(color.a, 0), 1)).withAlpha(1)
        }
        return try ArtworkRasterizer.image(of: document, options: render)
    }

    private func bitmap(_ document: Document, options: ArtworkRenderOptions, width: Int, rows: Int, firstRow: Int,
                        process: Bool) -> CGContext? {
        let model = process ? engine.cmykProfile.colorSpace : engine.rgbProfile.colorSpace
        let alpha: CGImageAlphaInfo = process ? .none : .premultipliedLast
        let info = CGBitmapInfo(rawValue: alpha.rawValue).union(byteOrder)
        guard let bitmap = CGContext(data: nil, width: width, height: rows, bitsPerComponent: bits,
                                     bytesPerRow: width * 4 * bytesPerSample, space: model, bitmapInfo: info.rawValue) else { return nil }
        let box = CGRect(x: 0, y: 0, width: width, height: rows)
        if useDisplayRenderer {
            var render = options
            render.region.origin.y += Double(firstRow) / options.scale
            render.region.size.height = (Double(rows) / options.scale).nextDown
            guard let image = try? displayImage(document, options: render), image.width == width, image.height == rows else { return nil }
            bitmap.setBlendMode(.copy)
            bitmap.draw(image, in: box)
            return bitmap
        }
        let destination: OutputDestination = process ? .print : .screen
        if opaque && !process {
            bitmap.setFillColor(engine.cgColor(.white, for: .screen))
            bitmap.fill(box)
        }
        if let background = options.background {
            bitmap.setFillColor(engine.cgColor(background, for: destination))
            bitmap.fill(box)
        }
        bitmap.translateBy(x: 0, y: CGFloat(rows + firstRow))
        bitmap.scaleBy(x: options.scale, y: -options.scale)
        bitmap.translateBy(x: -options.region.minX, y: -options.region.minY)
        QuartzRenderer.draw(document, in: bitmap, only: options.only, destination: destination)
        return bitmap
    }
}
