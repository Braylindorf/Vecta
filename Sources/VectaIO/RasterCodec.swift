import CoreGraphics
import Foundation
import ImageIO
import VectaCore
import VectaRender

enum RasterCodec {
    static func read(_ data: Data, name: String) throws -> ImportResult {
        var document = Document(size: .zero)
        var node = try DocumentIO.placeImage(data, at: .zero, in: &document)
        guard var image = node.image,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            throw IOError.unreadable("It isn't an image Vecta can decode.")
        }
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        func dpi(_ key: CFString) -> Double? {
            guard let value = (properties[key] as? NSNumber)?.doubleValue, value.isFinite, value > 0 else { return nil }
            return value
        }
        let horizontal = dpi(kCGImagePropertyDPIWidth)
        let vertical = dpi(kCGImagePropertyDPIHeight)
        let x = horizontal ?? vertical ?? 72
        let y = vertical ?? horizontal ?? 72
        let transposed = (5...8).contains(orientation)
        let width = image.size.width * 72 / (transposed ? y : x)
        let height = image.size.height * 72 / (transposed ? x : y)
        guard width.isFinite, height.isFinite, width > 0, height > 0 else {
            throw IOError.unreadable("The image has invalid dimensions.")
        }
        image.size = CGSize(width: width, height: height)
        node.content = .image(image)
        node.name = name
        document.artboards = [Artboard(name: name, frame: CGRect(origin: .zero, size: image.size))]
        document.layers[0].children = [node]
        return ImportResult(document: document)
    }

    /// One image per export region.
    static func write(_ source: Document, format: DocumentFormat, options: ExportOptions) throws -> [Data] {
        guard [.png, .jpeg, .tiff].contains(format), options.scale.isFinite, options.scale > 0,
              (options.scale * 72).isFinite else { throw IOError.writeFailed("Choose a valid image format and resolution.") }
        let document = format == .png ? source : try options.exportDocument(source)
        let regions = CodecDispatch.regions(for: document, scope: options.scope)
        guard !regions.isEmpty else { throw IOError.writeFailed("There was nothing to export.") }
        let only: Set<NodeID>? = if case .selection(let ids) = options.scope { ids } else { nil }
        let cmyk = format != .png && document.colorSettings.mode == .cmyk
        let bits = format == .tiff ? options.bitsPerComponent : 8
        guard bits == 8 || bits == 16 else { throw IOError.writeFailed("TIFF supports 8 or 16 bits per channel.") }
        let engine = try document.colorEngine()
        let opaque = format == .jpeg
        let useDisplayRenderer = !cmyk && bits == 8 && document.colorSettings.mode == .rgb
            && document.colorSettings.rgbProfile == .sRGB
        let layout = RasterLayout(engine: engine, cmyk: cmyk, bits: bits, opaque: opaque,
                                  cmykAlpha: cmyk && !opaque && (options.background?.a ?? 0) < 1,
                                  embedProfiles: options.embedProfiles, useDisplayRenderer: useDisplayRenderer)
        return try regions.map { region in
            let w = (region.width * options.scale).rounded(.up)
            let h = (region.height * options.scale).rounded(.up)
            guard w.isFinite, h.isFinite, w > 0, h > 0, w <= 300_000, h <= 300_000 else {
                throw IOError.writeFailed("The image dimensions are outside the supported range.")
            }
            let render = ArtworkRenderOptions(region: region, scale: options.scale, background: options.background, only: only)
            let banded = w * h > 4_194_304 || max(w, h) > 8192
            let bands = banded ? RasterBands(document: document, options: render, layout: layout, width: Int(w), height: Int(h)) : nil
            let image: CGImage?
            if let bands {
                image = bands.image()
            } else {
                image = try layout.renderImage(document, options: render, width: Int(w), height: Int(h))
            }
            guard let image else { throw IOError.writeFailed("The image buffer could not be created.") }
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(data, format.contentType.identifier as CFString, 1, nil) else {
                throw IOError.writeFailed("The image encoder could not be created.")
            }
            let dpi = options.scale * 72
            var properties: [CFString: Any] = [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi]
            if format == .jpeg {
                properties[kCGImageDestinationLossyCompressionQuality] = options.quality.isFinite
                    ? min(max(options.quality, 0), 1) : 0.9
            } else if format == .tiff {
                properties[kCGImagePropertyTIFFDictionary] = [
                    kCGImagePropertyTIFFXResolution: dpi, kCGImagePropertyTIFFYResolution: dpi,
                    kCGImagePropertyTIFFResolutionUnit: 2, kCGImagePropertyTIFFCompression: 5,
                ]
            }
            CGImageDestinationAddImage(destination, image, properties as CFDictionary)
            let written = CGImageDestinationFinalize(destination)
            try bands?.checkError()
            guard written else { throw IOError.writeFailed("ImageIO could not encode the image.") }
            return data as Data
        }
    }
}
