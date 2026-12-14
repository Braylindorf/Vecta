import CoreGraphics
import Foundation
import Metal
import Testing
import VectaCore
@testable import VectaRender

/// The grid behind the artwork, blur coverage, and the precompiled shader library.
@Suite(.enabled(if: MetalTestSupport.context != nil, "needs a Metal device"))
@MainActor
struct MetalChromeAndEffectsTests {
    typealias S = MetalTestSupport

    func converged(_ renderer: CanvasRenderer, _ frame: CanvasFrame) async throws -> CGImage {
        var image: CGImage?
        for _ in 0..<400 {
            if let img = try renderer.renderOffscreen(frame).image { image = img }
            if !renderer.needsAnotherFrame && !renderer.isBuildingInBackground { break }
            if renderer.isBuildingInBackground { try await Task.sleep(for: .milliseconds(5)) }
        }
        return try #require(image)
    }

    @Test func gridDrawsBehindTheArtworkOnArtboardsAndPasteboard() async throws {
        var doc = Document(size: CGSize(width: 300, height: 200))
        let red = RGBAColor(r: 0.9, g: 0.1, b: 0.1)
        doc.layers[0].children = [.path(.rect(CGRect(x: 40, y: 40, width: 120, height: 120)), appearance: Appearance(fill: .solid(red)))]
        var frame = CanvasFrame(document: doc, viewport: Viewport(zoom: 1, center: CGPoint(x: 200, y: 100)), viewSize: CGSize(width: 400, height: 260),
                                backingScale: 2, showsGuides: false, showsArtboardLabels: false)
        let plain = try await converged(try CanvasRenderer(), frame)
        frame.showsGrid = true
        let gridded = try await converged(try CanvasRenderer(), frame)
        let toDevice = frame.viewport.transform(viewSize: frame.viewSize).concatenating(CGAffineTransform(scaleX: 2, y: 2))
        func changedColumns(atDocumentY y: Double, from x0: Double, to x1: Double) -> Int {
            let row = Int(CGPoint(x: 0, y: y).applying(toDevice).y)
            let a = Int(CGPoint(x: x0, y: 0).applying(toDevice).x), b = Int(CGPoint(x: x1, y: 0).applying(toDevice).x)
            return (a..<b).filter { S.pixel(gridded, $0, row) != S.pixel(plain, $0, row) }.count
        }
        // Behind the opaque shape the grid is hidden; on the artboard and on the pasteboard it shows.
        #expect(changedColumns(atDocumentY: 100.3, from: 45, to: 155) == 0, "the grid is behind the artwork")
        #expect(changedColumns(atDocumentY: 180.3, from: 45, to: 155) > 5, "the grid shows on the artboard")
        #expect(changedColumns(atDocumentY: 100.3, from: 305, to: 380) > 3, "and on the pasteboard")
        let inside = CGPoint(x: 100, y: 100).applying(toDevice)
        #expect(S.pixel(gridded, Int(inside.x), Int(inside.y)) == S.pixel(plain, Int(inside.x), Int(inside.y)))
    }

    /// A blurred black square on white against the analytic Gaussian: the reduced-resolution blur and the
    /// layer padding (three sigma) must reproduce it, also far out in the tails of a wide blur.
    @Test(arguments: [6.0, 16.0, 40.0])
    func blurMatchesTheAnalyticGaussian(sigma: Double) throws {
        let side = 60.0, margin = 4 * sigma + 10
        let size = side + 2 * margin
        var node = Node.path(.rect(CGRect(x: margin, y: margin, width: side, height: side)), appearance: Appearance(fill: .solid(.black)))
        node.appearance.effects = [.gaussianBlur(radius: sigma)]
        let doc = S.document([node], size: CGSize(width: size, height: size))
        let image = try ArtworkRasterizer.image(of: doc, options: ArtworkRenderOptions(region: CGRect(x: 0, y: 0, width: size, height: size), background: .white))
        func coverage(_ u: Double) -> Double {
            let s = sigma * 2.0.squareRoot()
            return 0.5 * (erf((margin + side - u) / s) - erf((margin - u) / s))
        }
        var worst = 0, farthest = 0.0
        let y = Int(size / 2)
        for x in 0..<Int(size) {
            let expected = Int((255 * (1 - coverage(Double(x) + 0.5) * coverage(Double(y) + 0.5))).rounded())
            let got = S.pixel(image, x, y)[0]
            worst = max(worst, abs(got - expected))
            if got < 255 { farthest = max(farthest, margin - (Double(x) + 0.5)) }
        }
        print(String(format: "blur σ %.0f: largest difference %d levels; visible paint reaches %.1f σ outside the shape", sigma, worst, farthest / sigma))
        #expect(worst <= 4)
        // Paint still visible 2.5σ out (where the Gaussian has fallen below 1 %) shows the tails are not
        // clipped by the layer bounds or the reduced-resolution blur.
        #expect(farthest >= 2.5 * sigma)
    }

    nonisolated static var metalCompilerAvailable: Bool {
        guard let result = try? run("/usr/bin/xcrun", ["metal", "--version"]) else { return false }
        return result == 0
    }

    @discardableResult
    nonisolated static func run(_ tool: String, _ arguments: [String]) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        // The runner's SDKROOT can make xcrun select Xcode's placeholder metal
        // instead of the installed Metal toolchain. Use the host SDK as bundle.sh does.
        process.environment = ProcessInfo.processInfo.environment.filter { $0.key != "SDKROOT" }
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    /// The bundle step compiles `ShaderSource.completeSource()` offline; the renderer loads that library only
    /// when the manifest matches the current source and the metallib's bytes.
    @Test(.enabled(if: metalCompilerAvailable, "needs the Metal toolchain"))
    func bundledShaderLibraryLoadsOnlyWhenItMatchesTheSource() throws {
        let context = try #require(S.context)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vecta-shaders-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("VectaShaders.metal"), air = dir.appendingPathComponent("VectaShaders.air")
        let lib = dir.appendingPathComponent(MetalContext.bundledLibraryName)
        try ShaderSource.completeSource().write(to: source, atomically: true, encoding: .utf8)
        try #require(Self.run("/usr/bin/xcrun", ["metal", "-std=metal3.1", "-fmetal-math-mode=safe", "-mmacosx-version-min=26.0",
                                                 "-c", source.path, "-o", air.path]) == 0)
        try #require(Self.run("/usr/bin/xcrun", ["metallib", air.path, "-o", lib.path]) == 0)
        let manifest = dir.appendingPathComponent(MetalContext.bundledManifestName)
        let libraryHash = MetalContext.sha256(try Data(contentsOf: lib))
        try "\(MetalContext.sha256(Data(ShaderSource.completeSource().utf8)))  \(libraryHash)\n".write(to: manifest, atomically: true, encoding: .utf8)
        let library = try #require(MetalContext.bundledLibrary(device: context.device, resources: dir))
        for kind in PipelineKind.allCases {
            #expect(library.makeFunction(name: kind.functions.vertex) != nil && library.makeFunction(name: kind.functions.fragment) != nil, "\(kind)")
        }
        for kernel in MetalContext.computeKernels { #expect(library.makeFunction(name: kernel) != nil, "\(kernel)") }

        // A library built from other source is ignored, and so is a damaged one.
        try "\(MetalContext.sha256(Data("old source".utf8)))  \(libraryHash)\n".write(to: manifest, atomically: true, encoding: .utf8)
        #expect(MetalContext.bundledLibrary(device: context.device, resources: dir) == nil)
        try "\(MetalContext.sha256(Data(ShaderSource.completeSource().utf8)))  \(MetalContext.sha256(Data("other".utf8)))\n"
            .write(to: manifest, atomically: true, encoding: .utf8)
        #expect(MetalContext.bundledLibrary(device: context.device, resources: dir) == nil)
        #expect(MetalContext.bundledLibrary(device: context.device, resources: nil) == nil)
    }
}
