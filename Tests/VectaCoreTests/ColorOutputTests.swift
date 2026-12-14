import CoreGraphics
import Foundation
import ImageIO
import Testing
import VectaCore

@Suite struct ColorOutputTests {
    let engine: ColorEngine
    init() throws { engine = try ColorFixtures.engine() }

    /// A CMYK bitmap context in the document's CMYK ICC space.
    func cmykContext(width: Int, height: Int, bits: Int) throws -> CGContext {
        let info = CGImageAlphaInfo.none.rawValue | (bits == 16 ? CGBitmapInfo.byteOrder16Little.rawValue : 0)
        return try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: bits,
                                      bytesPerRow: width * 4 * bits / 8, space: engine.cmykProfile.colorSpace, bitmapInfo: info))
    }

    @Test func printColoursCarryInkValuesInTheCMYKSpace() throws {
        let k = try engine.cmyk(cyan: 0, magenta: 0, yellow: 0, black: 1)
        let print = engine.cgColor(k, for: .print)
        #expect(print.colorSpace?.model == .cmyk)
        #expect(print.colorSpace?.copyICCData() as Data? == engine.cmykProfile.data)
        #expect(print.components == [0, 0, 0, 1, 1])
        let screen = engine.cgColor(k, for: .screen)
        #expect(screen.colorSpace?.model == .rgb)
        #expect(screen.components?.map(Double.init) == [k.r, k.g, k.b, 1])
        // RGB colours stay RGB in the document's RGB profile even for print.
        let rgb = engine.cgColor(RGBAColor(hex: 0x3366CC, a: 0.5), for: .print)
        #expect(rgb.colorSpace?.name == CGColorSpace.sRGB)
        #expect(rgb.components?.last == 0.5)
        // Gray and spot print as their process values.
        #expect(engine.cgColor(try engine.grayInk(0.4), for: .print).components == [0, 0, 0, 0.4, 1])
        let spot = try engine.spot(name: "Orange", tint: 0.5, cyan: 0, magenta: 0.6, yellow: 1, black: 0)
        #expect(engine.cgColor(spot, for: .print).components == [0, 0.3, 0.5, 0, 1])
        #expect(engine.outputColorSpace(for: spot, destination: .print).model == .cmyk)
        #expect(engine.outputColorSpace(for: spot, destination: .screen).model == .rgb)
    }

    @Test func inkValuesSurviveACMYKBitmapContextExactly() throws {
        let ctx8 = try cmykContext(width: 4, height: 1, bits: 8)
        let ctx16 = try cmykContext(width: 4, height: 1, bits: 16)
        let colors = [try engine.cmyk(cyan: 0, magenta: 0, yellow: 0, black: 1),
                      try engine.cmyk(cyan: 0.2, magenta: 0.4, yellow: 0.6, black: 0.8),
                      try engine.grayInk(0.5), try engine.cmyk(cyan: 0, magenta: 0, yellow: 0, black: 0)]
        for ctx in [ctx8, ctx16] {
            for (i, color) in colors.enumerated() {
                ctx.setFillColor(engine.cgColor(color, for: .print))
                ctx.fill(CGRect(x: i, y: 0, width: 1, height: 1))
            }
        }
        let p8 = try #require(ctx8.data).assumingMemoryBound(to: UInt8.self)
        #expect((0..<16).map { p8[$0] } == [0, 0, 0, 255, 51, 102, 153, 204, 0, 0, 0, 128, 0, 0, 0, 0])
        let p16 = try #require(ctx16.data).assumingMemoryBound(to: UInt16.self)
        #expect((0..<4).map { p16[$0] } == [0, 0, 0, 65535], "100% K paints only the K plate")
        #expect((4..<8).map { p16[$0] } == [13107, 26214, 39321, 52428])
    }

    @Test func inkGradientsStayOnTheirPlates() throws {
        let gradient = Gradient(stops: [GradientStop(offset: 0, color: try engine.grayInk(1), midpoint: 0.3),
                                        GradientStop(offset: 1, color: try engine.cmyk(cyan: 0, magenta: 0, yellow: 0, black: 0))],
                                start: .zero, end: CGPoint(x: 64, y: 0))
        let cg = try engine.cgGradient(gradient, for: .print)
        let ctx = try cmykContext(width: 64, height: 1, bits: 8)
        ctx.drawLinearGradient(cg, start: .zero, end: CGPoint(x: 64, y: 0), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        let p = try #require(ctx.data).assumingMemoryBound(to: UInt8.self)
        let cmy = (0..<64).flatMap { [p[$0 * 4], p[$0 * 4 + 1], p[$0 * 4 + 2]] }
        #expect(cmy.allSatisfy { $0 == 0 }, "a black-to-paper blend uses black ink only")
        let k = (0..<64).map { Double(p[$0 * 4 + 3]) / 255 }
        #expect(k[0] > 0.97 && k[63] < 0.03)
        // The 0.3 midpoint puts 50% black at 30% of the way.
        let x = (0..<64).first { k[$0] <= 0.5 } ?? 0
        #expect(abs(Double(x) / 64 - 0.3) < 0.04)
        // Mixed stops fall back to RGB for print.
        var mixed = gradient
        mixed.stops[1].color = .white
        let ctxRGB = try #require(CGContext(data: nil, width: 8, height: 1, bitsPerComponent: 8, bytesPerRow: 32,
                                            space: engine.rgbProfile.colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctxRGB.drawLinearGradient(try engine.cgGradient(mixed, for: .print), start: .zero, end: CGPoint(x: 8, y: 0), options: [])
    }

    @Test func midpointsExpandIntoExplicitStops() throws {
        let a = RGBAColor(hex: 0xFF0000), b = RGBAColor(hex: 0x0000FF), c = RGBAColor(hex: 0x00FF00)
        let gradient = Gradient(stops: [GradientStop(offset: 0, color: a, midpoint: 0.25), GradientStop(offset: 0.5, color: b),
                                        GradientStop(offset: 1, color: c, midpoint: 0.8)], start: .zero, end: CGPoint(x: 1, y: 0))
        let stops = gradient.midpointExpandedStops
        #expect(stops.map(\.offset) == [0, 0.125, 0.5, 1])
        #expect(stops.allSatisfy { $0.midpoint == 0.5 })
        // Linear interpolation over the expanded stops reproduces color(at:).
        let linear = Gradient(stops: stops, start: .zero, end: CGPoint(x: 1, y: 0))
        for t in stride(from: 0.0, through: 1, by: 0.05) {
            let x = gradient.color(at: t), y = linear.color(at: t)
            #expect(abs(x.r - y.r) < 1e-9 && abs(x.g - y.g) < 1e-9 && abs(x.b - y.b) < 1e-9, "t = \(t)")
        }
        // Hard stops stay hard when sampled.
        let hard = Gradient(stops: [GradientStop(offset: 0, color: a), GradientStop(offset: 0.5, color: a),
                                    GradientStop(offset: 0.5, color: b), GradientStop(offset: 1, color: b)],
                            start: .zero, end: CGPoint(x: 1, y: 0))
        let sampled = hard.sampledStops(perSegment: 8)
        let atHalf = sampled.filter { $0.offset == 0.5 }.map(\.color)
        #expect(atHalf.contains(a) && atHalf.contains(b))
    }

    @Test func screenGradientsOfInksAreSampledInInkValues() throws {
        let cyan = try engine.cmyk(cyan: 1, magenta: 0, yellow: 0, black: 0)
        let yellow = try engine.cmyk(cyan: 0, magenta: 0, yellow: 1, black: 0)
        let gradient = Gradient(stops: [GradientStop(offset: 0, color: cyan), GradientStop(offset: 1, color: yellow)],
                                start: .zero, end: CGPoint(x: 100, y: 0))
        let ctx = try #require(CGContext(data: nil, width: 101, height: 1, bitsPerComponent: 8, bytesPerRow: 404,
                                         space: engine.rgbProfile.colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.drawLinearGradient(try engine.cgGradient(gradient, for: .screen), start: CGPoint(x: 0.5, y: 0),
                               end: CGPoint(x: 100.5, y: 0), options: [])
        let p = try #require(ctx.data).assumingMemoryBound(to: UInt8.self)
        // The middle shows the 50/50 ink blend (a green), not the average of the two previews.
        let middle = try engine.preview(.cmyk(c: 0.5, m: 0, y: 0.5, k: 0))
        let drawn = (Double(p[50 * 4]) / 255, Double(p[50 * 4 + 1]) / 255, Double(p[50 * 4 + 2]) / 255)
        #expect(abs(drawn.0 - middle.r) < 0.02 && abs(drawn.1 - middle.g) < 0.02 && abs(drawn.2 - middle.b) < 0.02)
        let average = cyan.mixed(with: yellow, 0.5)
        #expect(abs(average.r - middle.r) + abs(average.g - middle.g) + abs(average.b - middle.b) > 0.05)
    }

    @Test func gradientRampsInterpolateInksBeforePreviewing() throws {
        let cyan = try engine.cmyk(cyan: 1, magenta: 0, yellow: 0, black: 0)
        let spot = try engine.spot(name: "Gold", tint: 1, cyan: 0.1, magenta: 0.3, yellow: 0.9, black: 0.1)
        let gradient = Gradient(stops: [GradientStop(offset: 0, color: cyan), GradientStop(offset: 1, color: spot)],
                                start: .zero, end: CGPoint(x: 1, y: 0))
        let ramp = try engine.ramp(gradient, count: 5)
        #expect(ramp.count == 5)
        #expect(ramp[0] == cyan && ramp[4] == spot)
        #expect(ramp[2].inks == .cmyk(c: 0.55, m: 0.15, y: 0.45, k: 0.05))
        let expected = try engine.preview(.cmyk(c: 0.55, m: 0.15, y: 0.45, k: 0.05))
        #expect(ramp[2].r == expected.r && ramp[2].g == expected.g && ramp[2].b == expected.b)
        // A tint ramp of one spot ink stays a spot ink.
        let tints = Gradient(stops: [GradientStop(offset: 0, color: try #require(try engine.spot(spot, tint: 0))),
                                     GradientStop(offset: 1, color: spot)], start: .zero, end: CGPoint(x: 1, y: 0))
        let tintRamp = try engine.ramp(tints, count: 3)
        #expect(tintRamp[1].inks == .spot(name: "Gold", tint: 0.5, c: 0.1, m: 0.3, y: 0.9, k: 0.1))
        let components = try engine.rampComponents(gradient, count: 256)
        #expect(components.count == 256 && components[0].w == 1)
    }

    @Test func pdfContextsWriteRealCMYK() throws {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 100, height: 100)
        let consumer = try #require(CGDataConsumer(data: data as CFMutableData))
        let pdf = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        pdf.beginPDFPage(nil)
        pdf.setFillColor(engine.cgColor(try engine.cmyk(cyan: 0, magenta: 0, yellow: 0, black: 1), for: .print))
        pdf.fill(CGRect(x: 10, y: 10, width: 20, height: 20))
        pdf.setFillColor(engine.cgColor(try engine.cmyk(cyan: 0.2, magenta: 0.4, yellow: 0.6, black: 0.8), for: .print))
        pdf.fill(CGRect(x: 40, y: 10, width: 20, height: 20))
        let gradient = Gradient(stops: [GradientStop(offset: 0, color: try engine.grayInk(1)),
                                        GradientStop(offset: 1, color: try engine.cmyk(cyan: 1, magenta: 0, yellow: 0, black: 0))],
                                start: .zero, end: CGPoint(x: 100, y: 0))
        pdf.drawLinearGradient(try engine.cgGradient(gradient, for: .print), start: CGPoint(x: 0, y: 60),
                               end: CGPoint(x: 100, y: 60), options: [])
        pdf.endPDFPage()
        pdf.closePDF()

        let document = try #require(CGPDFDocument(CGDataProvider(data: data as CFData)!))
        let page = try #require(document.page(at: 1))
        let scan = PDFColorScan(page)
        #expect(scan.fills.contains([0, 0, 0, 1]), "fills: \(scan.fills)")
        #expect(scan.fills.contains { zip($0, [0.2, 0.4, 0.6, 0.8]).allSatisfy { abs($0 - $1) < 0.001 } && $0.count == 4 })
        #expect(!scan.fills.contains { $0.count == 3 }, "no RGB fills")
        // Every colour space on the page is an ICC-based 4-channel space carrying the document's profile bytes.
        #expect(!scan.iccStreams.isEmpty)
        #expect(scan.iccStreams.allSatisfy { $0.channels == 4 && $0.data == engine.cmykProfile.data })
        #expect(scan.shadingSpaces.allSatisfy { $0 == 4 } && !scan.shadingSpaces.isEmpty)
    }
}

/// Reads the colour operators and ICC colour spaces of a PDF page.
final class PDFColorScan {
    var fills: [[Double]] = []
    var iccStreams: [(channels: Int, data: Data)] = []
    var shadingSpaces: [Int] = []

    init(_ page: CGPDFPage) {
        let table = CGPDFOperatorTableCreate()!
        let fill: CGPDFOperatorCallback = { scanner, info in
            guard let info else { return }
            var values: [Double] = []
            var number: CGPDFReal = 0
            while CGPDFScannerPopNumber(scanner, &number) { values.insert(Double(number), at: 0) }
            Unmanaged<PDFColorScan>.fromOpaque(info).takeUnretainedValue().fills.append(values)
        }
        CGPDFOperatorTableSetCallback(table, "sc", fill)
        CGPDFOperatorTableSetCallback(table, "scn", fill)
        CGPDFOperatorTableSetCallback(table, "rg", fill)
        CGPDFOperatorTableSetCallback(table, "k", fill)
        let stream = CGPDFContentStreamCreateWithPage(page)
        let scanner = CGPDFScannerCreate(stream, table, Unmanaged.passUnretained(self).toOpaque())
        CGPDFScannerScan(scanner)

        guard let pageDict = page.dictionary else { return }
        var resources: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(pageDict, "Resources", &resources), let resources else { return }
        func icc(_ array: CGPDFArrayRef) -> (Int, Data)? {
            var name: UnsafePointer<CChar>?
            var stream: CGPDFStreamRef?
            guard CGPDFArrayGetName(array, 0, &name), let name, String(cString: name) == "ICCBased",
                  CGPDFArrayGetStream(array, 1, &stream), let stream, let dict = CGPDFStreamGetDictionary(stream) else { return nil }
            var n: CGPDFInteger = 0
            CGPDFDictionaryGetInteger(dict, "N", &n)
            var format = CGPDFDataFormat.raw
            let data = CGPDFStreamCopyData(stream, &format) as Data? ?? Data()
            return (Int(n), data)
        }
        var spaces: CGPDFDictionaryRef?
        if CGPDFDictionaryGetDictionary(resources, "ColorSpace", &spaces), let spaces {
            CGPDFDictionaryApplyBlock(spaces, { _, object, info in
                var array: CGPDFArrayRef?
                if CGPDFObjectGetValue(object, .array, &array), let array, let info, let found = icc(array) {
                    Unmanaged<PDFColorScan>.fromOpaque(info).takeUnretainedValue().iccStreams.append((found.0, found.1))
                }
                return true
            }, Unmanaged.passUnretained(self).toOpaque())
        }
        var shadings: CGPDFDictionaryRef?
        if CGPDFDictionaryGetDictionary(resources, "Shading", &shadings), let shadings {
            CGPDFDictionaryApplyBlock(shadings, { _, object, info in
                var shading: CGPDFDictionaryRef?
                var space: CGPDFArrayRef?
                if CGPDFObjectGetValue(object, .dictionary, &shading), let shading,
                   CGPDFDictionaryGetArray(shading, "ColorSpace", &space), let space, let info, let found = icc(space) {
                    let scan = Unmanaged<PDFColorScan>.fromOpaque(info).takeUnretainedValue()
                    scan.shadingSpaces.append(found.0)
                    scan.iccStreams.append((found.0, found.1))
                }
                return true
            }, Unmanaged.passUnretained(self).toOpaque())
        }
    }
}
