import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Metal
import Testing
import VectaCore
@testable import VectaRender

/// Colour on the Metal canvas: ink gradients ramped through the colour engine, soft proofing against
/// `ColorEngine.proof`, and wide-gamut working spaces.
@Suite(.enabled(if: MetalTestSupport.context != nil, "needs a Metal device"))
@MainActor
struct MetalColorTests {
    typealias S = MetalTestSupport

    static func engine(_ settings: ColorSettings = ColorSettings()) throws -> ColorEngine { try ColorEngine(settings: settings) }

    /// 0…255 channel values of a straight colour.
    static func bytes(_ c: RGBAColor) -> [Int] { [c.r, c.g, c.b].map { Int(($0 * 255).rounded()) } }

    static func close(_ a: [Int], _ b: [Int], _ tolerance: Int) -> Bool {
        zip(a, b).allSatisfy { abs($0 - $1) <= tolerance }
    }

    /// A white document with one rectangle per paint, each 64 pt square, laid out left to right.
    static func swatches(_ paints: [Paint], settings: ColorSettings = ColorSettings()) -> Document {
        var doc = Document(size: CGSize(width: 64 * paints.count, height: 64))
        doc.colorSettings = settings
        doc.layers[0].children = paints.enumerated().map { i, paint in
            .path(.rect(CGRect(x: 64 * i, y: 0, width: 64, height: 64)), appearance: Appearance(fill: paint))
        }
        return doc
    }

    static func render(_ doc: Document, proof: Bool = false, width: Double? = nil) throws -> CGImage {
        var options = ArtworkRenderOptions(region: CGRect(x: 0, y: 0, width: width ?? doc.artboards[0].frame.width, height: 64), background: .white)
        options.proofColors = proof
        return try ArtworkRasterizer.image(of: doc, options: options)
    }

    /// The pixel's RGB in the image's own space (no colour conversion).
    static func raw(_ image: CGImage, _ x: Int, _ y: Int) throws -> [Int] {
        let data = try #require(image.dataProvider?.data as Data?)
        let o = y * image.bytesPerRow + x * 4
        return [Int(data[o]), Int(data[o + 1]), Int(data[o + 2])]
    }

    // MARK: Gradient ramps

    @Test func inkGradientRampTexelsEqualTheEngineRamp() throws {
        let engine = try Self.engine()
        let context = try #require(S.context)
        let cyan = try engine.cmyk(cyan: 1, magenta: 0, yellow: 0, black: 0)
        let magenta = try engine.cmyk(cyan: 0, magenta: 1, yellow: 0, black: 0.2)
        let gradient = Gradient(stops: [GradientStop(offset: 0, color: cyan), GradientStop(offset: 0.8, color: magenta, midpoint: 0.3),
                                        GradientStop(offset: 1, color: try engine.grayInk(0.5))],
                                start: .zero, end: CGPoint(x: 100, y: 0))
        let lease = context.ramps.lease(for: gradient, engine: engine)
        #expect(lease.isPress, "every stop has inks: the ramp is already a press colour")
        #expect(try lease.proofRow(using: engine) == lease.row)
        let texels = context.ramps.texels(row: lease.row)
        let expected = try engine.ramp(gradient, count: GradientRamps.width)
        var worst: Float = 0
        for (t, c) in zip(texels, expected) {
            let p = c.premultiplied()
            worst = max(worst, abs(t.x - p.x), abs(t.y - p.y), abs(t.z - p.z), abs(t.w - p.w))
        }
        // Half-float texels: within 2⁻¹¹ of the engine's values.
        #expect(worst <= 0.0005, "largest texel difference \(worst)")

        // Ink interpolation is not a blend of the stop previews: the midpoint of cyan → magenta differs.
        let half = expected[Int(Double(GradientRamps.width - 1) * 0.4)]
        let previewBlend = gradient.stops[0].color.mixed(with: gradient.stops[1].color, 0.5)
        let previewMid = RGBAColor(r: previewBlend.r, g: previewBlend.g, b: previewBlend.b)
        let difference = zip(Self.bytes(half), Self.bytes(previewMid)).map { abs($0 - $1) }.max() ?? 0
        print("ink ramp midpoint \(Self.bytes(half)) vs preview blend \(Self.bytes(previewMid))")
        #expect(difference >= 4, "the test would not tell ink blends from preview blends")
    }

    @Test func rgbGradientRampTexelsEqualTheStopBlend() throws {
        let context = try #require(S.context)
        let gradient = Gradient(stops: [GradientStop(offset: 0.1, color: RGBAColor(r: 1, g: 0.2, b: 0, a: 0.5)),
                                        GradientStop(offset: 1, color: RGBAColor(r: 0, g: 0.4, b: 1), midpoint: 0.7)],
                                start: .zero, end: CGPoint(x: 1, y: 0))
        let lease = context.ramps.lease(for: gradient, engine: try Self.engine())
        #expect(!lease.isPress)
        let texels = context.ramps.texels(row: lease.row)
        for i in stride(from: 0, to: GradientRamps.width, by: 31) {
            let p = gradient.color(at: Double(i) / Double(GradientRamps.width - 1)).premultiplied()
            let t = texels[i]
            #expect(max(abs(t.x - p.x), abs(t.y - p.y), abs(t.z - p.z), abs(t.w - p.w)) <= 0.0005, "texel \(i)")
        }
    }

    @Test func inkGradientDrawsTheEngineRamp() throws {
        let engine = try Self.engine()
        let cyan = try engine.cmyk(cyan: 1, magenta: 0, yellow: 0, black: 0)
        let magenta = try engine.cmyk(cyan: 0, magenta: 1, yellow: 0, black: 0)
        let gradient = Gradient(stops: [GradientStop(offset: 0, color: cyan), GradientStop(offset: 1, color: magenta)],
                                start: CGPoint(x: 0, y: 32), end: CGPoint(x: 256, y: 32))
        var doc = Document(size: CGSize(width: 256, height: 64))
        doc.layers[0].children = [.path(.rect(CGRect(x: 0, y: 0, width: 256, height: 64)), appearance: Appearance(fill: .gradient(gradient)))]
        let image = try Self.render(doc)
        let ramp = try engine.ramp(gradient, count: 4096)
        var worst = 0
        for x in stride(from: 4, to: 252, by: 8) {
            let t = (Double(x) + 0.5) / 256
            let expected = Self.bytes(ramp[Int((t * 4095).rounded())])
            let got = try Self.raw(image, x, 32)
            worst = max(worst, zip(expected, got).map { abs($0 - $1) }.max() ?? 0)
        }
        #expect(worst <= 2, "largest channel difference \(worst)")
    }

    // MARK: Proof colours

    @Test func proofColorsMatchTheEngineOnSolidsAndLeaveInksAlone() throws {
        let engine = try Self.engine()
        let rgb = [RGBAColor(r: 0, g: 0, b: 1), RGBAColor(r: 0.1, g: 0.9, b: 0.2), RGBAColor(r: 1, g: 0.5, b: 0), RGBAColor(r: 0.5, g: 0.5, b: 0.5)]
        let ink = try engine.cmyk(cyan: 0.7, magenta: 0.1, yellow: 0, black: 0.1)
        let doc = Self.swatches((rgb + [ink]).map { .solid($0) })
        let plain = try Self.render(doc)
        let proofed = try Self.render(doc, proof: true)
        var worstEngine = 0, shift = 0
        for (i, color) in rgb.enumerated() {
            let x = 64 * i + 32
            #expect(Self.close(try Self.raw(plain, x, 32), Self.bytes(color), 1), "without proofing RGB shows as it is")
            let got = try Self.raw(proofed, x, 32)
            let exact = Self.bytes(try engine.proof(color))
            worstEngine = max(worstEngine, zip(got, exact).map { abs($0 - $1) }.max() ?? 0)
            shift = max(shift, zip(got, Self.bytes(color)).map { abs($0 - $1) }.max() ?? 0)
        }
        #expect(worstEngine <= 1)
        #expect(shift >= 20, "saturated blue is out of the press gamut, so the proof must move it")
        // A colour with inks is already a press colour: proofing leaves it alone.
        let inkX = 64 * rgb.count + 32
        #expect(try Self.raw(proofed, inkX, 32) == Self.bytes(ink))
        #expect(try Self.raw(plain, inkX, 32) == Self.bytes(ink))
    }

    @Test func proofColorsApplyToGradientsAndImages() throws {
        let engine = try Self.engine()
        // An RGB gradient: every sample is proofed.
        let gradient = Gradient(stops: [GradientStop(offset: 0, color: RGBAColor(r: 0, g: 0.2, b: 1)), GradientStop(offset: 1, color: RGBAColor(r: 0, g: 1, b: 0.3))],
                                start: CGPoint(x: 0, y: 32), end: CGPoint(x: 256, y: 32))
        var doc = Document(size: CGSize(width: 256, height: 64))
        doc.layers[0].children = [.path(.rect(CGRect(x: 0, y: 0, width: 256, height: 64)), appearance: Appearance(fill: .gradient(gradient)))]
        let proofed = try Self.render(doc, proof: true)
        var worstExact = 0
        for x in stride(from: 4, to: 252, by: 16) {
            let c = gradient.color(at: (Double(x) + 0.5) / 256)
            let got = try Self.raw(proofed, x, 32)
            worstExact = max(worstExact, zip(got, Self.bytes(try engine.proof(c))).map { abs($0 - $1) }.max() ?? 0)
        }
        #expect(worstExact <= 1)

        // A gradient mixing an ink stop with an RGB stop is proofed on the CPU, exactly.
        let cyan = try engine.cmyk(cyan: 1, magenta: 0, yellow: 0, black: 0)
        let mixed = Gradient(stops: [GradientStop(offset: 0, color: cyan), GradientStop(offset: 1, color: RGBAColor(r: 1, g: 0, b: 0.2))],
                             start: CGPoint(x: 0, y: 32), end: CGPoint(x: 256, y: 32))
        doc.layers[0].children = [.path(.rect(CGRect(x: 0, y: 0, width: 256, height: 64)), appearance: Appearance(fill: .gradient(mixed)))]
        let mixedImage = try Self.render(doc, proof: true)
        let expected = try engine.proofs(try engine.ramp(mixed, count: 4096))
        var worstMixed = 0
        for x in stride(from: 4, to: 252, by: 16) {
            let e = Self.bytes(expected[Int(((Double(x) + 0.5) / 256 * 4095).rounded())])
            worstMixed = max(worstMixed, zip(try Self.raw(mixedImage, x, 32), e).map { abs($0 - $1) }.max() ?? 0)
        }
        #expect(worstMixed <= 2, "mixed gradient within \(worstMixed) of the engine's proofs")

        // A placed image: each quadrant shows its colour's proof.
        var imageDoc = Document(size: CGSize(width: 64, height: 64))
        let asset = try #require(ImageAsset(data: S.quadrantPNG(size: 64)))
        imageDoc.assets[asset.id] = asset
        imageDoc.layers[0].children = [Node(content: .image(ImageContent(asset: asset.id, size: CGSize(width: 64, height: 64))))]
        let plain = try Self.render(imageDoc)
        let image = try Self.render(imageDoc, proof: true)
        for (x, y, color) in [(16, 16, RGBAColor(r: 1, g: 0, b: 0)), (48, 16, RGBAColor(r: 0, g: 1, b: 0)), (16, 48, RGBAColor(r: 0, g: 0, b: 1))] {
            #expect(try Self.raw(plain, x, y) == Self.bytes(color))
            let got = try Self.raw(image, x, y)
            #expect(try Self.close(got, Self.bytes(engine.proof(color)), 1))
        }
    }

    @Test func cmykImageKeepsItsPressPreview() throws {
        let space = try #require(CGColorSpace(name: CGColorSpace.genericCMYK))
        let cg = try #require(CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8,
                                        bytesPerRow: 128, space: space, bitmapInfo: CGImageAlphaInfo.none.rawValue))
        cg.setFillColor([0.83, 0.12, 0.64, 0.02, 1])
        cg.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        let bytes = NSMutableData()
        let writer = try #require(CGImageDestinationCreateWithData(bytes, UTType.tiff.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(writer, try #require(cg.makeImage()), nil)
        #expect(CGImageDestinationFinalize(writer))
        let asset = try #require(ImageAsset(data: bytes as Data))
        #expect(asset.colorInfo.isCMYK)
        var doc = Document(size: CGSize(width: 64, height: 64))
        doc.assets[asset.id] = asset
        doc.layers[0].children = [Node(content: .image(ImageContent(asset: asset.id, size: CGSize(width: 64, height: 64))))]
        let plain = try Self.raw(Self.render(doc), 32, 32)
        #expect(plain != [255,255,255])
        #expect(try Self.raw(Self.render(doc, proof: true), 32, 32) == plain)
    }

    @Test func proofingTheCanvasNeedsNoRebuild() async throws {
        let engine = try Self.engine()
        let doc = Self.swatches([.solid(RGBAColor(r: 0, g: 0, b: 1)), .solid(try engine.cmyk(cyan: 0, magenta: 1, yellow: 1, black: 0))])
        let renderer = try CanvasRenderer()
        var frame = CanvasFrame(document: doc, viewport: Viewport(zoom: 1, center: CGPoint(x: 64, y: 32)), viewSize: CGSize(width: 128, height: 64),
                                backingScale: 1, showsGuides: false, showsArtboardLabels: false)
        _ = try renderer.renderOffscreen(frame)
        let scene = renderer.sceneIdentity
        frame.proofColors = true
        let (image, _) = try renderer.renderOffscreen(frame)
        #expect(renderer.sceneIdentity == scene, "proofing reuses the scene geometry")
        let proofed = try #require(image)
        let blue = S.pixel(proofed, 32, 32)
        let expected = Self.bytes(try engine.proof(RGBAColor(r: 0, g: 0, b: 1)))
        #expect(Self.close(Array(blue.prefix(3)), expected, 3), "\(blue) vs \(expected)")
    }

    // MARK: Wide gamut

    @Test func wideGamutDocumentsDrawInTheirWorkingSpace() throws {
        var settings = ColorSettings()
        settings.rgbProfile = ColorProfile(.displayP3)
        let engine = try Self.engine(settings)
        var doc = Self.swatches([.solid(RGBAColor(r: 1, g: 0, b: 0))], settings: settings)
        let asset = try #require(ImageAsset(data: S.quadrantPNG(size: 64)))
        doc.assets[asset.id] = asset
        doc.layers[0].children.append(Node(content: .image(ImageContent(asset: asset.id, size: CGSize(width: 64, height: 64)))))
        doc.layers[0].children[1].updateImageTransform(CGAffineTransform(translationX: 64, y: 0))
        let image = try Self.render(doc, width: 128)
        #expect(image.colorSpace?.name == CGColorSpace.displayP3, "the image is tagged with the working space")
        // Document colours are values in the working space: P3 red stays (255, 0, 0), wider than sRGB red.
        #expect(try Self.raw(image, 32, 32) == [255, 0, 0])
        // An sRGB image is converted into the working space as it is decoded.
        let srgbRed = try #require(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1).converted(to: engine.canvasColorSpace, intent: .relativeColorimetric, options: nil)?.components)
        let expected = srgbRed.prefix(3).map { Int(($0 * 255).rounded()) }
        let got = try Self.raw(image, 64 + 16, 16)
        #expect(Self.close(got, expected, 2), "sRGB red in P3: \(got) vs \(expected)")

        // The canvas tags its pixels the same way.
        let renderer = try CanvasRenderer()
        let frame = CanvasFrame(document: doc, viewport: Viewport(zoom: 1, center: CGPoint(x: 64, y: 32)), viewSize: CGSize(width: 128, height: 64),
                                backingScale: 1, showsGuides: false, showsArtboardLabels: false)
        let canvas = try #require(try renderer.renderOffscreen(frame).image)
        #expect(canvas.colorSpace?.name == CGColorSpace.displayP3)
    }

    /// Whether wide-gamut documents need a deeper target than 8 bits: the colour difference between adjacent
    /// 8-bit codes along every primary, secondary and gray ramp, in each working space. Display P3 and Adobe RGB
    /// codes are no coarser than sRGB's in the regions that band (gradients through dark and mid tones), and
    /// their largest steps stay within the same small factor of sRGB's, so the 8-bit targets stay.
    @Test func eightBitStepsInWideGamutSpacesStayCloseToSRGB() throws {
        func steps(_ profile: ColorProfile) throws -> (max: Double, p99: Double) {
            var settings = ColorSettings()
            settings.rgbProfile = profile
            let engine = try Self.engine(settings)
            let directions: [(Double, Double, Double)] = [(1, 0, 0), (0, 1, 0), (0, 0, 1), (1, 1, 0), (0, 1, 1), (1, 0, 1), (1, 1, 1)]
            var deltas: [Double] = []
            for (r, g, b) in directions {
                let colors = (0...255).map { (v: Int) -> RGBAColor in
                    let value = Double(v)
                    return RGBAColor(r: r * value / 255, g: g * value / 255, b: b * value / 255)
                }
                let labs = try engine.labs(colors)
                for i in 1..<labs.count { deltas.append(labs[i].distance(to: labs[i - 1])) }
            }
            deltas.sort()
            return (deltas.last ?? 0, deltas[Int(Double(deltas.count - 1) * 0.99)])
        }
        let srgb = try steps(.sRGB), p3 = try steps(ColorProfile(.displayP3)), adobe = try steps(ColorProfile(.adobeRGB))
        print(String(format: "8-bit step ΔE*ab: sRGB max %.2f p99 %.2f; Display P3 max %.2f p99 %.2f; Adobe RGB max %.2f p99 %.2f",
                     srgb.max, srgb.p99, p3.max, p3.p99, adobe.max, adobe.p99))
        #expect(p3.max <= srgb.max * 1.5 && adobe.max <= srgb.max * 1.5)
        #expect(p3.p99 <= srgb.p99 * 1.5 && adobe.p99 <= srgb.p99 * 1.5)
    }
}

private extension Node {
    mutating func updateImageTransform(_ t: CGAffineTransform) {
        if case .image(var i) = content { i.transform = t; content = .image(i) }
    }
}
