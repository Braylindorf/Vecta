import CoreGraphics
import Metal
import QuartzCore
import Testing
import VectaCore
@testable import VectaRender

@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["VECTA_BENCHMARK"] == "1" && MetalTestSupport.context != nil))
struct PresentationBenchmarkTests {
    @Test func fourKArtworkAndChrome() throws {
        let size = CGSize(width: 3840, height: 2160)
        let profile = try CanvasPresentationTests.wideProfile()
        for pass in 0..<3 {
            for working in pass == 1 ? [profile, .sRGB] : [.sRGB, profile] {
                let renderer = try CanvasRenderer()
                var doc = MetalBenchmarkTests.document(count: 10_000)
                doc.colorSettings.rgbProfile = working
                var frame = CanvasFrame(document: doc, viewport: .fit(doc.artboardBounds, in: size, padding: 20), viewSize: size, backingScale: 1)
                _ = try renderer.renderOffscreen(frame, readBack: false)
                var art = [Double](), chrome = [Double]()
                for i in 0..<40 {
                    frame.viewport.pan(by: .init(x: i%2 == 0 ? 1 : -1, y: 0))
                    _ = try renderer.renderOffscreen(frame, readBack: false)
                    art.append(renderer.lastGPUMilliseconds)
                }
                while renderer.needsAnotherFrame { _ = try renderer.renderOffscreen(frame, readBack: false) }
                let count = renderer.presentationConversions
                for _ in 0..<40 {
                    frame.showsArtboardLabels.toggle()
                    _ = try renderer.renderOffscreen(frame, readBack: false)
                    chrome.append(renderer.lastGPUMilliseconds)
                }
                #expect(renderer.presentationConversions == count)
                #expect(try renderer.renderOffscreen(frame, readBack: false).stats.drawCalls == 0)
                print("4K GPU median ms", pass, working.name, art.sorted()[20], chrome.sorted()[20])
            }
        }
    }

    @Test func interactiveProofToggle() async throws {
        let doc = MetalBenchmarkTests.document(count: 100_000)
        let size = CGSize(width: 1440, height: 900)
        for _ in 0..<3 {
            let renderer = try CanvasRenderer(), layer = CAMetalLayer()
            renderer.configure(layer)
            layer.drawableSize = CGSize(width: 2880, height: 1800)
            var frame = CanvasFrame(document: doc, viewport: .fit(doc.artboardBounds, in: size, padding: 20), viewSize: size, backingScale: 2)
            var callbacks = 0
            renderer.onFrameAvailable = { callbacks += 1 }
            _ = renderer.render(frame, to: layer)
            for _ in 0..<500 where callbacks == 0 { try await Task.sleep(for: .milliseconds(1)) }
            _ = renderer.render(frame, to: layer)
            let scene = try #require(renderer.sceneIdentity)
            callbacks = 0
            frame.proofColors = true
            let start = CFAbsoluteTimeGetCurrent()
            _ = renderer.render(frame, to: layer)
            let inputMS = (CFAbsoluteTimeGetCurrent() - start) * 1000
            #expect(renderer.proofState == .preparing)
            for _ in 0..<1000 where callbacks == 0 { try await Task.sleep(for: .milliseconds(1)) }
            _ = renderer.render(frame, to: layer)
            #expect(renderer.proofState == .ready && scene == renderer.sceneIdentity)
            print("interactive 100k proof input and ready ms", inputMS, (CFAbsoluteTimeGetCurrent()-start)*1000)
        }
    }

    @Test func largeImagePreparation() async throws {
        let context = try #require(MetalTestSupport.context)
        let engine = try ColorEngine(settings: ColorSettings())
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 4096, height: 2160, mipmapped: false)
        d.storageMode = .shared
        let source = try #require(context.device.makeTexture(descriptor: d))
        var row = (0..<d.width).map { SIMD4(UInt8(truncatingIfNeeded: $0), UInt8(truncatingIfNeeded: $0/16), 127, 255) }
        for y in 0..<d.height { source.replace(region: MTLRegionMake2D(0,y,d.width,1), mipmapLevel: 0, withBytes: &row, bytesPerRow: 4*d.width) }
        for _ in 0..<3 {
            let cache = ProofImages(), id = AssetID.make()
            let start = CFAbsoluteTimeGetCurrent()
            let signal = AsyncStream<Void>.makeStream()
            let temporary = try cache.texture(source, id: id, engine: engine, context: context, notify: { signal.continuation.finish() })
            #expect(temporary === source)
            for await _ in signal.stream { }
            cache.beginFrame()
            let prepared = try cache.texture(source, id: id, engine: engine, context: context, notify: nil)
            #expect(prepared !== source)
            print("image proof ms, bytes, mip levels", (CFAbsoluteTimeGetCurrent()-start)*1000, prepared.allocatedSize, prepared.mipmapLevelCount)
        }
    }
}
