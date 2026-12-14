import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import VectaCore
import VectaIO

@Suite struct RasterCodecTests {
    @Test(arguments: [DocumentFormat.png, .jpeg, .tiff])
    func exportsSizeProfileResolutionAndTransparency(_ format: DocumentFormat) throws {
        var doc = Document(size: CGSize(width: 30, height: 20))
        doc.layers[0].children = [.path(.rect(CGRect(x: 4, y: 4, width: 14, height: 10)),
                                       appearance: Appearance(fill: .solid(RGBAColor(hex: 0xFF0000))))]
        let data = try #require(DocumentIO.data(for: doc, format: format,
                                                options: ExportOptions(scale: 2, quality: 1)).first)
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        #expect(image.width == 60 && image.height == 40)
        #expect(abs((properties[kCGImagePropertyDPIWidth] as? Double ?? 0) - 144) < 0.1)
        #expect(abs((properties[kCGImagePropertyDPIHeight] as? Double ?? 0) - 144) < 0.1)
        #expect(image.colorSpace?.name == CGColorSpace.sRGB || (properties[kCGImagePropertyProfileName] as? String)?.contains("sRGB") == true)
        let nearRed = try rgba(image, x: 20, y: 17)
        #expect(nearRed[0] >= 245 && nearRed[1] < 12 && nearRed[2] < 12 && nearRed[3] == 255)
        let outside = try rgba(image, x: 0, y: 0)
        #expect(outside == (format == .jpeg ? [255, 255, 255, 255] : [0, 0, 0, 0]))
        let opened = try DocumentIO.read(data, format: format, name: "Raster")
        #expect(abs(opened.document.artboards[0].frame.width - 30) < 0.02)
        #expect(opened.document.artboards[0].name == "Raster")
        #expect(opened.document.assets.count == 1)
    }

    @Test func rotatedExifSwapsPixelAxesAndDPI() throws {
        let width = 24, height = 12
        let color = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: color, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(RGBAColor(hex: 0x0000FF).cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 12, height: 12))
        context.setFillColor(RGBAColor(hex: 0xFF0000).cgColor)
        context.fill(CGRect(x: 12, y: 0, width: 12, height: 12))
        let bytes = NSMutableData()
        let output = try #require(CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil))
        let properties: [CFString: Any] = [kCGImagePropertyOrientation: 6, kCGImagePropertyDPIWidth: 144,
                                           kCGImagePropertyDPIHeight: 72, kCGImageDestinationLossyCompressionQuality: 1]
        CGImageDestinationAddImage(output, try #require(context.makeImage()), properties as CFDictionary)
        #expect(CGImageDestinationFinalize(output))
        let opened = try DocumentIO.read(bytes as Data, format: .jpeg)
        #expect(opened.document.artboards[0].frame.size == CGSize(width: 12, height: 12))
        let asset = try #require(opened.document.assets.values.first)
        #expect(asset.pixelSize == CGSize(width: 12, height: 24))
        let image = try #require(asset.cgImage)
        let top = try rgba(image, x: 5, y: 5)
        let bottom = try rgba(image, x: 5, y: 19)
        #expect(top[2] >= 245 && bottom[0] >= 245)
    }

    @Test func bandedExportKeepsRowsInOrderAndDoesNotLeaveSeams() throws {
        let size = CGSize(width: 17, height: 8200)
        var doc = Document(size: size)
        doc.layers[0].children = [
            .path(.rect(CGRect(x: 0, y: 0, width: 17, height: 257)), appearance: Appearance(fill: .solid(RGBAColor(hex: 0xFF0000)))),
            .path(.rect(CGRect(x: 0, y: 257, width: 17, height: 7943)), appearance: Appearance(fill: .solid(RGBAColor(hex: 0x0000FF)))),
        ]
        let bytes = try #require(DocumentIO.data(for: doc, format: .png).first)
        let source = try #require(CGImageSourceCreateWithData(bytes as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == 17 && image.height == 8200)
        let upper = try rgba(image, x: 5, y: 256)
        let lower = try rgba(image, x: 5, y: 257)
        let end = try rgba(image, x: 5, y: 8199)
        #expect(upper == [255, 0, 0, 255])
        #expect(lower == [0, 0, 255, 255] && lower == end)
    }

    @Test(arguments: [8, 16])
    func cmykTIFFKeepsExactInksAndProfile(_ bits: Int) throws {
        let document = try pressDocument()
        let engine = try document.colorEngine()
        var options = ExportOptions(scale: 2)
        options.bitsPerComponent = bits
        let data = try #require(DocumentIO.data(for: document, format: .tiff, options: options).first)
        let (image, properties) = try decoded(data)
        #expect(image.colorSpace?.model == .cmyk)
        #expect(image.colorSpace?.copyICCData() as Data? == engine.cmykProfile.data)
        #expect(properties[kCGImagePropertyProfileName] as? String == engine.cmykProfile.name)
        #expect(properties[kCGImagePropertyDPIWidth] as? Double == 144)
        #expect(image.bitsPerComponent == bits)
        let unit = bits == 8 ? 255 : 65535
        #expect(try inks(image, x: 10, y: 10) == [0, 0, 0, unit])
        #expect(try inks(image, x: 50, y: 10) == [unit / 5, unit * 2 / 5, unit * 3 / 5, unit * 4 / 5])
    }

    @Test func cmykJPEGKeepsProcessChannelsAndProfile() throws {
        let document = try pressDocument()
        let engine = try document.colorEngine()
        var options = ExportOptions(scale: 2, quality: 1)
        let data = try #require(DocumentIO.data(for: document, format: .jpeg, options: options).first)
        let (image, properties) = try decoded(data)
        #expect(image.colorSpace?.model == .cmyk)
        #expect(properties[kCGImagePropertyProfileName] as? String == engine.cmykProfile.name)
        #expect(properties[kCGImagePropertyDPIWidth] as? Double == 144)
        #expect(try inks(image, x: 10, y: 10) == [0, 0, 0, 255])
        let recipe = try inks(image, x: 50, y: 10)
        #expect(zip(recipe, [51, 102, 153, 204]).allSatisfy { abs($0 - $1) <= 1 })
        options.embedProfiles = false
        let untagged = try #require(DocumentIO.data(for: document, format: .jpeg, options: options).first)
        let (withoutProfile, _) = try decoded(untagged)
        #expect(untagged.range(of: Data("ICC_PROFILE\0".utf8)) == nil)
        #expect(try inks(withoutProfile, x: 10, y: 10) == [0, 0, 0, 255])
    }

    @Test func rgbProfilesAndConversionOptionsAreHonored() throws {
        var document = try pressDocument()
        document.colorSettings.rgbProfile = ColorProfile(.displayP3)
        var options = ExportOptions()
        options.colorConversion = .toRGB
        let tiff = try #require(DocumentIO.data(for: document, format: .tiff, options: options).first)
        let (rgb, rgbProperties) = try decoded(tiff)
        #expect(rgb.colorSpace?.model == .rgb)
        #expect(rgbProperties[kCGImagePropertyProfileName] as? String == "Display P3")
        options.colorConversion = .toCMYK
        let rgbDocument = document.convertedToRGB()
        let separated = try #require(DocumentIO.data(for: rgbDocument, format: .tiff, options: options).first)
        #expect(try decoded(separated).0.colorSpace?.model == .cmyk)
        let png = try #require(DocumentIO.data(for: document, format: .png, options: options).first)
        let (pngImage, pngProperties) = try decoded(png)
        #expect(pngImage.colorSpace?.model == .rgb)
        #expect(pngProperties[kCGImagePropertyProfileName] as? String == "Display P3")
    }

    @Test func bandedCMYKTIFFKeepsRowsAndSixteenBitSamples() throws {
        var document = Document(size: CGSize(width: 16, height: 8200))
        document.colorSettings.mode = .cmyk
        let engine = try document.colorEngine()
        let black = try engine.grayInk(1)
        let cyan = try engine.cmyk(cyan: 0.2, magenta: 0, yellow: 0, black: 0)
        document.layers[0].children = [
            .path(.rect(CGRect(x: 0, y: 0, width: 16, height: 257)), appearance: Appearance(fill: .solid(black))),
            .path(.rect(CGRect(x: 0, y: 257, width: 16, height: 7943)), appearance: Appearance(fill: .solid(cyan))),
        ]
        var options = ExportOptions()
        options.bitsPerComponent = 16
        let data = try #require(DocumentIO.data(for: document, format: .tiff, options: options).first)
        let (image, _) = try decoded(data)
        #expect(image.bitsPerComponent == 16)
        #expect(try inks(image, x: 8, y: 256) == [0, 0, 0, 65535])
        #expect(try inks(image, x: 8, y: 257) == [13107, 0, 0, 0])
        #expect(try inks(image, x: 8, y: 8199) == [13107, 0, 0, 0])
    }

    @Test func cmykTIFFRetainsAlphaAndKeepsKOnlyGradientOnBlackPlate() throws {
        var document = Document(size: CGSize(width: 64, height: 20))
        document.colorSettings.mode = .cmyk
        let engine = try document.colorEngine()
        let black = try engine.grayInk(1)
        let half = try engine.grayInk(0.5)
        let gradient = Gradient(stops: [GradientStop(offset: 0, color: black),
                                        GradientStop(offset: 1, color: half)],
                                start: CGPoint(x: 8, y: 0), end: CGPoint(x: 56, y: 0))
        document.layers[0].children = [.path(.rect(CGRect(x: 8, y: 4, width: 48, height: 12)),
                                            appearance: Appearance(fill: .gradient(gradient)))]
        let data = try #require(DocumentIO.data(for: document, format: .tiff).first)
        let (image, properties) = try decoded(data)
        #expect(properties[kCGImagePropertyHasAlpha] as? Bool == true)
        #expect(image.bitsPerPixel == 40)
        let samples = try #require(image.dataProvider?.data) as Data
        #expect(samples[4] == 0)
        #expect(samples[10 * image.bytesPerRow + 10 * 5 + 4] == 255)
        let first = try inks(image, x: 8, y: 10)
        let last = try inks(image, x: 55, y: 10)
        #expect(Array(first.prefix(3)) == [0, 0, 0] && Array(last.prefix(3)) == [0, 0, 0])
        #expect(first[3] >= 250 && (127...132).contains(last[3]))
    }

    private func pressDocument() throws -> Document {
        var document = Document(size: CGSize(width: 40, height: 24))
        document.colorSettings.mode = .cmyk
        let engine = try document.colorEngine()
        let black = try engine.grayInk(1)
        let recipe = try engine.cmyk(cyan: 0.2, magenta: 0.4, yellow: 0.6, black: 0.8)
        document.layers[0].children = [
            .path(.rect(CGRect(x: 0, y: 0, width: 20, height: 24)), appearance: Appearance(fill: .solid(black))),
            .path(.rect(CGRect(x: 20, y: 0, width: 20, height: 24)), appearance: Appearance(fill: .solid(recipe))),
        ]
        return document
    }

    private func decoded(_ data: Data) throws -> (CGImage, [CFString: Any]) {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        return (image, properties)
    }

    private func inks(_ image: CGImage, x: Int, y: Int) throws -> [Int] {
        let data = try #require(image.dataProvider?.data) as Data
        let bytes = image.bitsPerComponent / 8
        let offset = y * image.bytesPerRow + x * image.bitsPerPixel / 8
        return (0..<4).map {
            let sample = offset + $0 * bytes
            if bytes == 1 {
                let value = Int(data[sample])
                // ImageIO exposes Adobe JPEG's inverted samples with a per-channel Decode array.
                if let decode = image.decode, decode[$0 * 2] == 1, decode[$0 * 2 + 1] == 0 { return 255 - value }
                return value
            }
            let value = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: sample, as: UInt16.self) }
            let bigEndian = image.bitmapInfo.intersection(.byteOrderMask) == .byteOrder16Big
            return Int(bigEndian ? UInt16(bigEndian: value) : UInt16(littleEndian: value))
        }
    }

    private func rgba(_ image: CGImage, x: Int, y: Int) throws -> [UInt8] {
        let crop = try #require(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
        let color = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                             space: color, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let pixel = try #require(context.data)
        return Array(UnsafeRawBufferPointer(start: pixel, count: 4))
    }
}
