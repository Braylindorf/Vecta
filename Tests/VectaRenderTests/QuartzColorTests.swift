import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import VectaCore
@testable import VectaRender

@Suite struct QuartzColorTests {
    private static let blue = RGBAColor(r: 0.05, g: 0.14, b: 0.98)
    private static let green = RGBAColor(r: 0.03, g: 0.95, b: 0.15)
    private static let red = RGBAColor(r: 0.99, g: 0.16, b: 0.33)

    private func bytes(_ color: RGBAColor) -> [Int] {
        [color.r * color.a, color.g * color.a, color.b * color.a, color.a].map { Int(($0 * 255).rounded()) }
    }

    private func difference(_ pixel: [UInt8], _ expected: [Int]) -> Int {
        zip(pixel, expected).map { abs(Int($0) - $1) }.max() ?? 255
    }

    private func pixel(_ image: CGImage, _ x: Int, _ y: Int) throws -> [UInt8] {
        let data = try #require(image.dataProvider?.data as Data?)
        let offset = y * image.bytesPerRow + x * 4
        return Array(data[offset..<(offset + 4)])
    }

    private func render(_ document: Document, proof: Bool = false, background: RGBAColor? = nil,
                        destination: OutputDestination = .screen) throws -> CGImage {
        var options = ArtworkRenderOptions(region: document.artboardBounds, background: background)
        options.proofColors = proof
        return try #require(QuartzRenderer.image(of: document, options: options, destination: destination))
    }

    @Test(arguments: [ColorProfile.sRGB, .displayP3, .adobeRGB])
    func screenBytesAndProfileAreInTheDocumentWorkingSpace(profile: ColorProfile) throws {
        var doc = Document(size: CGSize(width: 32, height: 32))
        doc.colorSettings.rgbProfile = profile
        let engine = try doc.colorEngine()
        let patch = CGRect(x: 0, y: 0, width: 16, height: 32)
        doc.layers[0].children = [.path(.rect(patch), appearance: Appearance(fill: .solid(Self.green)))]
        let plain = try render(doc, background: Self.red)
        let proof = try render(doc, proof: true, background: Self.red)
        #expect(plain.colorSpace == engine.rgbProfile.colorSpace)
        #expect(proof.colorSpace == engine.rgbProfile.colorSpace)
        #expect(try difference(pixel(plain, 8, 16), bytes(Self.green)) <= 1)
        #expect(try difference(pixel(plain, 24, 16), bytes(Self.red)) <= 1)
        let fillError = try difference(pixel(proof, 8, 16), bytes(engine.proof(Self.green)))
        let backgroundError = try difference(pixel(proof, 24, 16), bytes(engine.proof(Self.red)))
        #expect(fillError <= 1, "Proofed fill error: \(fillError)")
        #expect(backgroundError <= 1, "Proofed background error: \(backgroundError)")
        #expect(try difference(pixel(proof, 8, 16), bytes(Self.green)) > 20)
        #expect(try difference(pixel(proof, 24, 16), bytes(Self.red)) > 20)
    }

    @Test func unresolvedProfilesFallBackToSRGB() throws {
        var doc = Document(size: CGSize(width: 16, height: 16))
        doc.colorSettings.rgbProfile = ColorProfile(name: "Invalid", iccData: Data([0]))
        let image = try render(doc, proof: true, background: Self.green)
        #expect(image.colorSpace == CGColorSpace(name: CGColorSpace.sRGB))
        #expect(try difference(pixel(image, 8, 8), bytes(Self.green)) <= 1)
    }

    @Test func solidsStrokesTextEffectsAndInkAreProofedBeforeBlending() throws {
        var doc = Document(size: CGSize(width: 144, height: 64))
        doc.colorSettings.rgbProfile = .displayP3
        let engine = try doc.colorEngine()
        let ink = try engine.cmyk(cyan: 1, magenta: 0, yellow: 0, black: 0)
        let rect = CGRect(x: 8, y: 12, width: 24, height: 24)
        let stroke = Node.path(.rect(rect), appearance: Appearance(fills: [Fill(.solid(Self.green), opacity: 0.5)],
                                                                   strokes: [Stroke(.solid(Self.blue), width: 6)]))
        let text = TextContent(runs: [TextRun("H", style: CharacterStyle(fontName: "Helvetica-Bold", size: 36,
                                                                         fill: .solid(Self.red)))],
                               transform: CGAffineTransform(translationX: 56, y: 44))
        let shadow = Node.path(.rect(CGRect(x: 94, y: 12, width: 24, height: 24)),
                               appearance: Appearance(fills: [Fill(.solid(ink))],
                                                     effects: [.dropShadow(offset: CGPoint(x: 0, y: 24), blur: 0, color: Self.blue)]))
        doc.layers[0].children = [stroke, Node(content: .text(text)), shadow]
        let image = try render(doc, proof: true, background: Self.red)
        let ordinary = try render(doc, background: Self.red)
        let inkError = try difference(pixel(image, 104, 20), bytes(ink))
        #expect(try pixel(image, 104, 20) == pixel(ordinary, 104, 20))
        #expect(inkError <= 1)
        let blend = try engine.proof(Self.red).mixed(with: engine.proof(Self.green), 0.5)
        let blendError = try difference(pixel(image, 20, 20), bytes(blend))
        #expect(blendError <= 1, "Proofed blend error: \(blendError)")
        let strokeError = try difference(pixel(image, 7, 20), bytes(engine.proof(Self.blue)))
        #expect(strokeError <= 1, "Proofed stroke error: \(strokeError)")
        let effectError = try difference(pixel(image, 104, 46), bytes(engine.proof(Self.blue)))
        #expect(effectError <= 1, "Proofed shadow error: \(effectError)")
        #expect(try difference(pixel(ordinary, 104, 46), bytes(Self.blue)) <= 1)
        // Use a different background when measuring fully covered text pixels.
        let textImage = try render(doc, proof: true)
        let outline = TextLayout.cached(for: text).outlines.cgPath
        let textColor = try bytes(engine.proof(Self.red))
        var covered = 0
        for y in 15..<44 {
            for x in 56..<90 {
                let interior = [-0.5, 1.5].allSatisfy { dx in
                    [-0.5, 1.5].allSatisfy { dy in outline.contains(CGPoint(x: Double(x) + dx, y: Double(y) + dy)) }
                }
                if interior {
                    covered += 1
                    let error = try difference(pixel(textImage, x, y), textColor)
                    #expect(error <= 1, "Proofed text error at (\(x), \(y)): \(error)")
                }
            }
        }
        #expect(covered > 0)
    }

    @Test func gradientProofsTheInteriorBlend() throws {
        var doc = Document(size: CGSize(width: 256, height: 64))
        doc.colorSettings.rgbProfile = .adobeRGB
        let engine = try doc.colorEngine()
        let ink = try engine.cmyk(cyan: 1, magenta: 0, yellow: 0, black: 0)
        let rgb = Gradient(stops: [GradientStop(offset: 0, color: Self.blue, midpoint: 0.35),
                                   GradientStop(offset: 1, color: Self.green)],
                           start: .zero, end: CGPoint(x: 256, y: 0))
        var mixed = rgb
        mixed.stops[0].color = ink
        var inks = mixed
        inks.stops[1].color = try engine.cmyk(cyan: 0, magenta: 1, yellow: 0, black: 0.2)
        let clustered = Gradient(stops: [GradientStop(offset: 120 / 4096, color: Self.blue),
                                         GradientStop(offset: 123 / 4096, color: Self.green)],
                                 start: .zero, end: CGPoint(x: 4096, y: 0))
        doc.layers[0].children = [rgb, mixed, inks, clustered].enumerated().map { row, gradient in
            .path(.rect(CGRect(x: 0, y: row * 16, width: 256, height: 16)),
                  appearance: Appearance(fill: .gradient(gradient)))
        }
        let proof = try render(doc, proof: true)
        let plain = try render(doc)
        let endProof = try engine.proofs(rgb.stops.map(\.color))
        var endpointsAlone = rgb
        endpointsAlone.stops[0].color = endProof[0]
        endpointsAlone.stops[1].color = endProof[1]
        let sample = try pixel(proof, 120, 8)
        #expect(difference(sample, bytes(endpointsAlone.color(at: 120.5 / 256))) > 4)
        let clusteredError = try difference(pixel(proof, 121, 56), bytes(engine.proof(clustered.color(at: 121.5 / 4096))))
        // Quartz's gradient sampling also shifts the unproofed result a few levels across this three-pixel blend.
        #expect(clusteredError <= 5, "Proofed short gradient segment error: \(clusteredError)")
        for x in stride(from: 8, to: 256, by: 13) {
            let t = (Double(x) + 0.5) / 256
            let rgbError = try difference(pixel(proof, x, 8), bytes(engine.proof(rgb.color(at: t))))
            let mixedError = try difference(pixel(proof, x, 24), bytes(engine.proof(mixed.color(at: t))))
            #expect(rgbError <= 2, "Proofed RGB gradient error at \(x): \(rgbError)")
            #expect(mixedError <= 2, "Proofed mixed gradient error at \(x): \(mixedError)")
            #expect(try pixel(proof, x, 40) == pixel(plain, x, 40))
        }
    }

    @Test func placedRGBImagesAreProofedAndCMYKImagesKeepTheirPreview() throws {
        var doc = Document(size: CGSize(width: 64, height: 32))
        doc.colorSettings.rgbProfile = .displayP3
        let engine = try doc.colorEngine()
        let rgb = try #require(ImageAsset(data: MetalTestSupport.quadrantPNG(size: 32)))
        let inkSpace = engine.cmykProfile.colorSpace
        let inks = try #require(CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
                                           space: inkSpace, bitmapInfo: CGImageAlphaInfo.none.rawValue))
        let cyan = try #require(CGColor(colorSpace: inkSpace, components: [1, 0, 0, 0, 1]))
        inks.setFillColor(cyan)
        inks.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        let inkImage = try #require(inks.makeImage())
        let inkData = try encode(inkImage, as: .tiff)
        let cmyk = try #require(ImageAsset(data: inkData))
        try #require(cmyk.colorInfo.isCMYK)
        for (i, asset) in [rgb, cmyk].enumerated() {
            doc.assets[asset.id] = asset
            doc.layers[0].children.append(Node(content: .image(ImageContent(asset: asset.id,
                size: CGSize(width: 32, height: 32), transform: CGAffineTransform(translationX: Double(i * 32), y: 0)))))
        }
        let proof = try render(doc, proof: true)
        let plain = try render(doc)
        let srgbBlue = RGBAColor(r: 0, g: 0, b: 1)
        let converted = try #require(srgbBlue.cgColor.converted(to: engine.rgbProfile.colorSpace,
                                                                intent: .defaultIntent, options: nil)?.components)
        let blue = RGBAColor(r: converted[0], g: converted[1], b: converted[2])
        let imageError = try difference(pixel(proof, 8, 24), bytes(engine.proof(blue)))
        #expect(imageError <= 1, "Proofed RGB image error: \(imageError)")
        #expect(try difference(pixel(plain, 8, 24), bytes(blue)) <= 1)
        #expect(try difference(pixel(proof, 8, 24), bytes(blue)) > 20)
        let unproofed = try pixel(plain, 48, 16)
        #expect(try pixel(proof, 48, 16) == unproofed)
        let pressPreview = RGBAColor(r: Double(unproofed[0]) / 255, g: Double(unproofed[1]) / 255,
                                     b: Double(unproofed[2]) / 255)
        #expect(try difference(unproofed, bytes(engine.proof(pressPreview))) > 5)
    }

    @Test func printIgnoresProofAndKeepsNativeK() throws {
        var doc = Document(size: CGSize(width: 48, height: 32))
        doc.colorSettings.mode = .cmyk
        let engine = try doc.colorEngine()
        let ink = try engine.grayInk(1)
        doc.layers[0].children = [
            .path(.rect(CGRect(x: 0, y: 0, width: 16, height: 32)), appearance: Appearance(fill: .solid(ink))),
            .path(.rect(CGRect(x: 16, y: 0, width: 16, height: 32)), appearance: Appearance(fill: .solid(Self.blue)))
        ]
        let plain = try render(doc, background: Self.red, destination: .print)
        let proof = try render(doc, proof: true, background: Self.red, destination: .print)
        #expect(proof.colorSpace == engine.cmykProfile.colorSpace)
        #expect(plain.dataProvider?.data as Data? == proof.dataProvider?.data as Data?)
        #expect(try pixel(proof, 8, 16) == [0, 0, 0, 255])
    }

    @Test func canvasProofsTheArtboardAndPaintsArtworkOverTheGrid() throws {
        let size = CGSize(width: 64, height: 64)
        let board = Artboard(name: "Board", frame: CGRect(x: 4, y: 4, width: 56, height: 56), background: Self.green)
        var doc = Document(artboards: [board])
        doc.colorSettings.rgbProfile = .displayP3
        doc.settings.gridSpacing = 16
        doc.settings.gridSubdivisions = 1
        let engine = try doc.colorEngine()
        doc.layers[0].children = [.path(.rect(CGRect(x: 12, y: 34, width: 12, height: 14)),
                                        appearance: Appearance(fill: .solid(Self.blue)))]
        let appearance = CanvasAppearance(pasteboard: Self.red, artboardBorder: .clear, grid: .black)
        var frame = CanvasFrame(document: doc, viewport: Viewport(center: CGPoint(x: 32, y: 32)),
                                viewSize: size, backingScale: 1, appearance: appearance,
                                showsGrid: true, showsGuides: false, showsArtboardLabels: false)
        frame.proofColors = true
        let space = engine.rgbProfile.colorSpace
        let context = try #require(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.translateBy(x: 0, y: 64)
        context.scaleBy(x: 1, y: -1)
        QuartzCanvas.draw(frame, in: context)
        let image = try #require(context.makeImage())
        let boardError = try difference(pixel(image, 8, 8), bytes(engine.proof(Self.green)))
        let artError = try difference(pixel(image, 16, 40), bytes(engine.proof(Self.blue)))
        #expect(boardError <= 1, "Proofed artboard error: \(boardError)")
        #expect(artError <= 1, "Proofed canvas paint error: \(artError)")
        #expect(try pixel(image, 16, 8) == [0, 0, 0, 255])
        let pasteboard = try #require(Self.red.cgColor.converted(to: space, intent: .defaultIntent, options: nil)?.components)
        #expect(try difference(pixel(image, 1, 1), pasteboard.map { Int(($0 * 255).rounded()) }) <= 1)

        // The canvas fallback presents its working-space composite into an sRGB bitmap.
        let srgb = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let fallback = try #require(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        fallback.translateBy(x: 0, y: 64)
        fallback.scaleBy(x: 1, y: -1)
        QuartzCanvas.draw(frame, in: fallback)
        let presented = try #require(fallback.makeImage())
        let reference = try #require(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                                               space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        reference.draw(image, in: CGRect(origin: .zero, size: size))
        let expected = try #require(reference.makeImage())
        #expect(presented.dataProvider?.data as Data? == expected.dataProvider?.data as Data?)
    }

    private func encode(_ image: CGImage, as format: UTType) throws -> Data {
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, format.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        try #require(CGImageDestinationFinalize(destination))
        return data as Data
    }
}
