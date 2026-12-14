import CoreGraphics
import Foundation
import Testing
import VectaCore
@testable import VectaIO

@Suite struct PDFPrintColorTests {
    @Test func outputIntentTextGradientAndSolidInksSurviveRoundTrip() throws {
        var document = Document(size: CGSize(width: 100, height: 80))
        document.colorSettings.mode = .cmyk
        let engine = try document.colorEngine()
        let black = try engine.grayInk(1)
        let recipe = try engine.cmyk(cyan: 0.2, magenta: 0.4, yellow: 0.6, black: 0.8)
        document.artboards[0].background = try engine.cmyk(cyan: 0, magenta: 0, yellow: 0, black: 0)
        let gradient = Gradient(stops: [GradientStop(offset: 0, color: black),
                                        GradientStop(offset: 1, color: try engine.grayInk(0.25))],
                                start: CGPoint(x: 12, y: 5), end: CGPoint(x: 50, y: 5))
        var text = TextContent("K", style: CharacterStyle(fontName: "Helvetica", size: 14), at: CGPoint(x: 10, y: 60))
        text.runs.append(TextRun("M", style: CharacterStyle(fontName: "Helvetica", size: 14, fill: .solid(recipe))))
        var inkGroup = Node.group([.path(.rect(CGRect(x: 60, y: 8, width: 25, height: 10)),
                                         appearance: Appearance(fill: .solid(recipe), stroke: Stroke(.solid(black), width: 2)))])
        inkGroup.opacity = 0.8
        document.layers[0].children = [
            .path(.rect(CGRect(x: 12, y: 5, width: 38, height: 20)), appearance: Appearance(fill: .gradient(gradient))),
            inkGroup,
            Node(content: .text(text), appearance: Appearance(fill: .solid(black))),
        ]
        var options = ExportOptions()
        options.includeOutputIntent = true
        let data = try #require(DocumentIO.data(for: document, format: .pdf, options: options).first)
        let pdf = try openPDF(data)
        let catalog = try #require(pdf.catalog)
        let intents = try #require(PDFObject.array(PDFObject.object(catalog, "OutputIntents")))
        let intent = try #require(PDFObject.dictionary(PDFObject.item(intents, 0)))
        #expect(PDFObject.name(PDFObject.object(intent, "S")) == "GTS_PDFX")
        let profile = try #require(PDFObject.stream(PDFObject.object(intent, "DestOutputProfile")))
        #expect(streamBytes(profile) == engine.cmykProfile.data)
        let contents = try pageContents(pdf)
        #expect(contents.contains("0 0 0 1 scn") || contents.contains("0 0 0 1 sc"))
        #expect(contents.contains("0.2 0.4 0.6 0.8 scn") || contents.contains("0.2 0.4 0.6 0.8 sc"))
        #expect(contents.contains(" Tj") || contents.contains(" TJ"))
        let page = try #require(pdf.page(at: 1)?.dictionary)
        let resources = try #require(PDFObject.dictionary(PDFObject.object(page, "Resources")))
        let spaces = try #require(PDFObject.dictionary(PDFObject.object(resources, "ColorSpace")))
        var profiles = [Data]()
        CGPDFDictionaryApplyBlock(spaces, { _, object, _ in
            if let array = PDFObject.array(object), let stream = PDFObject.stream(PDFObject.item(array, 1)),
               let data = streamBytes(stream) { profiles.append(data) }
            return true
        }, nil)
        #expect(profiles.contains(engine.cmykProfile.data))
        let reopened = try DocumentIO.read(data, format: .pdf)
        #expect(reopened.warnings.isEmpty)
        #expect(reopened.document.colorSettings == document.colorSettings)
        var texts: [Node] = []
        var inks: [InkComponents] = []
        reopened.document.forEachNode { node, _ in if node.text != nil { texts.append(node) } }
        reopened.document.forEachColor { if let ink = $0.inks { inks.append(ink) } }
        #expect(texts.map { $0.text?.string ?? "" }.joined() == "KM")
        #expect(texts.first?.appearance.fill?.paint.solidColor?.inks == .cmyk(c: 0, m: 0, y: 0, k: 1))
        let textInk = try #require(texts.last?.appearance.fill?.paint.solidColor?.inks).process
        #expect(textInk.c == 0.2 && textInk.m == 0.4 && abs(textInk.y - 0.6) < 1e-15 && textInk.k == 0.8)
        var stops: [GradientStop] = []
        reopened.document.forEachNode { node, _ in
            if let gradient = node.appearance.fill?.paint.gradient { stops += gradient.stops }
        }
        #expect(!stops.isEmpty)
        let last = try #require(stops.last?.color.inks).process
        #expect(last.c == 0 && last.m == 0 && last.y == 0 && abs(last.k - 0.25) <= 1.0 / 255)
        #expect(inks.allSatisfy { if case .cmyk = $0 { return true }; return false })

        options.includeOutputIntent = false
        options.embedProfiles = false
        document.layers[0].children = [.path(.rect(CGRect(x: 4, y: 4, width: 20, height: 20)),
                                            appearance: Appearance(fill: .solid(black)))]
        let untagged = try #require(DocumentIO.data(for: document, format: .pdf, options: options).first)
        let devicePDF = try openPDF(untagged)
        #expect(try pageContents(devicePDF).contains("0 0 0 1 k"))
        #expect(untagged.range(of: Data("/ICCBased".utf8)) == nil)
        #expect(untagged.range(of: Data("/OutputIntents".utf8)) == nil)

        options.embedProfiles = true
        options.colorConversion = .toRGB
        let rgb = try #require(DocumentIO.data(for: document, format: .pdf, options: options).first)
        let rgbDocument = try DocumentIO.read(rgb, format: .pdf).document
        rgbDocument.forEachColor { #expect($0.inks == nil) }
        #expect(rgbDocument.colorSettings.mode == .rgb)

        options.colorConversion = .toCMYK
        let separated = try #require(DocumentIO.data(for: rgbDocument, format: .pdf, options: options).first)
        let separatedDocument = try DocumentIO.read(separated, format: .pdf).document
        #expect(separatedDocument.colorSettings.mode == .cmyk)
        separatedDocument.forEachNode { node, _ in
            if let fill = node.appearance.fill { #expect(fill.paint.solidColor?.inks != nil) }
        }
    }

    @Test func aiRetainsDeviceGrayAndNamedSpotInk() throws {
        let separation = "[/Separation /Warm#20Red /DeviceCMYK << /FunctionType 2 /Domain [0 1] /C0 [0 0 0 0] /C1 [0 1 0.8 0] /N 1 >>]"
        let resources = "<< /ColorSpace << /Spot \(separation) >> >>"
        let data = PDFCodecTests.makePDF("/Spot cs 0.5 scn 0 0 10 10 re f 0.25 g 20 0 10 10 re f 0 0 0 1 k 40 0 10 10 re f",
                                         resources: resources)
        let imported = try DocumentIO.read(data, format: .ai)
        #expect(imported.document.colorSettings.mode == .cmyk)
        #expect(imported.document.colorSettings.cmykProfile == .genericCMYK)
        #expect(imported.warnings.contains { $0.contains("Generic CMYK was assumed") })
        let inks: [InkComponents] = [.spot(name: "Warm Red", tint: 0.5, c: 0, m: 1, y: 0.8, k: 0),
                                     .gray(k: 0.75), .cmyk(c: 0, m: 0, y: 0, k: 1)]
        let engine = try imported.document.colorEngine()
        let fills = imported.document.layers[0].children.compactMap { $0.appearance.fill?.paint.solidColor }
        #expect(fills.map(\.inks) == inks.map(Optional.some))
        for (fill, ink) in zip(fills, inks) {
            let preview = try engine.preview(ink)
            #expect(fill.r == preview.r && fill.g == preview.g && fill.b == preview.b)
        }
        var options = ExportOptions()
        options.embedProfiles = false
        let exported = try #require(DocumentIO.data(for: imported.document, format: .pdf, options: options).first)
        #expect(try pageContents(openPDF(exported)).contains("0 0.5 0.4 0 k"))
        #expect(exported.range(of: Data("/Separation".utf8)) == nil)
    }

    @Test(arguments: [DocumentFormat.tiff, .jpeg])
    func placedImageReachesPDFAsCMYK(_ format: DocumentFormat) throws {
        var document = Document(size: CGSize(width: 24, height: 24))
        document.colorSettings.mode = .cmyk
        let engine = try document.colorEngine()
        let black = try engine.grayInk(1)
        document.layers[0].children = [.path(.rect(document.artboards[0].frame), appearance: Appearance(fill: .solid(black)))]
        let paper = try engine.grayInk(0)
        let encoded = try #require(DocumentIO.data(for: document, format: format,
                                                   options: ExportOptions(background: paper, quality: 1)).first)
        var placedDocument = Document(size: document.artboards[0].frame.size)
        let placed = try DocumentIO.placeImage(encoded, at: .zero, in: &placedDocument)
        placedDocument.layers[0].children = [placed]
        let data = try #require(DocumentIO.data(for: placedDocument, format: .pdf).first)
        let pdf = try openPDF(data)
        let page = try #require(pdf.page(at: 1)?.dictionary)
        let resources = try #require(PDFObject.dictionary(PDFObject.object(page, "Resources")))
        let objects = try #require(PDFObject.dictionary(PDFObject.object(resources, "XObject")))
        var inks = [Data]()
        CGPDFDictionaryApplyBlock(objects, { _, object, _ in
            if let stream = PDFObject.stream(object), let dictionary = CGPDFStreamGetDictionary(stream),
               let space = PDFColorSpace(PDFObject.object(dictionary, "ColorSpace")), space.space.model == .cmyk,
               let data = streamBytes(stream) { inks.append(data) }
            return true
        }, nil)
        let payload = try #require(inks.first)
        if format == .tiff { #expect(Array(payload.prefix(4)) == [0, 0, 0, 255]) }
        let reopened = try DocumentIO.read(data, format: .pdf)
        #expect(reopened.document.assets.values.first?.colorInfo.isCMYK == true)
    }

    @Test func pressEffectsUseCMYKImagesWithSeparateAlpha() throws {
        var document = Document(size: CGSize(width: 64, height: 32))
        document.colorSettings.mode = .cmyk
        let black = try document.colorEngine().grayInk(1)
        document.layers[0].children = [
            .path(.rect(CGRect(x: 4, y: 8, width: 12, height: 12)),
                  appearance: Appearance(fills: [Fill(.solid(black))],
                                         effects: [.dropShadow(offset: CGPoint(x: 12, y: 0), blur: 2, color: black)])),
            .path(.rect(CGRect(x: 40, y: 8, width: 12, height: 12)),
                  appearance: Appearance(fills: [Fill(.solid(black))], effects: [.gaussianBlur(radius: 2)])),
        ]
        let exported = try #require(DocumentIO.data(for: document, format: .pdf).first)
        let pdf = try openPDF(exported)
        let page = try #require(pdf.page(at: 1)?.dictionary)
        let resources = try #require(PDFObject.dictionary(PDFObject.object(page, "Resources")))
        let objects = try #require(PDFObject.dictionary(PDFObject.object(resources, "XObject")))
        var masked = [Data]()
        CGPDFDictionaryApplyBlock(objects, { _, object, _ in
            if let stream = PDFObject.stream(object), let dictionary = CGPDFStreamGetDictionary(stream),
               let space = PDFColorSpace(PDFObject.object(dictionary, "ColorSpace")), space.space.model == .cmyk,
               PDFObject.stream(PDFObject.object(dictionary, "SMask")) != nil,
               let data = streamBytes(stream) { masked.append(data) }
            return true
        }, nil)
        #expect(masked.count == 2)
        for data in masked {
            let samples = Array(data)
            #expect(samples.count.isMultiple(of: 4))
            #expect(stride(from: 0, to: samples.count, by: 4).allSatisfy { samples[$0] == 0 && samples[$0 + 1] == 0 && samples[$0 + 2] == 0 })
            #expect(stride(from: 3, to: samples.count, by: 4).contains { samples[$0] > 0 })
        }
        let imported = try DocumentIO.read(exported, format: .pdf)
        #expect(imported.document.assets.count == 2)
        #expect(imported.document.assets.values.allSatisfy { $0.colorInfo.isCMYK && $0.colorInfo.hasAlpha })
    }

    @Test(arguments: [DocumentColorMode.cmyk, .rgb])
    func transparentLayerBlendsOnTheBlackPlate(_ mode: DocumentColorMode) throws {
        var document = Document(size: CGSize(width: 32, height: 32))
        document.colorSettings.mode = mode
        let engine = try document.colorEngine()
        let black = try engine.grayInk(1)
        document.layers[0].opacity = 0.5
        document.layers[0].children = [
            .path(.rect(CGRect(x: 2, y: 2, width: 20, height: 20)), appearance: Appearance(fill: .solid(black))),
            .path(.rect(CGRect(x: 10, y: 10, width: 20, height: 20)), appearance: Appearance(fill: .solid(black))),
        ]
        let data = try #require(DocumentIO.data(for: document, format: .pdf).first)
        let pdf = try openPDF(data)
        let page = try #require(pdf.page(at: 1))
        let context = try #require(CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 128,
                                             space: engine.cmykProfile.colorSpace, bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.drawPDFPage(page)
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        for (x, y) in [(5, 5), (15, 15), (27, 27)] {
            let sample = (y * 32 + x) * 4
            let channels = Array(UnsafeBufferPointer(start: pixels + sample, count: 4))
            #expect(Array(channels.prefix(3)) == [0, 0, 0])
            #expect((127...128).contains(channels[3]))
        }
        var options = ExportOptions()
        options.embedProfiles = false
        let device = try #require(DocumentIO.data(for: document, format: .pdf, options: options).first)
        let untagged = try openPDF(device)
        let dictionary = try #require(untagged.page(at: 1)?.dictionary)
        let resources = try #require(PDFObject.dictionary(PDFObject.object(dictionary, "Resources")))
        let xobjects = try #require(PDFObject.dictionary(PDFObject.object(resources, "XObject")))
        var blendSpaces: [String] = []
        CGPDFDictionaryApplyBlock(xobjects, { _, object, _ in
            if let form = PDFObject.stream(object), let formDictionary = CGPDFStreamGetDictionary(form),
               let group = PDFObject.dictionary(PDFObject.object(formDictionary, "Group")),
               let space = PDFObject.name(PDFObject.object(group, "CS")) { blendSpaces.append(space) }
            return true
        }, nil)
        #expect(blendSpaces == ["DeviceCMYK"])
    }

    @Test func embeddedCMYKProfileIsRecoveredWithoutAnOutputIntent() throws {
        var document = Document(size: CGSize(width: 32, height: 32))
        var bytes = try ColorProfile.genericCMYK.resolved().data
        // A distinct but valid press profile. Change the ICC creation date and clear its optional ID.
        bytes.replaceSubrange(24..<36, with: [0x07, 0xE8, 0, 1, 0, 2, 0, 0, 0, 0, 0, 0])
        bytes.replaceSubrange(84..<100, with: repeatElement(UInt8(0), count: 16))
        let profile = try ColorProfile.validated(iccData: bytes, as: .cmyk)
        document.colorSettings = ColorSettings(mode: .cmyk, cmykProfile: profile)
        let color = try document.colorEngine().grayInk(1)
        document.layers[0].children = [.path(.rect(document.artboards[0].frame), appearance: Appearance(fill: .solid(color)))]
        let data = try #require(DocumentIO.data(for: document, format: .pdf).first)
        let imported = try DocumentIO.read(data, format: .pdf)
        #expect(imported.warnings.isEmpty)
        #expect(imported.document.colorSettings == document.colorSettings)
        #expect(imported.document.colorSettings.cmykProfile.iccData == bytes)
    }

    private func openPDF(_ data: Data) throws -> CGPDFDocument {
        let provider = try #require(CGDataProvider(data: data as CFData))
        return try #require(CGPDFDocument(provider))
    }

    private func pageContents(_ pdf: CGPDFDocument) throws -> String {
        let page = try #require(pdf.page(at: 1)?.dictionary)
        let stream = try #require(PDFObject.stream(PDFObject.object(page, "Contents")))
        return String(decoding: try #require(streamBytes(stream)), as: UTF8.self)
    }
}

private func streamBytes(_ stream: CGPDFStreamRef) -> Data? {
    var format = CGPDFDataFormat.raw
    return CGPDFStreamCopyData(stream, &format) as Data?
}
