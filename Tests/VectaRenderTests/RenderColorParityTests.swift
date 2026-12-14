import CoreGraphics
import Darwin
import Foundation
import Synchronization
import Testing
import VectaCore
@testable import VectaRender

// MARK: - Render colour parity fixtures & dump support

private enum RenderParityMode {
    static let isRecording: Bool = ProcessInfo.processInfo.environment["VECTA_COLOR_RECORD"] == "1"

    static let dumpDirectory: URL? = {
        guard let raw = ProcessInfo.processInfo.environment["VECTA_COLOR_DUMP"], !raw.isEmpty else { return nil }
        return URL(fileURLWithPath: raw, isDirectory: true)
    }()

    /// Channel tolerance (0…255) matching `MetalColorTests.swift` (ink/proof/wide-gamut <= 2)
    /// and `MetalParityTests.swift` (`flatMax <= 2`).
    static let channelTolerance = 2
}

private enum RenderDumpWriter {
    private static let lock = Mutex<Void>(())

    static func write(fileName: String, data: Data, valueCount: Int) throws {
        guard let dir = RenderParityMode.dumpDirectory else { return }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fileURL = dir.appendingPathComponent(fileName)
        try data.write(to: fileURL, options: .atomic)
        try lock.withLock { _ in
            let dirFD = open(dir.path, O_RDONLY)
            guard dirFD >= 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            defer { close(dirFD) }
            guard flock(dirFD, LOCK_EX) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            defer { flock(dirFD, LOCK_UN) }

            let indexURL = dir.appendingPathComponent("index.txt")
            var merged: [String: Int] = [:]
            if let existing = try? String(contentsOf: indexURL, encoding: .utf8) {
                for line in existing.split(separator: "\n", omittingEmptySubsequences: true) {
                    let parts = line.split(separator: "\t", maxSplits: 1)
                    if parts.count == 2, let count = Int(parts[1]) {
                        merged[String(parts[0])] = count
                    }
                }
            }
            merged[fileName] = valueCount
            let sortedKeys = merged.keys.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
            var output = ""
            output.reserveCapacity(sortedKeys.count * 48)
            for key in sortedKeys {
                output += "\(key)\t\(merged[key]!)\n"
            }
            try Data(output.utf8).write(to: indexURL, options: .atomic)
        }
    }
}

private struct RenderSamplePoint: Codable, Equatable, Sendable {
    var label: String
    var x: Int
    var y: Int
    var rgba: [Int]
}

private struct RenderCaseFixture: Codable, Equatable, Sendable {
    var width: Int
    var height: Int
    var colorSpaceName: String?
    var samples: [RenderSamplePoint]
}

private struct RenderParityFixtureFile: Codable, Equatable, Sendable {
    var macOSVersion: String
    var tolerance: Int
    var cases: [String: RenderCaseFixture]
}

private struct RenderCaseConfig: Sendable {
    var mode: DocumentColorMode
    var rgbID: String
    var rgbProfile: ColorProfile
    var proofColors: Bool

    var id: String {
        "\(mode.rawValue)__\(rgbID)__proof\(proofColors ? 1 : 0)"
    }

    static let all: [RenderCaseConfig] = {
        let profiles: [(String, ColorProfile)] = [
            ("srgb", .sRGB),
            ("display-p3", .displayP3),
            ("adobe-rgb", .adobeRGB),
        ]
        var out: [RenderCaseConfig] = []
        for mode in [DocumentColorMode.rgb, .cmyk] {
            for (rgbID, profile) in profiles {
                for proof in [false, true] {
                    out.append(RenderCaseConfig(mode: mode, rgbID: rgbID, rgbProfile: profile, proofColors: proof))
                }
            }
        }
        return out
    }()
}

private enum RenderParityFixtureStore {
    static var sourceFixtureURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures", isDirectory: true)
            .appendingPathComponent("render-color-parity.json")
    }

    static let loaded: RenderParityFixtureFile = {
        if RenderParityMode.isRecording {
            do {
                let recorded = try RenderColorParityTests.recordAll()
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                let json = try encoder.encode(recorded)
                try FileManager.default.createDirectory(at: sourceFixtureURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try json.write(to: sourceFixtureURL, options: .atomic)
                return recorded
            } catch {
                fatalError("Failed to record render colour parity fixtures: \(error)")
            }
        }
        guard let url = Bundle.module.url(forResource: "render-color-parity", withExtension: "json", subdirectory: "Fixtures"),
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(RenderParityFixtureFile.self, from: data) else {
            fatalError("Missing or corrupt Fixtures/render-color-parity.json; run with VECTA_COLOR_RECORD=1 to generate it.")
        }
        return decoded
    }()
}

// MARK: - Rendered colour swatches & gradients parity suite

/// Renders a fixed swatch and gradient sheet through both `ArtworkRasterizer` (Metal) and `QuartzRenderer`
/// across RGB/CMYK document modes, `proofColors` off/on, and sRGB / Display P3 / Adobe RGB working spaces.
@Suite(.enabled(if: MetalTestSupport.context != nil, "needs a Metal device"))
struct RenderColorParityTests {
    static let width = 384
    static let height = 248
    static let region = CGRect(x: 0, y: 0, width: 384, height: 248)

    static let swatchSize = 64
    static let stripHeight = 40
    static let gradientSampleXs = [16, 56, 96, 136, 192, 248, 288, 328, 368]

    private static let sampleCoordinates: [(label: String, x: Int, y: Int)] = {
        var pts: [(String, Int, Int)] = []
        let row0Names = ["rgb-red", "rgb-green", "rgb-blue", "rgb-orange", "rgb-gray", "rgb-purple-alpha"]
        for (i, name) in row0Names.enumerated() {
            pts.append(("swatch-\(name)", i * swatchSize + swatchSize / 2, swatchSize / 2))
        }
        let row1Names = ["ink-cyan", "ink-rich-mix", "ink-solid-k", "ink-gray45", "ink-spot-orange", "ink-paper"]
        for (i, name) in row1Names.enumerated() {
            pts.append(("swatch-\(name)", i * swatchSize + swatchSize / 2, swatchSize + swatchSize / 2))
        }
        let strips: [(String, Int)] = [
            ("grad-rgb", 128 + stripHeight / 2),
            ("grad-ink", 168 + stripHeight / 2),
            ("grad-mixed", 208 + stripHeight / 2),
        ]
        for (stripName, y) in strips {
            for x in gradientSampleXs {
                pts.append(("\(stripName)-x\(x)", x, y))
            }
        }
        return pts
    }()

    fileprivate static func buildDocument(config: RenderCaseConfig) throws -> Document {
        let settings = ColorSettings(
            mode: config.mode,
            rgbProfile: config.rgbProfile,
            cmykProfile: .genericCMYK,
            intent: .relativeColorimetric,
            blackPointCompensation: true
        )
        let engine = try ColorEngine(settings: settings)

        let row0Colors: [RGBAColor] = [
            RGBAColor(r: 1, g: 0, b: 0),
            RGBAColor(r: 0, g: 1, b: 0),
            RGBAColor(r: 0, g: 0, b: 1),
            RGBAColor(r: 1, g: 0.5, b: 0),
            RGBAColor(r: 0.5, g: 0.5, b: 0.5),
            RGBAColor(r: 0.3, g: 0.1, b: 0.8, a: 0.7),
        ]
        let row1Colors: [RGBAColor] = [
            try engine.cmyk(cyan: 1, magenta: 0, yellow: 0, black: 0),
            try engine.cmyk(cyan: 0.7, magenta: 0.1, yellow: 0.3, black: 0.1),
            try engine.cmyk(cyan: 0, magenta: 0, yellow: 0, black: 1),
            try engine.grayInk(0.45),
            try engine.spot(name: "PANTONE 185 C", tint: 0.65, cyan: 0, magenta: 0.91, yellow: 0.76, black: 0),
            try engine.cmyk(cyan: 0, magenta: 0, yellow: 0, black: 0),
        ]

        var nodes: [Node] = []
        for (i, c) in row0Colors.enumerated() {
            let rect = CGRect(x: Double(i * swatchSize), y: 0, width: Double(swatchSize), height: Double(swatchSize))
            nodes.append(.path(.rect(rect), appearance: Appearance(fill: .solid(c))))
        }
        for (i, c) in row1Colors.enumerated() {
            let rect = CGRect(x: Double(i * swatchSize), y: Double(swatchSize), width: Double(swatchSize), height: Double(swatchSize))
            nodes.append(.path(.rect(rect), appearance: Appearance(fill: .solid(c))))
        }

        let rgbGradient = Gradient(
            stops: [
                GradientStop(offset: 0, color: RGBAColor(r: 0, g: 0.2, b: 1), midpoint: 0.35),
                GradientStop(offset: 1, color: RGBAColor(r: 0, g: 1, b: 0.3)),
            ],
            start: CGPoint(x: 0, y: 148),
            end: CGPoint(x: Double(width), y: 148)
        )
        let inkGradient = Gradient(
            stops: [
                GradientStop(offset: 0, color: try engine.cmyk(cyan: 1, magenta: 0, yellow: 0, black: 0), midpoint: 0.3),
                GradientStop(offset: 0.65, color: try engine.cmyk(cyan: 0, magenta: 1, yellow: 0, black: 0.2)),
                GradientStop(offset: 1, color: try engine.grayInk(0.5)),
            ],
            start: CGPoint(x: 0, y: 188),
            end: CGPoint(x: Double(width), y: 188)
        )
        let mixedGradient = Gradient(
            stops: [
                GradientStop(offset: 0, color: try engine.spot(name: "Gold", tint: 0.85, cyan: 0.1, magenta: 0.3, yellow: 0.9, black: 0.1), midpoint: 0.65),
                GradientStop(offset: 1, color: RGBAColor(r: 1, g: 0, b: 0.2)),
            ],
            start: CGPoint(x: 0, y: 228),
            end: CGPoint(x: Double(width), y: 228)
        )

        nodes.append(.path(.rect(CGRect(x: 0, y: 128, width: Double(width), height: Double(stripHeight))),
                           appearance: Appearance(fill: .gradient(rgbGradient))))
        nodes.append(.path(.rect(CGRect(x: 0, y: 168, width: Double(width), height: Double(stripHeight))),
                           appearance: Appearance(fill: .gradient(inkGradient))))
        nodes.append(.path(.rect(CGRect(x: 0, y: 208, width: Double(width), height: Double(stripHeight))),
                           appearance: Appearance(fill: .gradient(mixedGradient))))

        var doc = Document(size: CGSize(width: width, height: height))
        doc.colorSettings = settings
        doc.layers[0].children = nodes
        return doc
    }

    /// Tightly packed RGBA8 pixel buffer read directly from the image's provider (no colour-space conversion
    /// and no CoreGraphics row padding bytes).
    private static func tightlyPackedPixels(_ image: CGImage) throws -> Data {
        let raw = try #require(image.dataProvider?.data as Data?)
        let rowBytes = image.width * 4
        var packed = Data(capacity: rowBytes * image.height)
        for y in 0..<image.height {
            let start = raw.startIndex + y * image.bytesPerRow
            packed.append(raw[start..<(start + rowBytes)])
        }
        return packed
    }

    /// Reads an RGBA pixel in the image's own colour space (matching `MetalColorTests.raw`).
    private static func rawRGBA(_ image: CGImage, _ x: Int, _ y: Int) throws -> [Int] {
        let raw = try #require(image.dataProvider?.data as Data?)
        let o = raw.startIndex + y * image.bytesPerRow + x * 4
        return [Int(raw[o]), Int(raw[o + 1]), Int(raw[o + 2]), Int(raw[o + 3])]
    }

    private static func close(_ a: [Int], _ b: [Int], _ tolerance: Int) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) <= tolerance }
    }

    private static func capture(_ image: CGImage) throws -> (fixture: RenderCaseFixture, rawBuffer: Data) {
        let samples = try sampleCoordinates.map { pt in
            RenderSamplePoint(label: pt.label, x: pt.x, y: pt.y, rgba: try rawRGBA(image, pt.x, pt.y))
        }
        let fixture = RenderCaseFixture(
            width: image.width,
            height: image.height,
            colorSpaceName: image.colorSpace?.name as String?,
            samples: samples
        )
        return (fixture, try tightlyPackedPixels(image))
    }

    private static func renderMetal(_ doc: Document, proof: Bool) throws -> CGImage {
        var options = ArtworkRenderOptions(region: region, scale: 1, background: .white)
        options.proofColors = proof
        return try ArtworkRasterizer.image(of: doc, options: options)
    }

    private static func renderQuartz(_ doc: Document, proof: Bool) throws -> CGImage {
        var options = ArtworkRenderOptions(region: region, scale: 1, background: .white)
        options.proofColors = proof
        return try #require(QuartzRenderer.image(of: doc, options: options))
    }

    fileprivate static func recordAll() throws -> RenderParityFixtureFile {
        var cases: [String: RenderCaseFixture] = [:]
        for config in RenderCaseConfig.all {
            let doc = try buildDocument(config: config)
            let metal = try capture(try renderMetal(doc, proof: config.proofColors))
            cases["metal__\(config.id)"] = metal.fixture
            let quartz = try capture(try renderQuartz(doc, proof: config.proofColors))
            cases["quartz__\(config.id)"] = quartz.fixture
        }
        return RenderParityFixtureFile(
            macOSVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            tolerance: RenderParityMode.channelTolerance,
            cases: cases
        )
    }

    private func verify(caseID: String, image: CGImage) throws {
        let (actual, rawBuffer) = try Self.capture(image)
        if RenderParityMode.dumpDirectory != nil {
            try RenderDumpWriter.write(
                fileName: "render__\(caseID).raw",
                data: rawBuffer,
                valueCount: rawBuffer.count
            )
        }
        let expected = try #require(RenderParityFixtureStore.loaded.cases[caseID], "Missing render fixture for \(caseID)")
        #expect(actual.width == expected.width && actual.height == expected.height, "\(caseID): dimensions mismatch")
        #expect(actual.colorSpaceName == expected.colorSpaceName,
                "\(caseID): colorSpaceName \(String(describing: actual.colorSpaceName)) != \(String(describing: expected.colorSpaceName))")
        #expect(actual.samples.count == expected.samples.count, "\(caseID): sample count mismatch")
        for (got, want) in zip(actual.samples, expected.samples) {
            #expect(got.label == want.label && got.x == want.x && got.y == want.y)
            #expect(Self.close(got.rgba, want.rgba, RenderParityMode.channelTolerance),
                    "\(caseID) \(got.label) @ (\(got.x),\(got.y)): got \(got.rgba), expected \(want.rgba) (tol \(RenderParityMode.channelTolerance))")
        }
    }

    @Test func metalRenderedSwatchesAndGradientsMatchFixtures() throws {
        for config in RenderCaseConfig.all {
            let doc = try Self.buildDocument(config: config)
            let image = try Self.renderMetal(doc, proof: config.proofColors)
            try verify(caseID: "metal__\(config.id)", image: image)
        }
    }

    @Test func quartzRenderedSwatchesAndGradientsMatchFixtures() throws {
        for config in RenderCaseConfig.all {
            let doc = try Self.buildDocument(config: config)
            let image = try Self.renderQuartz(doc, proof: config.proofColors)
            try verify(caseID: "quartz__\(config.id)", image: image)
        }
    }
}
