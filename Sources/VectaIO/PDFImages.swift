import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import VectaCore

extension PDFStreamParser {
    func drawImage(_ stream: CGPDFStreamRef, dictionary: CGPDFDictionaryRef) {
        let id: AssetID
        if let cached = importer.imageCache[stream] {
            id = cached
        } else {
            guard let bytes = decodedImage(stream, dictionary: dictionary), bytes.count <= importer.remainingImageBytes,
                  let asset = ImageAsset(data: bytes) else {
                importer.warn("An unsupported, damaged, or oversized PDF image was skipped.")
                return
            }
            importer.remainingImageBytes -= bytes.count
            id = asset.id
            importer.assets[id] = asset
            let info = asset.colorInfo
            importer.imageModels[id] = info.model
            if info.isCMYK { importer.useProfile(info.embeddedProfile) }
            importer.imageCache[stream] = id
        }
        let transform = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: 1).concatenating(state.transform)
        var node = Node(name: "PDF Image", content: .image(ImageContent(asset: id, size: CGSize(width: 1, height: 1),
                                                                        transform: transform)))
        node.opacity = state.fill.opacity
        node.blendMode = state.blendMode
        append(node)
    }

    private func decodedImage(_ stream: CGPDFStreamRef, dictionary: CGPDFDictionaryRef) -> Data? {
        guard let size = imageSize(dictionary), importer.remainingImageBytes > 0 else { return nil }
        if PDFObject.bool(PDFObject.object(dictionary, "ImageMask")) == true {
            importer.warn("A PDF stencil image was skipped.")
            return nil
        }
        var format = CGPDFDataFormat.raw
        guard let encoded = CGPDFStreamCopyData(stream, &format), CFDataGetLength(encoded) <= 256 * 1024 * 1024 else { return nil }
        let softMask = PDFObject.stream(PDFObject.object(dictionary, "SMask"))
        let maskValue = PDFObject.object(dictionary, "Mask")
        if format == .jpegEncoded, softMask == nil, maskValue == nil, PDFObject.object(dictionary, "Decode") == nil,
           let source = CGImageSourceCreateWithData(encoded, nil),
           let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           properties[kCGImagePropertyPixelWidth] as? Int == size.width,
           properties[kCGImagePropertyPixelHeight] as? Int == size.height,
           (properties[kCGImagePropertyOrientation] as? Int ?? 1) == 1 {
            return encoded as Data
        }
        guard var image = makeImage(encoded, format: format, dictionary: dictionary, size: size) else { return nil }
        if let mask = softMask ?? PDFObject.stream(maskValue) {
            if let masked = applyMask(mask, to: image, soft: softMask != nil) { image = masked }
            else { importer.warn("A PDF image mask could not be applied.") }
        } else if let ranges = PDFObject.numbers(maskValue), ranges.count == (image.colorSpace?.numberOfComponents ?? 0) * 2 {
            if let masked = image.copy(maskingColorComponents: ranges) { image = masked }
            else { importer.warn("A PDF image color key could not be applied.") }
        }
        let output = NSMutableData()
        let cmyk = image.colorSpace?.model == .cmyk
        let type: UTType = cmyk ? .tiff : .png
        guard let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil) else { return nil }
        let assetImage: CGImage
        if cmyk || (softMask == nil && maskValue == nil && (image.colorSpace?.model == .rgb || image.colorSpace?.model == .monochrome)) {
            assetImage = image
        } else {
            guard let canvas = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: PDFColorSpace.rgb.space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                return nil
            }
            canvas.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            guard let converted = canvas.makeImage() else { return nil }
            assetImage = converted
        }
        CGImageDestinationAddImage(destination, assetImage, nil)
        return CGImageDestinationFinalize(destination) ? (output as Data) : nil
    }

    private func imageSize(_ dictionary: CGPDFDictionaryRef) -> (width: Int, height: Int)? {
        guard let width = PDFObject.number(PDFObject.object(dictionary, "Width")),
              let height = PDFObject.number(PDFObject.object(dictionary, "Height")),
              (1...100_000).contains(width), (1...100_000).contains(height), width * height <= 64_000_000,
              width.rounded() == width, height.rounded() == height else { return nil }
        return (Int(width), Int(height))
    }

    private func makeImage(_ data: CFData, format: CGPDFDataFormat, dictionary: CGPDFDictionaryRef,
                           size: (width: Int, height: Int), isMask: Bool = false) -> CGImage? {
        if format != .raw {
            guard let source = CGImageSourceCreateWithData(data, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  (properties[kCGImagePropertyPixelWidth] as? Int) == size.width,
                  (properties[kCGImagePropertyPixelHeight] as? Int) == size.height else { return nil }
            if PDFObject.object(dictionary, "Decode") != nil {
                importer.warn("A PDF compressed image's custom color decoding was ignored.")
            }
            return CGImageSourceCreateImageAtIndex(source, 0, nil)
        }
        let bits = PDFObject.number(PDFObject.object(dictionary, "BitsPerComponent")) ?? (isMask ? 1 : 0)
        guard [1, 2, 4, 8, 16].contains(bits), let provider = CGDataProvider(data: data) else { return nil }
        let object = PDFObject.object(dictionary, "ColorSpace")
        let named = PDFObject.name(object).flatMap { resource("ColorSpace", $0) }
        guard let color = isMask ? PDFColorSpace.gray : (PDFColorSpace(object) ?? PDFColorSpace(named)) else { return nil }
        let depth = Int(bits), bpp = depth * color.count
        let pitch = (size.width * bpp + 7) / 8
        guard pitch * size.height <= CFDataGetLength(data) else { return nil }
        let values = PDFObject.numbers(PDFObject.object(dictionary, "Decode")) ?? []
        let decode: [CGFloat]? = values.count == color.count * 2 ? values : nil
        let order: CGBitmapInfo = depth == 16 ? .byteOrder16Big : []
        return CGImage(width: size.width, height: size.height, bitsPerComponent: depth, bitsPerPixel: bpp, bytesPerRow: pitch,
                       space: color.space, bitmapInfo: order, provider: provider, decode: decode,
                       shouldInterpolate: PDFObject.bool(PDFObject.object(dictionary, "Interpolate")) ?? false, intent: .defaultIntent)
    }

    private func applyMask(_ stream: CGPDFStreamRef, to image: CGImage, soft: Bool) -> CGImage? {
        guard let dictionary = CGPDFStreamGetDictionary(stream), let size = imageSize(dictionary) else { return nil }
        var format = CGPDFDataFormat.raw
        guard let bytes = CGPDFStreamCopyData(stream, &format),
              let mask = makeImage(bytes, format: format, dictionary: dictionary, size: size, isMask: true) else { return nil }
        if PDFObject.object(dictionary, "Matte") != nil {
            importer.warn("A PDF image soft mask's preblended matte was approximated.")
        }
        if soft { return image.masking(mask) }
        let values = PDFObject.numbers(PDFObject.object(dictionary, "Decode")) ?? []
        guard let provider = mask.dataProvider,
              let clip = CGImage(maskWidth: mask.width, height: mask.height, bitsPerComponent: mask.bitsPerComponent,
                                 bitsPerPixel: mask.bitsPerPixel, bytesPerRow: mask.bytesPerRow,
                                 provider: provider, decode: values.count == 2 ? values : nil,
                                 shouldInterpolate: mask.shouldInterpolate) else { return nil }
        return image.masking(clip)
    }
}
