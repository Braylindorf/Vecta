import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Testing
import VectaCore
import VectaIO
import VectaRender

@Suite struct PDFCodecTests {
    @Test func roundTripRetainsVectorsGradientsAndPageGeometry() throws {
        let first = CGRect(x: 12, y: 20, width: 80, height: 60)
        let second = CGRect(x: 112, y: 21, width: 30, height: 26)
        let gradient = Gradient(stops: [GradientStop(offset: 0, color: RGBAColor(hex: 0xFF0000)),
                                        GradientStop(offset: 1, color: RGBAColor(hex: 0x0000FF))],
                                start: CGPoint(x: 25, y: 35), end: CGPoint(x: 72, y: 35))
        let shape = Node.path(.rect(CGRect(x: 22, y: 30, width: 54, height: 32)), appearance: Appearance(
            fill: .gradient(gradient), stroke: Stroke(.solid(.black), width: 2)))
        let document = Document(artboards: [Artboard(name: "Portfolio", frame: first, background: .white),
                                            Artboard(name: "Detail", frame: second)],
                                layers: [Layer(name: "Artwork", children: [shape])])
        let data = try #require(DocumentIO.data(for: document, format: .pdf,
                                                options: ExportOptions(scope: .artboards([0, 1]))).first)
        let provider = try #require(CGDataProvider(data: data as CFData))
        let pdf = try #require(CGPDFDocument(provider))
        #expect(pdf.numberOfPages == 2)
        #expect(pdf.page(at: 1)?.getBoxRect(.mediaBox) == CGRect(origin: .zero, size: first.size))
        #expect(pdf.page(at: 2)?.getBoxRect(.mediaBox) == CGRect(origin: .zero, size: second.size))
        let imported = try DocumentIO.read(data, format: .pdf, name: "Portfolio")
        #expect(imported.warnings.isEmpty)
        #expect(imported.document.artboards.map(\.frame.origin.x) == [0, 120])
        #expect(imported.document.assets.isEmpty)
        let nodes = flattened(imported.document)
        #expect(nodes.contains { $0.appearance.fill?.paint.gradient != nil })
        #expect(nodes.contains { $0.appearance.stroke?.width == 2 })
        let before = try #require(QuartzRenderer.image(of: document, options: ArtworkRenderOptions(region: first, background: .white)))
        let after = try #require(QuartzRenderer.image(of: imported.document,
                                                      options: ArtworkRenderOptions(region: imported.document.artboards[0].frame,
                                                                                    background: .white)))
        for (x, y) in [(3, 2), (10, 20), (16, 25), (30, 27), (58, 20), (75, 30)] {
            #expect(zip(pixel(before, x, y), pixel(after, x, y)).allSatisfy { abs(Int($0) - Int($1)) <= 5 })
        }
    }

    @Test func plainTextExportsAsTextAndOutliningIsOptional() throws {
        var doc = Document(size: CGSize(width: 120, height: 80))
        let text = TextContent("Vector", style: CharacterStyle(fontName: "Helvetica", size: 18), at: CGPoint(x: 11, y: 33))
        doc.layers[0].children = [Node(content: .text(text), appearance: Appearance(fill: .solid(.black)))]
        let exported = try #require(DocumentIO.data(for: doc, format: .pdf).first)
        let editable = try DocumentIO.read(exported, format: .pdf)
        let pieces = flattened(editable.document).compactMap(\.text)
        #expect(editable.warnings.isEmpty)
        #expect(pieces.map(\.string).joined() == "Vector")
        #expect(abs((pieces.first?.transform.ty ?? 0) - 33) < 0.01)

        let outlined = try #require(DocumentIO.data(for: doc, format: .pdf, options: ExportOptions(outlineText: true)).first)
        let vectors = flattened(try DocumentIO.read(outlined, format: .pdf).document)
        #expect(vectors.contains { $0.pathContent != nil })
        #expect(vectors.allSatisfy { $0.text == nil })

        let before = try #require(QuartzRenderer.image(of: doc, options: ArtworkRenderOptions(region: doc.artboards[0].frame)))
        let b = try #require(before.dataProvider?.data) as Data
        #expect(stride(from: 3, to: b.count, by: 4).contains { b[$0] > 240 })
    }

    @Test func graphicsOperatorsFormsShadingAndPageRotation() throws {
        let content = """
        q 1 0 0 1 2 3 cm /Blend gs
        0.25 g 1 0 0 RG 2 w 1 J 2 j 4 M [3 2] 1 d
        0 0 m 9 0 l 14 1 14 4 14 9 c 8 12 4 10 v 1 9 0 7 y h B*
        Q
        q 10 10 38 42 re 18 18 12 12 re W* n /Ax sh Q
        q 1 0 0 1 43 11 cm /Form Do Q
        q /Pattern cs /Rad scn 20 50 22 12 re f Q
        BT /Font 8 Tf 1 0 0 1 16 54 Tm [(A) -100 (B)] TJ 0 -8 TD (C) Tj (D) ' ET
        """
        let resources = """
        << /ExtGState << /Blend << /ca 0.5 /CA 0.75 /BM /Multiply >> >>
        /Font << /Font << /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >> >>
        /XObject << /Form 5 0 R >> /Shading << /Ax 6 0 R >> /Pattern << /Rad 7 0 R >> >>
        """
        let form = stream("0 1 1 0 k 0 0 8 8 re f", attributes: "/Type /XObject /Subtype /Form /BBox [0 0 8 8] /Matrix [1 0 0 1 3 2]")
        let axial = "<< /ShadingType 2 /ColorSpace /DeviceRGB /Coords [10 10 48 10] /Function 8 0 R /Extend [true true] >>"
        let radial = """
        << /PatternType 2 /Shading << /ShadingType 3 /ColorSpace /DeviceRGB /Coords [30 55 0 30 55 18]
        /Function 8 0 R /Extend [true true] >> >>
        """
        let function = "<< /FunctionType 2 /Domain [0 1] /C0 [1 0 0] /C1 [0 0 1] /N 2 >>"
        let data = makePDF(content, resources: resources, page: "/MediaBox [0 0 90 80] /CropBox [10 7 70 57] /Rotate 90",
                           additions: [form, axial, radial, function])
        let result = try DocumentIO.read(data, format: .ai)
        #expect(result.warnings.count == 1 && result.warnings.first?.contains("Generic CMYK was assumed") == true)
        #expect(result.document.artboards[0].frame.size == CGSize(width: 50, height: 60))
        let nodes = flattened(result.document)
        let stroke = try #require(nodes.compactMap { $0.appearance.stroke }.first)
        #expect(stroke.cap == .round && stroke.join == .bevel && stroke.miterLimit == 4)
        #expect(stroke.dashes == [3, 2] && stroke.dashPhase == 1 && stroke.opacity == 0.75)
        #expect(nodes.contains { $0.blendMode == .multiply && $0.appearance.fill?.opacity == 0.5 })
        #expect(nodes.contains { $0.pathContent?.fillRule == .evenOdd })
        #expect(nodes.contains { $0.appearance.fill?.paint.gradient?.kind == .linear })
        #expect(nodes.contains { $0.appearance.fill?.paint.gradient?.kind == .radial })
        #expect(nodes.compactMap(\.text).map(\.string).joined() == "ABCD")
        #expect(nodes.contains { $0.appearance.fill?.paint.solidColor?.r ?? 0 > 0.8 })
    }

    @Test func imagesAndSoftMasksImportAsAssets() throws {
        let image = stream("FF00000000FF>", attributes: "/Type /XObject /Subtype /Image /Width 2 /Height 1 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /ASCIIHexDecode /SMask 6 0 R")
        let mask = stream("FF00>", attributes: "/Type /XObject /Subtype /Image /Width 2 /Height 1 /ColorSpace /DeviceGray /BitsPerComponent 8 /Filter /ASCIIHexDecode")
        let data = makePDF("q 20 0 0 10 4 5 cm /Image Do Q", resources: "<< /XObject << /Image 5 0 R >> >>",
                           additions: [image, mask])
        let result = try DocumentIO.read(data, format: .pdf)
        #expect(result.warnings.isEmpty)
        #expect(result.document.assets.count == 1)
        let asset = try #require(result.document.assets.values.first)
        #expect(asset.pixelSize == CGSize(width: 2, height: 1))
        let bitmap = try #require(QuartzRenderer.image(of: result.document, options: ArtworkRenderOptions(region: result.document.artboards[0].frame)))
        #expect(pixel(bitmap, 7, 65) == [255, 0, 0, 255])
        #expect(pixel(bitmap, 21, 65)[3] == 0)
    }

    @Test func unsupportedContentProvidesReadableWarnings() throws {
        let resources = "<< /Font << /X << /Type /Font /Subtype /Type1 /BaseFont /MissingVectaFont >> >> >>"
        let limited = try DocumentIO.read(makePDF("BT /X 12 Tf (hidden) Tj ET", resources: resources), format: .pdf)
        #expect(limited.warnings.contains { $0.contains("MissingVectaFont") && $0.contains("skipped") })
        do {
            _ = try DocumentIO.read(Data("not a PDF".utf8), format: .ai)
            Issue.record("An Illustrator file with no PDF representation opened.")
        } catch {
            #expect(String(describing: error).contains("Create PDF Compatible File"))
        }
    }

    @Test func shadowDirectionSurvivesPrintingThroughARotatedCTM() throws {
        let region = CGRect(x: 0, y: 0, width: 80, height: 80)
        let red = RGBAColor(hex: 0xFF0000)
        let path = Node.path(.rect(CGRect(x: 10, y: 10, width: 12, height: 12)),
                             appearance: Appearance(fills: [Fill(.solid(.black))],
                                                    effects: [.dropShadow(offset: CGPoint(x: 4, y: 9), blur: 0, color: red)]))
        let document = Document(artboards: [Artboard(name: "Shadow", frame: region)],
                                layers: [Layer(name: "Artwork", children: [path])])
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        func bitmap() throws -> CGContext {
            try #require(CGContext(data: nil, width: 80, height: 80, bitsPerComponent: 8, bytesPerRow: 0,
                                   space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        }
        func drawRotated(into context: CGContext) {
            context.translateBy(x: 80, y: 80)
            context.scaleBy(x: 1, y: -1)
            context.rotate(by: .pi / 2)
            QuartzRenderer.draw(document, in: context)
        }
        let direct = try bitmap()
        drawRotated(into: direct)
        let reference = try #require(direct.makeImage())

        let data = NSMutableData()
        let consumer = try #require(CGDataConsumer(data: data))
        var box = region
        let pdf = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        pdf.beginPDFPage(nil)
        drawRotated(into: pdf)
        pdf.endPDFPage()
        pdf.closePDF()
        let provider = try #require(CGDataProvider(data: data))
        let readback = try #require(CGPDFDocument(provider))
        let page = try #require(readback.page(at: 1))
        let flattened = try bitmap()
        flattened.drawPDFPage(page)
        let actual = try #require(flattened.makeImage())
        #expect(pixel(reference, 54, 18) == [255, 0, 0, 255])
        #expect(pixel(actual, 54, 18) == pixel(reference, 54, 18))
        #expect(pixel(actual, 62, 14) == [0, 0, 0, 255])
        #expect(pixel(actual, 72, 20)[3] == 0)
    }

    @Test func jpegStreamsKeepTheirEncodedBytes() throws {
        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let bitmap = try #require(CGContext(data: nil, width: 3, height: 2, bitsPerComponent: 8, bytesPerRow: 0,
                                            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        bitmap.setFillColor(RGBAColor(hex: 0x00FFFF).cgColor)
        bitmap.fill(CGRect(x: 0, y: 0, width: 3, height: 2))
        let encoded = NSMutableData()
        let output = try #require(CGImageDestinationCreateWithData(encoded, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(output, try #require(bitmap.makeImage()), nil)
        #expect(CGImageDestinationFinalize(output))
        let hex = (encoded as Data).map { String(format: "%02X", $0) }.joined() + ">"
        let image = stream(hex, attributes: """
        /Type /XObject /Subtype /Image /Width 3 /Height 2 /ColorSpace /DeviceRGB
        /BitsPerComponent 8 /Filter [/ASCIIHexDecode /DCTDecode]
        """)
        let data = makePDF("/Image Do", resources: "<< /XObject << /Image 5 0 R >> >>", additions: [image])
        let result = try DocumentIO.read(data, format: .pdf)
        #expect(result.warnings.isEmpty)
        #expect(result.document.assets.values.first?.data == encoded as Data)
    }

    @Test func recursiveFormsAreSkippedSafely() throws {
        let form = stream("/Recursive Do 1 0 0 rg 0 0 6 6 re f", attributes: """
        /Type /XObject /Subtype /Form /BBox [0 0 6 6] /Resources << /XObject << /Recursive 5 0 R >> >>
        """)
        let data = makePDF("/Recursive Do", resources: "<< /XObject << /Recursive 5 0 R >> >>", additions: [form])
        let result = try DocumentIO.read(data, format: .pdf)
        #expect(result.warnings.contains { $0.contains("recursive") })
        #expect(flattened(result.document).contains { $0.appearance.fill?.paint.solidColor?.r == 1 })
    }

    @Test func illustratedPageReimportsAsCompactEditableArtwork() throws {
        let frame = CGRect(x: 0, y: 0, width: 192, height: 120)
        let red = RGBAColor(hex: 0xD9325D), blue = RGBAColor(hex: 0x364DE0)
        let stops = [GradientStop(offset: 0, color: red), GradientStop(offset: 1, color: blue)]
        let star = Node.path(.star(center: CGPoint(x: 36, y: 33), outerRadius: 28, innerRadius: 13, points: 5),
                             appearance: Appearance(fills: [Fill(.gradient(Gradient(stops: stops,
                                start: CGPoint(x: 10, y: 20), end: CGPoint(x: 62, y: 45))))],
                                strokes: [Stroke(.solid(.black), width: 2, dashes: [3, 2])],
                                effects: [.dropShadow(offset: CGPoint(x: 4, y: 5), blur: 2, color: .black.withAlpha(0.45))]))
        let center = CGPoint(x: 68, y: 40)
        var circle = Node.path(.ellipse(in: CGRect(x: 48, y: 20, width: 40, height: 40)),
                               appearance: Appearance(fill: .gradient(Gradient(kind: .radial, stops: stops,
                                start: center, end: CGPoint(x: 88, y: 40))),
                                stroke: Stroke(.solid(.black), width: 4, alignment: .inside)))
        circle.blendMode = .multiply
        var clipped = Node.group([
            .path(.rect(CGRect(x: 100, y: 6, width: 76, height: 56)), appearance: Appearance(fill: .solid(blue))),
            .path(.ellipse(in: CGRect(x: 110, y: 16, width: 48, height: 44)), appearance: Appearance(fill: .solid(red))),
        ], isClipGroup: true)
        clipped.opacity = 0.8
        let text = Node(content: .text(TextContent("Vecta print", style: CharacterStyle(fontName: "Helvetica-Bold", size: 20),
                                                   at: CGPoint(x: 8, y: 88))), appearance: Appearance(fill: .solid(.black)))
        let arrow = Node.path(.polygon([CGPoint(x: 10, y: 106), CGPoint(x: 100, y: 106)], closed: false),
                              appearance: Appearance(strokes: [Stroke(.solid(blue), width: 3, endArrow: .triangle)]))
        let rect = Node.path(.rect(CGRect(x: 120, y: 74, width: 60, height: 36)), appearance: Appearance(fill: .solid(red)))
        let document = Document(artboards: [Artboard(name: "Print", frame: frame)],
                                layers: [Layer(name: "Artwork", children: [star, circle, clipped, text, arrow, rect])])
        let data = try #require(DocumentIO.data(for: document, format: .pdf).first)
        let result = try DocumentIO.read(data, format: .pdf)
        let nodes = flattened(result.document)
        #expect(nodes.count <= 14)
        #expect(nodes.compactMap(\.text).map(\.string) == ["Vecta print"])
        #expect(result.warnings.isEmpty)
        let render = ArtworkRenderOptions(region: frame, background: .white)
        let original = try #require(QuartzRenderer.image(of: document, options: render))
        let reopened = try #require(QuartzRenderer.image(of: result.document, options: render))
        let a = try #require(original.dataProvider?.data) as Data
        let b = try #require(reopened.dataProvider?.data) as Data
        #expect(a.count == b.count)
        let difference = zip(a, b).map { abs(Int($0) - Int($1)) }
        let mean = Double(difference.reduce(0, +)) / Double(difference.count)
        #expect(mean < 0.03)
    }

    static func makePDF(_ content: String, resources: String = "<< >>", page: String = "/MediaBox [0 0 100 80]",
                        additions: [String] = []) -> Data {
        let objects = ["<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
                       "<< /Type /Page /Parent 2 0 R \(page) /Resources \(resources) /Contents 4 0 R >>",
                       Self.stream(content)] + additions
        var data = Data("%PDF-1.7\n".utf8)
        var offsets: [Int] = []
        for (i, object) in objects.enumerated() {
            offsets.append(data.count)
            data.append(contentsOf: "\(i + 1) 0 obj\n\(object)\nendobj\n".utf8)
        }
        let xref = data.count
        data.append(contentsOf: "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n".utf8)
        for offset in offsets { data.append(contentsOf: String(format: "%010d 00000 n \n", offset).utf8) }
        data.append(contentsOf: "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8)
        return data
    }

    static func stream(_ data: String, attributes: String = "") -> String {
        "<< /Length \(data.utf8.count) \(attributes) >>\nstream\n\(data)\nendstream"
    }

    private func makePDF(_ content: String, resources: String = "<< >>", page: String = "/MediaBox [0 0 100 80]",
                         additions: [String] = []) -> Data {
        Self.makePDF(content, resources: resources, page: page, additions: additions)
    }

    private func stream(_ data: String, attributes: String = "") -> String { Self.stream(data, attributes: attributes) }

    private func flattened(_ document: Document) -> [Node] {
        var all: [Node] = []
        document.forEachNode { node, _ in all.append(node) }
        return all
    }

    private func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> [UInt8] {
        guard let data = image.dataProvider?.data as Data? else { return [] }
        let offset = y * image.bytesPerRow + x * 4
        return Array(data[offset..<(offset + 4)])
    }
}
