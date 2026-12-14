import CoreGraphics
import Foundation
import VectaCore
import VectaRender

enum PDFCodec {
    static func read(_ data: Data, name: String) throws -> ImportResult {
        let range = data.range(of: Data("%PDF-".utf8))
        guard let range else {
            throw IOError.unreadable("No PDF data was found. For an Illustrator file, re-save it with “Create PDF Compatible File” enabled.")
        }
        let source = range.lowerBound == data.startIndex ? data : data.subdata(in: range.lowerBound..<data.endIndex)
        guard let provider = CGDataProvider(data: source as CFData), let pdf = CGPDFDocument(provider),
              !pdf.isEncrypted || pdf.isUnlocked, pdf.numberOfPages > 0 else {
            throw IOError.unreadable("The PDF is damaged, has no pages, or requires a password.")
        }
        return try PDFImporter.read(pdf, name: name)
    }

    /// One PDF with a page per export region.
    static func write(_ source: Document, options: ExportOptions) throws -> Data {
        let document = try options.exportDocument(source)
        let engine = try document.colorEngine()
        let regions = CodecDispatch.regions(for: document, scope: options.scope)
        guard !regions.isEmpty, regions.allSatisfy({
            !$0.isEmpty && $0.minX.isFinite && $0.minY.isFinite && $0.width.isFinite && $0.height.isFinite
        }) else { throw IOError.writeFailed("There were no valid pages to export.") }
        let only: Set<NodeID>? = if case .selection(let ids) = options.scope { ids } else { nil }
        let boards: [Artboard] = if case .artboards(let indices) = options.scope {
            indices.filter { document.artboards.indices.contains($0) }.map { document.artboards[$0] }
        } else { [] }
        let data = NSMutableData()
        var metadata: [CFString: Any] = [
            kCGPDFContextTitle: boards.first?.name ?? document.artboards.first?.name ?? "Untitled",
            kCGPDFContextCreator: "Vecta",
        ]
        if options.includeOutputIntent {
            let profile = engine.cmykProfile
            metadata[kCGPDFContextOutputIntent] = [
                kCGPDFXOutputIntentSubtype: "GTS_PDFX",
                kCGPDFXOutputConditionIdentifier: profile.name,
                kCGPDFXOutputCondition: profile.name,
                kCGPDFXInfo: profile.name,
                kCGPDFXDestinationOutputProfile: profile.colorSpace,
            ] as CFDictionary
        }
        guard let consumer = CGDataConsumer(data: data), let pdf = CGContext(consumer: consumer, mediaBox: nil, metadata as CFDictionary) else {
            throw IOError.writeFailed("The PDF encoder could not be created.")
        }
        for (index, region) in regions.enumerated() {
            var box = CGRect(origin: .zero, size: region.size)
            let mediaBox = withUnsafeBytes(of: &box) { Data($0) }
            pdf.beginPDFPage([kCGPDFContextMediaBox: mediaBox] as CFDictionary)
            pdf.clip(to: box)
            if boards.indices.contains(index), let background = boards[index].background {
                var color = engine.cgColor(background, for: .print)
                if !options.embedProfiles, let components = color.components {
                    let device = background.inks == nil ? CGColorSpaceCreateDeviceRGB() : CGColorSpaceCreateDeviceCMYK()
                    color = CGColor(colorSpace: device, components: components) ?? color
                }
                pdf.setFillColor(color)
                pdf.fill(box)
            }
            pdf.translateBy(x: -region.minX, y: region.maxY)
            pdf.scaleBy(x: 1, y: -1)
            QuartzRenderer.draw(document, in: pdf, only: only, outlineText: options.outlineText,
                                destination: .print, embedProfiles: options.embedProfiles)
            pdf.endPDFPage()
        }
        pdf.closePDF()
        let encoded = data as Data
        guard PDFTransparency.hasForms(in: encoded) else { return encoded }
        let cmyk = document.colorSettings.mode == .cmyk
            || (options.colorConversion == .preserve && hasPrintInks(in: document))
        guard !options.embedProfiles || cmyk || document.colorSettings.rgbProfile != .sRGB else { return encoded }
        let blendProfile = cmyk ? engine.cmykProfile : engine.rgbProfile
        return try PDFTransparency.settingBlendSpace(in: encoded, profile: blendProfile, embed: options.embedProfiles)
    }

    private static func hasPrintInks(in document: Document) -> Bool {
        var hasInks = false
        document.forEachColor { hasInks = hasInks || $0.inks != nil }
        return hasInks || document.assets.values.contains { $0.colorInfo.isCMYK }
    }
}

extension ExportOptions {
    func exportDocument(_ document: Document) throws -> Document {
        switch colorConversion {
        case .preserve: document
        case .toCMYK: try document.convertedToCMYK()
        case .toRGB: document.convertedToRGB()
        }
    }
}
