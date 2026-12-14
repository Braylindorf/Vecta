import CoreGraphics
import Metal
import PrismColorCore
import QuartzCore
import simd
import Testing
import VectaCore
@testable import VectaRender

@MainActor
@Suite(.serialized, .enabled(if: MetalTestSupport.context != nil))
struct CanvasPresentationTests {
    static func wideProfile() throws -> ColorProfile {
        let encoding = try RGBEncoding(red: .init(0.71, 0.29), green: .init(0.17, 0.79), blue: .init(0.13, 0.04),
                                       tone: GrayEncoding(transfer: .gamma(1.8)))
        let icc = try ICCWriter.rgb(encoding, description: "Wide test RGB", copyright: "")
        return try ColorProfile.validated(iccData: icc.bytes, as: .rgb)
    }

    @Test func actualTagsAndDrawables() async throws {
        let renderer = try CanvasRenderer()
        let layer = CAMetalLayer()
        renderer.configure(layer)
        layer.drawableSize = CGSize(width: 96, height: 64)
        let embedded = try ColorProfile.validated(iccData: ColorProfile.sRGB.resolved().data, as: .rgb)
        for profile in [.sRGB, .displayP3, .adobeRGB, embedded, try Self.wideProfile(), .sRGB] {
            let resolved = try profile.resolved()
            let probe = resolved.taggedPresentation
            print("tag probe", profile.name, profile.standard as Any, probe)
            if profile.standard != nil { #expect(probe.equivalent) }
            if profile == embedded {
                // Identical bytes can yield different drawing spaces when reconstructed by CoreGraphics.
                // Check the embedded route against its own tag and the custom-profile tag whitelist.
                let bytes = try ICCProfile(bytes: resolved.data)
                let allowed: Set<String> = ["rTRC","gTRC","bTRC","rXYZ","gXYZ","bXYZ","wtpt","desc","cprt","chad"]
                if !bytes.tagSignatures.isSubset(of: allowed) { #expect(!probe.equivalent) }
                if probe.equivalent { #expect(probe.shadowError <= 0.000025 && probe.fullRangeError <= 0.00025) }
                #expect(resolved.colorSpace == CGColorSpace(iccData: resolved.data as CFData))
            }
            if profile.name == "Wide test RGB" { #expect(!probe.equivalent) }
            let doc = MetalColorTests.swatches([.solid(.white)], settings: .init(rgbProfile: profile))
            let frame = CanvasFrame(document: doc, viewport: .fit(doc.artboardBounds, in: layer.drawableSize, padding: 5),
                                    viewSize: layer.drawableSize, backingScale: 1)
            var stats = renderer.render(frame, to: layer)
            for _ in 0..<200 where stats.drawCalls == 0 && renderer.lastFailure == nil {
                try await Task.sleep(for: .milliseconds(5))
                stats = renderer.render(frame, to: layer)
            }
            #expect(renderer.lastFailure == nil)
            #expect(stats.drawCalls > 0)
            let expected: MTLPixelFormat = probe.equivalent ? .bgra8Unorm : .rgba16Float
            #expect(layer.pixelFormat == expected)
            #expect(layer.nextDrawable()?.texture.pixelFormat == expected)
            #expect(layer.colorspace == (probe.equivalent ? resolved.colorSpace : CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)))
        }
    }

    @Test func displayRampsAndCoverage() throws {
        var profiles = [try Self.wideProfile()]
        if let pro = InstalledProfile.all(.rgb).first(where: { $0.name.localizedCaseInsensitiveContains("ProPhoto") }) {
            profiles.append(try pro.load())
        }
        let context = try #require(MetalTestSupport.context)
        let p3 = try RGBEncoding(red: .init(0.68, 0.32), green: .init(0.265, 0.69), blue: .init(0.15, 0.06),
                                 tone: GrayEncoding(transfer: .gamma(1)))
        for profile in profiles {
            let resolved = try profile.resolved()
            let gpu = try CanvasPresentation(profile: resolved, device: context.device)
            let cpu = try CanvasPresentation(profile: resolved, device: context.device, forceCPU: true)
            #expect(gpu.route == .ownedMetal)
            guard case .ownedCPU = cpu.route else { Issue.record("Missing CPU fallback"); return }
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: 256, height: 10, mipmapped: false)
            d.storageMode = .shared
            d.usage = [.shaderRead, .shaderWrite, .pixelFormatView]
            let input = try #require(context.device.makeTexture(descriptor: d)), output = try #require(context.device.makeTexture(descriptor: d))
            let expected = try #require(context.device.makeTexture(descriptor: d))
            var samples = [SIMD4<Float16>]()
            for y in 0..<d.height {
                for x in 0..<d.width {
                    let a = [255, 128, 25, 0][x % 4]
                    func channel(_ code: Int) -> Float16 { Float16((Double(code*a)/255).rounded()/255) }
                    samples.append(SIMD4(channel(x), channel(y == 0 ? x : (x*7+y*11)%256),
                                         channel(y == 0 ? x : (x*59+y*17)%256), Float16(Double(a)/255)))
                }
            }
            let region = MTLRegionMake2D(0, 0, d.width, d.height)
            input.replace(region: region, mipmapLevel: 0, withBytes: &samples, bytesPerRow: d.width * 8)
            let command = try #require(context.queue.makeCommandBuffer())
            try gpu.encode(input, to: output, commands: command)
            command.commit()
            command.waitUntilCompleted()
            #expect(command.error == nil)
            try cpu.convertRows(input, to: expected)
            var got = samples, want = samples
            output.getBytes(&got, bytesPerRow: d.width*8, from: region, mipmapLevel: 0)
            expected.getBytes(&want, bytesPerRow: d.width*8, from: region, mipmapLevel: 0)
            func lab(_ p: SIMD4<Float16>) -> SIMD3<Double> {
                let a = Double(p.w)
                return Colorimetry.lab(p3.toD50 * (a > 0 ? SIMD3(Double(p.x), Double(p.y), Double(p.z))/a : .zero))
            }
            let errors = zip(got, want).map { Colorimetry.deltaE2000(lab($0), lab($1)) }.sorted()
            let p99 = errors[errors.count * 99 / 100], worst = errors.last ?? 0
            #expect(got.map(\.w) == samples.map(\.w))
            #expect(got.enumerated().allSatisfy { samples[$0.offset].w != 0 || $0.element == .zero })
            #expect(got.contains { $0.min() < 0 })
            #expect(got.contains { $0.max() > 1 })
            print("managed display", profile.name, "p99", p99, "max", worst)
            #expect(p99 <= 0.07 && worst <= 0.12)
        }
    }

    @Test func delegatedDisplayUsesTheEncodedP3Transform() throws {
        // A valid ICC multi-process element with a 3→3 identity matrix. PrismColor delegates D2B1.
        func u32(_ n: UInt32) -> Data {
            var be = n.bigEndian
            return withUnsafeBytes(of: &be) { Data($0) }
        }
        let seed = try Self.wideProfile().resolved().data
        func word(_ index: Int) -> Int { seed[index..<index+4].reduce(0) { $0*256+Int($1) } }
        var matrix = Data("matf".utf8) + u32(0) + Data([0, 3, 0, 3])
        for i in 0..<12 { matrix += u32(Float(i == 0 || i == 4 || i == 8 ? 1 : 0).bitPattern) }
        let tag = Data("mpet".utf8) + u32(0) + Data([0, 3, 0, 3]) + u32(1) + u32(24) + u32(UInt32(matrix.count)) + matrix
        let count = word(128), end = 132 + 12 * count
        var bytes = Data(seed.prefix(128)) + u32(UInt32(count + 1))
        for i in stride(from: 132, to: end, by: 12) {
            bytes += seed[i..<i+4] + u32(UInt32(word(i+4) + 12)) + seed[i+8..<i+12]
        }
        bytes += Data("D2B1".utf8) + u32(UInt32(seed.count + 12)) + u32(UInt32(tag.count))
        bytes += seed[end...] + tag
        bytes.replaceSubrange(0..<4, with: u32(UInt32(bytes.count)))
        let source = try ColorProfile.validated(iccData: bytes, as: .rgb).resolved()
        let context = try #require(MetalTestSupport.context)
        let display = try CanvasPresentation(profile: source, device: context.device)
        guard case .colorSyncFallback(let reason) = display.route else { Issue.record("Expected delegation"); return }
        #expect(!reason.isEmpty)
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: 1, height: 1, mipmapped: false)
        d.storageMode = .shared
        let input = try #require(context.device.makeTexture(descriptor: d))
        let output = try #require(context.device.makeTexture(descriptor: d))
        let region = MTLRegionMake2D(0, 0, 1, 1)
        var pixel = SIMD4<Float16>(0.1, 0.2, 0.25, 0.5)
        input.replace(region: region, mipmapLevel: 0, withBytes: &pixel, bytesPerRow: 8)
        let encoded = try source.displayConversion().convert([Float(pixel.x)*2, Float(pixel.y)*2, Float(pixel.z)*2])
        try display.convertRows(input, to: output)
        output.getBytes(&pixel, bytesPerRow: 8, from: region, mipmapLevel: 0)
        #expect(pixel.w == 0.5)
        for c in 0..<3 {
            #expect(pixel[c] == Float16(TransferFunction.sRGB.decode(Double(encoded[c])) * 0.5))
        }
    }

    @Test func callbackFinishesImageProofAndCPUPresentation() async throws {
        let renderer = try CanvasRenderer()
        renderer.forceCPUPresentation = true
        let size = CGSize(width: 128, height: 128)
        var doc = Document(size: size)
        doc.colorSettings.rgbProfile = try Self.wideProfile()
        let asset = try #require(ImageAsset(data: MetalTestSupport.quadrantPNG(size: 256)))
        doc.assets[asset.id] = asset
        doc.layers[0].children = [Node(content: .image(ImageContent(asset: asset.id, size: size)))]
        var frame = CanvasFrame(document: doc, viewport: .fit(doc.artboardBounds, in: size, padding: 0), viewSize: size, backingScale: 1)
        frame.proofColors = true
        let layer = CAMetalLayer()
        renderer.configure(layer)
        layer.drawableSize = size
        var callbacks = 0, temporary = false, drew = false
        renderer.onFrameAvailable = { callbacks += 1 }
        var last = -1
        for _ in 0..<500 {
            if callbacks != last || renderer.needsAnotherFrame {
                last = callbacks
                let stats = renderer.render(frame, to: layer)
                temporary = temporary || renderer.proofState == .preparingImages
                drew = drew || stats.drawCalls > 0
            }
            if renderer.proofState == .ready && layer.pixelFormat == .rgba16Float && !renderer.needsAnotherFrame && callbacks >= 4 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(temporary && drew && callbacks >= 4 && renderer.lastFailure == nil)
        #expect(layer.pixelFormat == .rgba16Float && renderer.proofState == .ready)
    }

    @Test func forcedCPUReadbackAndChromeReuse() throws {
        let doc = MetalColorTests.swatches([.solid(RGBAColor(r: 0, g: 1, b: 0))], settings: .init(rgbProfile: try Self.wideProfile()))
        let size = CGSize(width: 64, height: 64)
        var frame = CanvasFrame(document: doc, viewport: .fit(doc.artboardBounds, in: size, padding: 0), viewSize: size, backingScale: 1)
        let renderer = try CanvasRenderer()
        renderer.forceCPUPresentation = true
        let image = try #require(renderer.renderOffscreen(frame).image)
        #expect(image.bitsPerComponent == 16 && image.colorSpace?.name == CGColorSpace.extendedLinearDisplayP3)
        while renderer.needsAnotherFrame { _ = try renderer.renderOffscreen(frame, readBack: false) }
        let count = renderer.presentationConversions
        frame.showsArtboardLabels.toggle()
        #expect(try renderer.renderOffscreen(frame).image != nil)
        #expect(renderer.presentationConversions == count)
        #expect(try renderer.renderOffscreen(frame).stats.drawCalls == 0)
    }
}
