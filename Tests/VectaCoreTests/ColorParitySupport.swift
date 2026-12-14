@preconcurrency import ColorSync
import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import Synchronization
import Testing
import VectaCore

// MARK: - Execution modes

enum ColorParityMode {
    static let isRecording: Bool = ProcessInfo.processInfo.environment["VECTA_COLOR_RECORD"] == "1"

    static let dumpDirectory: URL? = {
        guard let raw = ProcessInfo.processInfo.environment["VECTA_COLOR_DUMP"], !raw.isEmpty else { return nil }
        return URL(fileURLWithPath: raw, isDirectory: true)
    }()

    /// Sample comparison tolerance when running on a different macOS build or system-profile set.
    static let fallbackTolerance: Double = 2e-4
}

// MARK: - Deterministic binary encoding & digesting

enum ParityValueKind: String, Codable, Sendable {
    case float32Unit
    case float64Unit
    case float64Lab
    case uint16Normalized
    case uint8Normalized
    case structuredColor
}

struct ParityEncoder {
    private(set) var data = Data()
    private(set) var samples: [Double] = []
    private(set) var valueCount: Int = 0
    private static let maxSamples = 16

    init(capacity: Int = 0) {
        if capacity > 0 { data.reserveCapacity(capacity) }
    }

    mutating func appendFloat(_ value: Float) {
        var bits = value.bitPattern.bigEndian
        withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
        if samples.count < Self.maxSamples { samples.append(Double(value)) }
        valueCount += 1
    }

    mutating func appendFloats(_ values: [Float]) {
        data.reserveCapacity(data.count + values.count * 4)
        for v in values { appendFloat(v) }
    }

    mutating func appendDouble(_ value: Double) {
        var bits = value.bitPattern.bigEndian
        withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
        if samples.count < Self.maxSamples { samples.append(value) }
        valueCount += 1
    }

    mutating func appendDoubles(_ values: [Double]) {
        data.reserveCapacity(data.count + values.count * 8)
        for v in values { appendDouble(v) }
    }

    mutating func appendUInt16(_ value: UInt16) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
        if samples.count < Self.maxSamples { samples.append(Double(value) / 65535.0) }
        valueCount += 1
    }

    mutating func appendUInt16s(_ values: [UInt16]) {
        data.reserveCapacity(data.count + values.count * 2)
        for v in values { appendUInt16(v) }
    }

    mutating func appendUInt32Tag(_ value: UInt32) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    mutating func appendUTF8Tag(_ string: String) {
        let utf8 = Array(string.utf8)
        appendUInt32Tag(UInt32(utf8.count))
        data.append(contentsOf: utf8)
    }

    mutating func appendColor(_ color: RGBAColor) {
        appendDouble(color.r)
        appendDouble(color.g)
        appendDouble(color.b)
        appendDouble(color.a)
        switch color.inks {
        case nil:
            appendUInt32Tag(0)
        case .cmyk(let c, let m, let y, let k):
            appendUInt32Tag(1)
            appendDouble(c); appendDouble(m); appendDouble(y); appendDouble(k)
        case .gray(let k):
            appendUInt32Tag(2)
            appendDouble(k)
        case .spot(let name, let tint, let c, let m, let y, let k):
            appendUInt32Tag(3)
            appendUTF8Tag(name)
            appendDouble(tint); appendDouble(c); appendDouble(m); appendDouble(y); appendDouble(k)
        }
    }

    mutating func appendLab(_ lab: LabColor) {
        appendDouble(lab.l)
        appendDouble(lab.a)
        appendDouble(lab.b)
    }

    var sha256Hex: String {
        Self.sha256Hex(of: data)
    }

    static func sha256Hex(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Deterministic A/B dump writer

enum ParityDumpWriter {
    private static let lock = Mutex<Void>(())

    static func write(fileName: String, data: Data, valueCount: Int) throws {
        try writeBatch([(fileName, data, valueCount)])
    }

    static func writeBatch(_ items: [(fileName: String, data: Data, valueCount: Int)]) throws {
        guard let dir = ColorParityMode.dumpDirectory, !items.isEmpty else { return }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var entries: [String: Int] = [:]
        entries.reserveCapacity(items.count)
        for item in items {
            let fileURL = dir.appendingPathComponent(item.fileName)
            try item.data.write(to: fileURL, options: .atomic)
            entries[item.fileName] = item.valueCount
        }
        try updateIndex(in: dir, entries: entries)
    }

    static func updateIndex(in dir: URL, entries: [String: Int]) throws {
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
            for (name, count) in entries { merged[name] = count }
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

// MARK: - Environment & installed profile discovery

struct ColorParityEnvironmentSnapshot: Codable, Equatable, Sendable {
    var macOSVersion: String
    var systemProfiles: [String: String]
}

struct VendorProfileSpec: Codable, Equatable, Sendable {
    var id: String
    var name: String
    var digest: String
}

enum ColorParityEnvironment {
    static let preferredVendorProfiles: [(id: String, prefix: String)] = [
        ("fogra39", "Coated FOGRA39"),
        ("gracol2006", "Coated GRACoL 2006"),
        ("swopv2", "U.S. Web Coated (SWOP) v2"),
    ]

    static let currentSnapshot: ColorParityEnvironmentSnapshot = {
        var profiles: [String: String] = [:]
        if let d = try? ColorProfile.sRGB.resolved().digest { profiles["sRGB"] = d }
        if let d = try? ColorProfile.displayP3.resolved().digest { profiles["displayP3"] = d }
        if let d = try? ColorProfile.adobeRGB.resolved().digest { profiles["adobeRGB"] = d }
        if let d = try? ColorProfile.genericCMYK.resolved().digest { profiles["genericCMYK"] = d }
        if let d = systemColorSyncProfileDigest(kColorSyncGenericLabProfile.takeUnretainedValue()) { profiles["genericLab"] = d }
        if let d = systemColorSyncProfileDigest(kColorSyncGenericXYZProfile.takeUnretainedValue()) { profiles["genericXYZ"] = d }
        return ColorParityEnvironmentSnapshot(
            macOSVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            systemProfiles: profiles
        )
    }()

    private static func systemColorSyncProfileDigest(_ name: CFString) -> String? {
        guard let sync = ColorSyncProfileCreateWithName(name)?.takeRetainedValue(),
              let data = ColorSyncProfileCopyData(sync, nil)?.takeRetainedValue() as Data? else { return nil }
        return ParityEncoder.sha256Hex(of: data)
    }

    struct ResolvedInstalledCMYK: Sendable {
        var name: String
        var digest: String
        var profile: ColorProfile
    }

    /// All installed CMYK profiles indexed by SHA-256 of their loaded bytes.
    static let installedCMYKByDigest: [String: ResolvedInstalledCMYK] = {
        var out: [String: ResolvedInstalledCMYK] = [:]
        for item in InstalledProfile.all(.cmyk) {
            guard let loaded = try? item.load(), let resolved = try? loaded.resolved() else { continue }
            if out[resolved.digest] == nil {
                out[resolved.digest] = ResolvedInstalledCMYK(name: item.name, digest: resolved.digest, profile: loaded)
            }
        }
        return out
    }()

    /// Finds installed CMYK profiles matching the preferred vendor press profiles (for recording).
    static func discoverVendorProfilesForRecording() -> [(spec: VendorProfileSpec, profile: ColorProfile)] {
        let all = InstalledProfile.all(.cmyk)
        var picked: [(spec: VendorProfileSpec, profile: ColorProfile)] = []
        var usedDigests = Set<String>()
        for target in preferredVendorProfiles {
            guard let hit = all.first(where: { $0.name.hasPrefix(target.prefix) }),
                  let loaded = try? hit.load(),
                  let resolved = try? loaded.resolved(),
                  usedDigests.insert(resolved.digest).inserted else { continue }
            picked.append((VendorProfileSpec(id: target.id, name: hit.name, digest: resolved.digest), loaded))
        }
        return picked
    }

    static func installedCMYK(digest: String?) -> ColorProfile? {
        guard let digest else { return nil }
        return installedCMYKByDigest[digest]?.profile
    }
}

// MARK: - Deterministic patch sets & test document

enum ColorParityPatches {
    static let rgbProfiles: [(id: String, profile: ColorProfile)] = [
        ("srgb", .sRGB),
        ("display-p3", .displayP3),
        ("adobe-rgb", .adobeRGB),
    ]

    static let intents: [(id: String, intent: RenderingIntent)] = [
        ("perceptual", .perceptual),
        ("relative", .relativeColorimetric),
        ("saturation", .saturation),
        ("absolute", .absoluteColorimetric),
    ]

    static let rgbColors: [RGBAColor] = {
        var out: [RGBAColor] = []
        out.reserveCapacity(1050)
        // 9x9x9 grid
        for r in 0..<9 {
            for g in 0..<9 {
                for b in 0..<9 {
                    out.append(RGBAColor(r: Double(r) / 8.0, g: Double(g) / 8.0, b: Double(b) / 8.0))
                }
            }
        }
        // 256-step neutral ramp
        for i in 0...255 {
            let v = Double(i) / 255.0
            out.append(RGBAColor(r: v, g: v, b: v))
        }
        // Primaries and secondaries
        let primariesAndSecondaries: [(Double, Double, Double)] = [
            (1, 0, 0), (0, 1, 0), (0, 0, 1),
            (1, 1, 0), (0, 1, 1), (1, 0, 1),
        ]
        for (r, g, b) in primariesAndSecondaries { out.append(RGBAColor(r: r, g: g, b: b)) }
        // Values within 2/255 of black and of white
        let d1 = 1.0 / 255.0, d2 = 2.0 / 255.0, dh = 0.5 / 255.0
        let w1 = 254.0 / 255.0, w2 = 253.0 / 255.0, wh = 254.5 / 255.0
        let nearEnds: [(Double, Double, Double)] = [
            (0, 0, 0), (0.0002, 0.0002, 0.0002), (0.0005, 0.0005, 0.0005),
            (dh, 0, 0), (0, dh, 0), (0, 0, dh), (dh, dh, dh),
            (d1, 0, 0), (0, d1, 0), (0, 0, d1), (d1, d1, d1),
            (d2, 0, 0), (0, d2, 0), (0, 0, d2), (d2, d1, 0), (d2, d2, d2),
            (w2, w2, w2), (w2, w1, 1), (w2, 1, 1), (1, w2, 1), (1, 1, w2),
            (w1, w1, w1), (w1, 1, 1), (1, w1, 1), (1, 1, w1),
            (wh, wh, wh), (0.9995, 0.9995, 0.9995), (0.9998, 0.9998, 0.9998), (1, 1, 1),
        ]
        for (r, g, b) in nearEnds { out.append(RGBAColor(r: r, g: g, b: b)) }
        return out
    }()

    static let rgbFloats: [Float] = {
        var out: [Float] = []
        out.reserveCapacity(rgbColors.count * 3)
        for c in rgbColors {
            out.append(Float(c.r)); out.append(Float(c.g)); out.append(Float(c.b))
        }
        return out
    }()

    static let cmykInks: [InkComponents] = {
        var out: [InkComponents] = []
        out.reserveCapacity(780)
        // 5x5x5x5 grid
        for c in 0..<5 {
            for m in 0..<5 {
                for y in 0..<5 {
                    for k in 0..<5 {
                        out.append(.cmyk(c: Double(c) / 4.0, m: Double(m) / 4.0, y: Double(y) / 4.0, k: Double(k) / 4.0))
                    }
                }
            }
        }
        // 33-step ramp of each single ink (C, M, Y) and 33-step K ramp
        for i in 0...32 { out.append(.cmyk(c: Double(i) / 32.0, m: 0, y: 0, k: 0)) }
        for i in 0...32 { out.append(.cmyk(c: 0, m: Double(i) / 32.0, y: 0, k: 0)) }
        for i in 0...32 { out.append(.cmyk(c: 0, m: 0, y: Double(i) / 32.0, k: 0)) }
        for i in 0...32 { out.append(.cmyk(c: 0, m: 0, y: 0, k: Double(i) / 32.0)) }
        // Rich blacks and edge inks
        let extras: [(Double, Double, Double, Double)] = [
            (0.60, 0.40, 0.40, 1.00),
            (0.40, 0.30, 0.30, 1.00),
            (0.50, 0.40, 0.40, 1.00),
            (0.75, 0.68, 0.67, 0.90),
            (0.80, 0.70, 0.70, 1.00),
            (1.00, 1.00, 1.00, 1.00),
            (0.001, 0, 0, 0),
            (0, 0, 0, 0.999),
        ]
        for (c, m, y, k) in extras { out.append(.cmyk(c: c, m: m, y: y, k: k)) }
        return out
    }()

    static let cmykFloats: [Float] = {
        var out: [Float] = []
        out.reserveCapacity(cmykInks.count * 4)
        for ink in cmykInks {
            let p = ink.process
            out.append(Float(p.c)); out.append(Float(p.m)); out.append(Float(p.y)); out.append(Float(p.k))
        }
        return out
    }()

    static let softProofProbePoints: [(Double, Double, Double)] = [
        (0, 0, 0), (1, 1, 1), (1, 0, 0), (0, 1, 0), (0, 0, 1),
        (1, 1, 0), (0, 1, 1), (1, 0, 1),
        (0.5, 0.5, 0.5), (0.5, 0.25, 0.75), (0.125, 0.875, 0.375),
        (0.41, 0.53, 0.29), (0.03, 0.97, 0.11), (0.92, 0.18, 0.64),
        (-0.1, 0.5, 1.2), (0.002, 0.002, 0.998),
    ]

    /// Builds a deterministic document containing RGB colours, CMYK, gray and spot inks, a gradient,
    /// swatches, effect colours, a text run fill, a group and an artboard background.
    static func testDocument(settings: ColorSettings = ColorSettings()) throws -> Document {
        let engine = try ColorEngine(settings: settings)
        let blackInk = try engine.cmyk(cyan: 0, magenta: 0, yellow: 0, black: 1)
        let cyanInk = try engine.cmyk(cyan: 0.6, magenta: 0, yellow: 0, black: 0)
        let mixedInk = try engine.cmyk(cyan: 0.3, magenta: 0.5, yellow: 0.2, black: 0.1)
        let paperInk = try engine.cmyk(cyan: 0, magenta: 0, yellow: 0, black: 0)
        let grayInk = try engine.grayInk(0.45)
        let spotOrange = try engine.spot(name: "PANTONE 185 C", tint: 0.65, cyan: 0, magenta: 0.91, yellow: 0.76, black: 0)
        let spotBlack = try engine.spot(name: "Spot K", tint: 0.5, cyan: 0, magenta: 0, yellow: 0, black: 0.8)

        let rect = VectorPath.rect(CGRect(x: 0, y: 0, width: 20, height: 20))
        let gradient = Gradient(
            stops: [
                GradientStop(offset: 0, color: RGBAColor(r: 0.2, g: 0.4, b: 0.8), midpoint: 0.3),
                GradientStop(offset: 0.55, color: mixedInk, midpoint: 0.7),
                GradientStop(offset: 1, color: spotOrange),
            ],
            start: .zero,
            end: CGPoint(x: 20, y: 0)
        )
        let rgbAndEffects = Node.path(
            rect,
            appearance: Appearance(
                fills: [Fill(.solid(RGBAColor(r: 0.85, g: 0.2, b: 0.25)))],
                strokes: [Stroke(.gradient(gradient), width: 2)],
                effects: [
                    .dropShadow(offset: CGPoint(x: 2, y: 2), blur: 4, color: RGBAColor(r: 0.1, g: 0.2, b: 0.3, a: 0.5)),
                    .outerGlow(blur: 3, color: cyanInk.withAlpha(0.8)),
                ]
            )
        )
        let inkNodes: [Node] = [
            .path(rect, appearance: Appearance(fill: .solid(blackInk))),
            .path(rect, appearance: Appearance(fill: .solid(grayInk))),
            .path(rect, appearance: Appearance(fill: .solid(spotBlack))),
            .path(rect, appearance: Appearance(fill: .solid(paperInk))),
        ]
        var text = Node(content: .text(TextContent("Hello", at: .zero)), appearance: Appearance(fill: .solid(blackInk)))
        text.text?.runs.append(TextRun(" RGB", style: CharacterStyle(fill: .solid(RGBAColor(r: 0.12, g: 0.68, b: 0.34)))))
        text.text?.runs.append(TextRun(" Spot", style: CharacterStyle(fill: .solid(spotOrange))))
        let grouped = Node.group([
            .path(rect, appearance: Appearance(fill: .solid(RGBAColor(r: 0.55, g: 0.25, b: 0.72)))),
            .path(rect, appearance: Appearance(fill: .solid(mixedInk))),
        ])

        var doc = Document(size: CGSize(width: 200, height: 200))
        doc.colorSettings = settings
        doc.layers[0].children = [rgbAndEffects] + inkNodes + [text, grouped]
        doc.artboards[0].background = RGBAColor(r: 0.96, g: 0.94, b: 0.90)
        doc.swatches = [
            Swatch(name: "RGB Vivid", paint: .solid(RGBAColor(r: 0.95, g: 0.1, b: 0.4))),
            Swatch(name: "RGB Neutral", paint: .solid(RGBAColor(white: 0.5))),
            Swatch(name: "CMYK K", paint: .solid(blackInk)),
            Swatch(name: "CMYK C", paint: .solid(cyanInk)),
            Swatch(name: "CMYK Mix", paint: .solid(mixedInk)),
            Swatch(name: "CMYK Paper", paint: .solid(paperInk)),
            Swatch(name: "Gray Ink", paint: .solid(grayInk)),
            Swatch(name: "Spot Orange", paint: .solid(spotOrange)),
            Swatch(name: "Spot K", paint: .solid(spotBlack)),
            Swatch(name: "Grad Swatch", paint: .gradient(gradient)),
        ]
        return doc
    }
}

// MARK: - Fixture schema & store

struct NumericCaseFixture: Codable, Equatable, Sendable {
    var sha256: String
    var count: Int
    var kind: ParityValueKind
    var samples: [Double]
}

struct ProfileFactFixture: Codable, Equatable, Sendable {
    var name: String
    var digest: String
    var colorModel: String
    var deviceClass: String
    var channelCount: Int
    var colorSpaceName: String?
    var byteCount: Int
}

struct BadInputErrorFixture: Codable, Equatable, Sendable {
    var errorCase: String
    var localizedDescription: String
}

struct ColorParityFixtureFile: Codable, Equatable, Sendable {
    var environment: ColorParityEnvironmentSnapshot
    var vendorProfiles: [VendorProfileSpec]
    var numericCases: [String: NumericCaseFixture]
    var profileFacts: [String: ProfileFactFixture]
    var badInputErrors: [String: BadInputErrorFixture]
}

enum ColorParityStore {
    private static let mismatchLogged = Mutex<Bool>(false)

    static var sourceFixtureURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures", isDirectory: true)
            .appendingPathComponent("color-parity.json")
    }

    static let loaded: ColorParityFixtureFile = {
        if ColorParityMode.isRecording {
            do {
                let recorded = try ColorParityComputation.recordAll()
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                let json = try encoder.encode(recorded)
                try FileManager.default.createDirectory(at: sourceFixtureURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try json.write(to: sourceFixtureURL, options: .atomic)
                return recorded
            } catch {
                fatalError("Failed to record color parity fixtures: \(error)")
            }
        }
        guard let url = Bundle.module.url(forResource: "color-parity", withExtension: "json", subdirectory: "Fixtures"),
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(ColorParityFixtureFile.self, from: data) else {
            fatalError("Missing or corrupt Fixtures/color-parity.json; run with VECTA_COLOR_RECORD=1 to generate it.")
        }
        return decoded
    }()

    static func vendorDigest(id: String) -> String? {
        loaded.vendorProfiles.first { $0.id == id }?.digest
    }

    static func vendorName(id: String) -> String {
        loaded.vendorProfiles.first { $0.id == id }?.name ?? id
    }

    static var environmentMatches: Bool {
        let current = ColorParityEnvironment.currentSnapshot
        let recorded = loaded.environment
        if current == recorded { return true }
        mismatchLogged.withLock { logged in
            guard !logged else { return }
            logged = true
            var reasons: [String] = []
            if current.macOSVersion != recorded.macOSVersion {
                reasons.append("macOS version \(current.macOSVersion) != recorded \(recorded.macOSVersion)")
            }
            for key in Set(current.systemProfiles.keys).union(recorded.systemProfiles.keys).sorted() {
                if current.systemProfiles[key] != recorded.systemProfiles[key] {
                    reasons.append("system profile \(key) digest differs")
                }
            }
            print("ColorParityTests: exact digest comparison was not possible (\(reasons.joined(separator: "; "))); comparing 16 stored samples within \(ColorParityMode.fallbackTolerance).")
        }
        return false
    }

    static func verifyBatch(_ results: [ColorParityComputation.NumericResult]) throws {
        if ColorParityMode.dumpDirectory != nil {
            try ParityDumpWriter.writeBatch(results.map { ("core__\($0.id).bin", $0.encoder.data, $0.encoder.valueCount) })
        }
        for r in results {
            try verify(id: r.id, encoded: r.encoder, kind: r.kind, dump: false)
        }
    }

    static func verify(id: String, encoded: ParityEncoder, kind: ParityValueKind, dump: Bool = true) throws {
        if dump, ColorParityMode.dumpDirectory != nil {
            try ParityDumpWriter.write(fileName: "core__\(id).bin", data: encoded.data, valueCount: encoded.valueCount)
        }
        let expected = try #require(loaded.numericCases[id], "Missing fixture for case \(id)")
        #expect(encoded.valueCount == expected.count, "Case \(id): value count \(encoded.valueCount) != \(expected.count)")
        #expect(kind == expected.kind, "Case \(id): kind \(kind) != \(expected.kind)")
        if environmentMatches {
            if encoded.sha256Hex != expected.sha256 {
                let diffSummary = zip(encoded.samples, expected.samples).enumerated()
                    .first { $0.element.0 != $0.element.1 }
                    .map { "first sample diff at [\($0.offset)]: got \($0.element.0) expected \($0.element.1)" }
                    ?? "first 16 samples match; difference is later in stream"
                Issue.record("Case \(id): SHA-256 mismatch (got \(encoded.sha256Hex), expected \(expected.sha256); \(diffSummary))")
            }
        } else {
            let tol = tolerance(for: kind)
            #expect(encoded.samples.count == expected.samples.count, "Case \(id): sample count mismatch")
            for (i, (got, want)) in zip(encoded.samples, expected.samples).enumerated() {
                let delta = abs(got - want)
                #expect(delta <= tol, "Case \(id) sample[\(i)]: got \(got), expected \(want), diff \(delta) > \(tol)")
            }
        }
    }

    private static func tolerance(for kind: ParityValueKind) -> Double {
        switch kind {
        case .float64Lab: ColorParityMode.fallbackTolerance * 100.0
        case .float32Unit, .float64Unit, .uint16Normalized, .uint8Normalized, .structuredColor:
            ColorParityMode.fallbackTolerance
        }
    }

    static func verifyProfileFact(id: String, actual: ProfileFactFixture, dependsOnSystemProfileBytes: Bool) throws {
        if ColorParityMode.dumpDirectory != nil {
            let line = "\(actual.name)\n\(actual.digest)\n\(actual.colorModel)\n\(actual.deviceClass)\n\(actual.channelCount)\n\(actual.colorSpaceName ?? "<nil>")\n\(actual.byteCount)\n"
            let bytes = Data(line.utf8)
            try ParityDumpWriter.write(fileName: "core__profile_fact__\(id).bin", data: bytes, valueCount: bytes.count)
        }
        let expected = try #require(loaded.profileFacts[id], "Missing profile fact fixture for \(id)")
        #expect(actual.name == expected.name, "Profile \(id): name \(actual.name) != \(expected.name)")
        #expect(actual.colorModel == expected.colorModel, "Profile \(id): colorModel")
        #expect(actual.deviceClass == expected.deviceClass, "Profile \(id): deviceClass")
        #expect(actual.channelCount == expected.channelCount, "Profile \(id): channelCount")
        #expect(actual.colorSpaceName == expected.colorSpaceName, "Profile \(id): colorSpaceName")
        if environmentMatches || !dependsOnSystemProfileBytes {
            #expect(actual.digest == expected.digest, "Profile \(id): digest")
            #expect(actual.byteCount == expected.byteCount, "Profile \(id): byteCount")
        }
    }

    static func verifyBadInputError(id: String, actual: BadInputErrorFixture) throws {
        if ColorParityMode.dumpDirectory != nil {
            let line = "\(actual.errorCase)\n\(actual.localizedDescription)\n"
            let bytes = Data(line.utf8)
            try ParityDumpWriter.write(fileName: "core__bad_input__\(id).bin", data: bytes, valueCount: bytes.count)
        }
        let expected = try #require(loaded.badInputErrors[id], "Missing bad input fixture for \(id)")
        #expect(actual.errorCase == expected.errorCase, "Bad input \(id): case \(actual.errorCase) != \(expected.errorCase)")
        #expect(actual.localizedDescription == expected.localizedDescription,
                "Bad input \(id): description \(actual.localizedDescription) != \(expected.localizedDescription)")
    }
}

// MARK: - Parity computations (shared by record & compare modes)

enum ColorParityComputation {
    struct NumericResult {
        var id: String
        var encoder: ParityEncoder
        var kind: ParityValueKind
    }

    static func runMatrix(cmykID: String, cmykProfile: ColorProfile) throws -> [NumericResult] {
        var results: [NumericResult] = []
        results.reserveCapacity(3 * 4 * 2 * 10)
        for (rgbID, rgbProfile) in ColorParityPatches.rgbProfiles {
            for (intentID, intent) in ColorParityPatches.intents {
                for bpc in [true, false] {
                    let prefix = "matrix__\(rgbID)__\(cmykID)__\(intentID)__bpc\(bpc ? 1 : 0)"
                    let settings = ColorSettings(
                        mode: .cmyk,
                        rgbProfile: rgbProfile,
                        cmykProfile: cmykProfile,
                        intent: intent,
                        blackPointCompensation: bpc
                    )
                    let engine = try ColorEngine(settings: settings)
                    let sepConv = engine.separationConversion
                    let prevConv = engine.previewConversion

                    // 1. Conversion metadata (sourceBlack, destinationBlack, intents)
                    var meta = ParityEncoder(capacity: 40)
                    meta.appendDouble(sepConv.sourceBlack)
                    meta.appendDouble(sepConv.destinationBlack)
                    meta.appendDouble(prevConv.sourceBlack)
                    meta.appendDouble(prevConv.destinationBlack)
                    // The case name, which is the same whichever intent type the conversion reports.
                    meta.appendUTF8Tag("\(sepConv.intent)")
                    meta.appendUTF8Tag("\(prevConv.intent)")
                    results.append(NumericResult(id: "\(prefix)__conv_meta", encoder: meta, kind: .float64Unit))

                    // 2. separationConversion.convert on RGB patches
                    let sepFloats = try sepConv.convert(ColorParityPatches.rgbFloats)
                    var sepEnc = ParityEncoder(capacity: sepFloats.count * 4)
                    sepEnc.appendFloats(sepFloats)
                    results.append(NumericResult(id: "\(prefix)__sep_conv", encoder: sepEnc, kind: .float32Unit))

                    // 3. previewConversion.convert on CMYK patches
                    let prevFloats = try prevConv.convert(ColorParityPatches.cmykFloats)
                    var prevEnc = ParityEncoder(capacity: prevFloats.count * 4)
                    prevEnc.appendFloats(prevFloats)
                    results.append(NumericResult(id: "\(prefix)__prev_conv", encoder: prevEnc, kind: .float32Unit))

                    // 4. engine.separated on RGB patches
                    let separated = try engine.separated(ColorParityPatches.rgbColors)
                    var separatedEnc = ParityEncoder(capacity: separated.count * 68)
                    for c in separated { separatedEnc.appendColor(c) }
                    results.append(NumericResult(id: "\(prefix)__separated", encoder: separatedEnc, kind: .structuredColor))

                    // 5. engine.previews on CMYK patches
                    let previews = try engine.previews(ColorParityPatches.cmykInks)
                    var previewsEnc = ParityEncoder(capacity: previews.count * 36)
                    for c in previews { previewsEnc.appendColor(c) }
                    results.append(NumericResult(id: "\(prefix)__previews", encoder: previewsEnc, kind: .structuredColor))

                    // 6. engine.proofs on RGB patches + sample ink colours
                    let sampleInkColors = zip(ColorParityPatches.cmykInks.prefix(16), previews.prefix(16)).map {
                        RGBAColor(inks: $0.0, preview: $0.1)
                    }
                    let proofs = try engine.proofs(ColorParityPatches.rgbColors + sampleInkColors)
                    var proofsEnc = ParityEncoder(capacity: proofs.count * 40)
                    for c in proofs { proofsEnc.appendColor(c) }
                    results.append(NumericResult(id: "\(prefix)__proofs", encoder: proofsEnc, kind: .structuredColor))

                    // 7. engine.labs on both RGB colours and ink colours
                    let cmykInkColors = zip(ColorParityPatches.cmykInks, previews).map {
                        RGBAColor(inks: $0.0, preview: $0.1)
                    }
                    let labs = try engine.labs(ColorParityPatches.rgbColors + cmykInkColors)
                    var labsEnc = ParityEncoder(capacity: labs.count * 24)
                    for lab in labs { labsEnc.appendLab(lab) }
                    results.append(NumericResult(id: "\(prefix)__labs", encoder: labsEnc, kind: .float64Lab))

                    // 8. engine.gamutDistances on RGB patches + ink colours
                    let distances = try engine.gamutDistances(ColorParityPatches.rgbColors + sampleInkColors)
                    var distEnc = ParityEncoder(capacity: distances.count * 8)
                    distEnc.appendDoubles(distances)
                    results.append(NumericResult(id: "\(prefix)__gamut_distances", encoder: distEnc, kind: .float64Lab))

                    // 9. engine.softProofTable() (grid 33) + lookup probes
                    let table33 = try engine.softProofTable()
                    #expect(table33.gridSize == 33)
                    var t33Enc = ParityEncoder(capacity: table33.rgba16.count * 2)
                    t33Enc.appendUInt16s(table33.rgba16)
                    results.append(NumericResult(id: "\(prefix)__softproof_33", encoder: t33Enc, kind: .uint16Normalized))

                    var t33Lookup = ParityEncoder(capacity: ColorParityPatches.softProofProbePoints.count * 24)
                    for (r, g, b) in ColorParityPatches.softProofProbePoints {
                        let p = table33.lookup(r: r, g: g, b: b)
                        t33Lookup.appendDouble(p.r); t33Lookup.appendDouble(p.g); t33Lookup.appendDouble(p.b)
                    }
                    results.append(NumericResult(id: "\(prefix)__softproof_33_lookup", encoder: t33Lookup, kind: .float64Unit))

                    // 10. engine.softProofTable(gridSize: 17) + lookup probes
                    let table17 = try engine.softProofTable(gridSize: 17)
                    #expect(table17.gridSize == 17)
                    var t17Enc = ParityEncoder(capacity: table17.rgba16.count * 2)
                    t17Enc.appendUInt16s(table17.rgba16)
                    results.append(NumericResult(id: "\(prefix)__softproof_17", encoder: t17Enc, kind: .uint16Normalized))

                    var t17Lookup = ParityEncoder(capacity: ColorParityPatches.softProofProbePoints.count * 24)
                    for (r, g, b) in ColorParityPatches.softProofProbePoints {
                        let p = table17.lookup(r: r, g: g, b: b)
                        t17Lookup.appendDouble(p.r); t17Lookup.appendDouble(p.g); t17Lookup.appendDouble(p.b)
                    }
                    results.append(NumericResult(id: "\(prefix)__softproof_17_lookup", encoder: t17Lookup, kind: .float64Unit))
                }
            }
        }
        return results
    }

    static func runInkHandling(tag: String, settings: ColorSettings) throws -> [NumericResult] {
        let engine = try ColorEngine(settings: settings)
        var results: [NumericResult] = []
        let prefix = "ink__\(tag)"

        // Gray inks at several steps (plus clamping & alpha)
        let grayValues: [Double] = [0.0, 0.05, 0.1, 0.25, 0.5, 0.75, 0.9, 0.95, 1.0, -0.1, 1.2]
        var grayEnc = ParityEncoder()
        for (idx, k) in grayValues.enumerated() {
            let alpha = idx == 4 ? 0.6 : 1.0
            grayEnc.appendColor(try engine.grayInk(k, alpha: alpha))
        }
        results.append(NumericResult(id: "\(prefix)__gray_inks", encoder: grayEnc, kind: .structuredColor))

        // Spot inks at several tints (both direct constructor and engine.spot(_:tint:))
        let spotTints: [Double] = [0.0, 0.1, 0.25, 0.5, 0.75, 0.9, 1.0]
        let spotBases: [RGBAColor] = [
            try engine.spot(name: "PANTONE 185 C", tint: 1, cyan: 0, magenta: 0.91, yellow: 0.76, black: 0),
            try engine.spot(name: "Reflex Blue", tint: 1, cyan: 1, magenta: 0.73, yellow: 0, black: 0.02, alpha: 0.8),
            try engine.spot(name: "Metallic Gold", tint: 1, cyan: 0.1, magenta: 0.3, yellow: 0.9, black: 0.1),
            try engine.spot(name: "Spot K", tint: 1, cyan: 0, magenta: 0, yellow: 0, black: 0.8),
        ]
        var spotEnc = ParityEncoder()
        for base in spotBases {
            for tint in spotTints {
                let tinted = try #require(try engine.spot(base, tint: tint))
                spotEnc.appendColor(tinted)
            }
        }
        #expect(try engine.spot(RGBAColor(r: 0.2, g: 0.4, b: 0.6), tint: 0.5) == nil)
        results.append(NumericResult(id: "\(prefix)__spot_tints", encoder: spotEnc, kind: .structuredColor))

        // Gradient with ink stops and non-centred midpoints: ramp + rampComponents
        let cyan = try engine.cmyk(cyan: 1, magenta: 0, yellow: 0, black: 0)
        let magenta = try engine.cmyk(cyan: 0, magenta: 1, yellow: 0, black: 0.2)
        let gray50 = try engine.grayInk(0.5)
        let spotGold = spotBases[2]
        let inkGradient = Gradient(
            stops: [
                GradientStop(offset: 0, color: cyan, midpoint: 0.25),
                GradientStop(offset: 0.65, color: magenta, midpoint: 0.75),
                GradientStop(offset: 0.85, color: spotGold, midpoint: 0.35),
                GradientStop(offset: 1, color: gray50),
            ],
            start: .zero,
            end: CGPoint(x: 256, y: 0)
        )
        let ramp = try engine.ramp(inkGradient, count: 256)
        var rampEnc = ParityEncoder(capacity: ramp.count * 64)
        for c in ramp { rampEnc.appendColor(c) }
        results.append(NumericResult(id: "\(prefix)__ink_ramp", encoder: rampEnc, kind: .structuredColor))

        let rampComps = try engine.rampComponents(inkGradient, count: 256)
        var rampCompEnc = ParityEncoder(capacity: rampComps.count * 16)
        for v in rampComps {
            rampCompEnc.appendFloat(v.x); rampCompEnc.appendFloat(v.y)
            rampCompEnc.appendFloat(v.z); rampCompEnc.appendFloat(v.w)
        }
        results.append(NumericResult(id: "\(prefix)__ink_ramp_components", encoder: rampCompEnc, kind: .float32Unit))

        // Mixed ink + RGB gradient with non-centred midpoint
        let mixedGradient = Gradient(
            stops: [
                GradientStop(offset: 0, color: cyan, midpoint: 0.3),
                GradientStop(offset: 1, color: RGBAColor(r: 0.95, g: 0.15, b: 0.3, a: 0.85)),
            ],
            start: .zero,
            end: CGPoint(x: 256, y: 0)
        )
        let mixedRamp = try engine.ramp(mixedGradient, count: 128)
        var mixedEnc = ParityEncoder(capacity: mixedRamp.count * 48)
        for c in mixedRamp { mixedEnc.appendColor(c) }
        results.append(NumericResult(id: "\(prefix)__mixed_ramp", encoder: mixedEnc, kind: .structuredColor))

        // cgColor component values for .screen and .print
        let cgSamples: [RGBAColor] = [
            cyan,
            try engine.cmyk(cyan: 0.2, magenta: 0.4, yellow: 0.6, black: 0.8, alpha: 0.75),
            gray50,
            try #require(try engine.spot(spotBases[0], tint: 0.5)),
            RGBAColor(r: 0.2, g: 0.4, b: 0.8, a: 0.5),
        ]
        for destination in [OutputDestination.screen, .print] {
            var cgEnc = ParityEncoder()
            for c in cgSamples {
                let cg = engine.cgColor(c, for: destination)
                let expectedSpace = engine.outputColorSpace(for: c, destination: destination)
                #expect(cg.colorSpace?.model == expectedSpace.model)
                let comps = try #require(cg.components)
                cgEnc.appendUInt32Tag(UInt32(comps.count))
                for v in comps { cgEnc.appendDouble(Double(v)) }
            }
            results.append(NumericResult(id: "\(prefix)__cgcolor_\(destination.rawValue)", encoder: cgEnc, kind: .float64Unit))
        }

        // cgGradient sampled via 256x1 16-bit CGContext for .screen and .print (all-ink and mixed)
        let screenInk = try sampleCGGradient(
            try engine.cgGradient(inkGradient, for: .screen),
            space: engine.rgbProfile.colorSpace,
            isCMYK: false
        )
        results.append(NumericResult(id: "\(prefix)__cggradient_ink_screen", encoder: screenInk, kind: .uint16Normalized))

        let printInk = try sampleCGGradient(
            try engine.cgGradient(inkGradient, for: .print),
            space: engine.cmykProfile.colorSpace,
            isCMYK: true
        )
        results.append(NumericResult(id: "\(prefix)__cggradient_ink_print", encoder: printInk, kind: .uint16Normalized))

        let screenMixed = try sampleCGGradient(
            try engine.cgGradient(mixedGradient, for: .screen),
            space: engine.rgbProfile.colorSpace,
            isCMYK: false
        )
        results.append(NumericResult(id: "\(prefix)__cggradient_mixed_screen", encoder: screenMixed, kind: .uint16Normalized))

        let printMixed = try sampleCGGradient(
            try engine.cgGradient(mixedGradient, for: .print),
            space: engine.rgbProfile.colorSpace,
            isCMYK: false
        )
        results.append(NumericResult(id: "\(prefix)__cggradient_mixed_print", encoder: printMixed, kind: .uint16Normalized))

        return results
    }

    private static func sampleCGGradient(_ gradient: CGGradient, space: CGColorSpace, isCMYK: Bool) throws -> ParityEncoder {
        let width = 256
        let bitmapInfo: UInt32 = (isCMYK ? CGImageAlphaInfo.none.rawValue : CGImageAlphaInfo.premultipliedLast.rawValue)
            | CGBitmapInfo.byteOrder16Little.rawValue
        let ctx = try #require(CGContext(
            data: nil,
            width: width,
            height: 1,
            bitsPerComponent: 16,
            bytesPerRow: width * 4 * 2,
            space: space,
            bitmapInfo: bitmapInfo
        ))
        ctx.drawLinearGradient(
            gradient,
            start: CGPoint(x: 0.5, y: 0),
            end: CGPoint(x: Double(width) - 0.5, y: 0),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        )
        let raw = try #require(ctx.data).assumingMemoryBound(to: UInt16.self)
        var enc = ParityEncoder(capacity: width * 4 * 2)
        for i in 0..<(width * 4) { enc.appendUInt16(raw[i]) }
        return enc
    }

    static func encodeDocumentColors(_ doc: Document) -> ParityEncoder {
        var enc = ParityEncoder()
        doc.forEachColor { enc.appendColor($0) }
        return enc
    }

    static func runCoreDocumentConversions() throws -> [NumericResult] {
        var results: [NumericResult] = []
        let base = try ColorParityPatches.testDocument()

        // convertedToCMYK
        let cmykDoc = try base.convertedToCMYK()
        results.append(NumericResult(id: "doc__converted_to_cmyk", encoder: encodeDocumentColors(cmykDoc), kind: .structuredColor))

        // convertedToRGB (from mixed doc and from CMYK doc)
        results.append(NumericResult(id: "doc__converted_to_rgb_from_mixed", encoder: encodeDocumentColors(base.convertedToRGB()), kind: .structuredColor))
        results.append(NumericResult(id: "doc__converted_to_rgb_from_cmyk", encoder: encodeDocumentColors(cmykDoc.convertedToRGB()), kind: .structuredColor))

        // assigningColorSettings (change RGB profile, CMYK profile, intent, BPC)
        let derivedCMYK = try ColorFixtures.genericCMYKCopy()
        let assignedSettings = ColorSettings(
            mode: .cmyk,
            rgbProfile: .displayP3,
            cmykProfile: derivedCMYK,
            intent: .absoluteColorimetric,
            blackPointCompensation: false
        )
        let assigned = try base.assigningColorSettings(assignedSettings)
        results.append(NumericResult(id: "doc__assigning_color_settings", encoder: encodeDocumentColors(assigned), kind: .structuredColor))

        // refreshingColorPreviews (corrupt ink previews first, then refresh)
        let stale = base.mappingColors { c in
            guard c.inks != nil else { return c }
            var dirty = c
            dirty.r = 0.123; dirty.g = 0.456; dirty.b = 0.789
            return dirty
        }
        let refreshed = try stale.refreshingColorPreviews()
        results.append(NumericResult(id: "doc__refreshing_color_previews", encoder: encodeDocumentColors(refreshed), kind: .structuredColor))

        // convertedToCMYKProfile to derived copy with each InkPreservation option
        let preservations: [(String, InkPreservation)] = [
            ("none", []),
            ("blackOnly", .blackOnly),
            ("purePrimaries", .purePrimaries),
            ("numbers", .numbers),
        ]
        for (pName, preservation) in preservations {
            let converted = try base.convertedToCMYKProfile(derivedCMYK, preserving: preservation)
            results.append(NumericResult(
                id: "doc__cmyk_profile_derived__\(pName)",
                encoder: encodeDocumentColors(converted),
                kind: .structuredColor
            ))
        }

        // convertedToRGBProfile: sRGB -> Display P3 and -> Adobe RGB, each intent, BPC on and off
        let rgbTargets: [(String, ColorProfile)] = [
            ("display-p3", .displayP3),
            ("adobe-rgb", .adobeRGB),
        ]
        for (targetID, targetProfile) in rgbTargets {
            for (intentID, intent) in ColorParityPatches.intents {
                for bpc in [true, false] {
                    let converted = try base.convertedToRGBProfile(targetProfile, intent: intent, blackPointCompensation: bpc)
                    results.append(NumericResult(
                        id: "doc__rgb_profile_\(targetID)__\(intentID)__bpc\(bpc ? 1 : 0)",
                        encoder: encodeDocumentColors(converted),
                        kind: .structuredColor
                    ))
                }
            }
        }

        return results
    }

    static func runVendorDocumentConversions(vendorID: String, vendorProfile: ColorProfile) throws -> [NumericResult] {
        var results: [NumericResult] = []
        let base = try ColorParityPatches.testDocument()
        let preservations: [(String, InkPreservation)] = [
            ("none", []),
            ("blackOnly", .blackOnly),
            ("purePrimaries", .purePrimaries),
            ("numbers", .numbers),
        ]
        for (pName, preservation) in preservations {
            let converted = try base.convertedToCMYKProfile(vendorProfile, preserving: preservation)
            results.append(NumericResult(
                id: "doc__cmyk_profile_\(vendorID)__\(pName)",
                encoder: encodeDocumentColors(converted),
                kind: .structuredColor
            ))
        }
        return results
    }

    static func profileFact(for profile: ColorProfile) throws -> ProfileFactFixture {
        let resolved = try profile.resolved()
        return ProfileFactFixture(
            name: resolved.name,
            digest: resolved.digest,
            colorModel: resolved.colorModel.rawValue,
            deviceClass: resolved.deviceClass.rawValue,
            channelCount: resolved.channelCount,
            colorSpaceName: resolved.colorSpace.name as String?,
            byteCount: resolved.data.count
        )
    }

    /// The standard profiles' own bytes supplied as embedded profiles: equal digests, but the name, device
    /// class and CoreGraphics space follow the embedded rules.
    static func embeddedTwins() throws -> [(id: String, profile: ColorProfile)] {
        [("srgb-embedded", ColorProfile(name: "Embedded sRGB", iccData: try ColorProfile.sRGB.resolved().data)),
         ("generic-cmyk-embedded", ColorProfile(name: "Embedded Generic CMYK", iccData: try ColorProfile.genericCMYK.resolved().data))]
    }

    static func captureBadInputErrors() throws -> [String: BadInputErrorFixture] {
        let goodCMYK = try ColorProfile.genericCMYK.resolved().data
        let goodSRGB = try ColorProfile.sRGB.resolved().data

        // Synthetic 256-byte ICC-like buffer for macOS-independent header error cases
        func syntheticHeader(declaredSize: UInt32, deviceClass: String, colorModel: String, signature: String, totalBytes: Int) -> Data {
            var bytes = Data(repeating: 0, count: totalBytes)
            var sizeBE = declaredSize.bigEndian
            bytes.replaceSubrange(0..<4, with: withUnsafeBytes(of: &sizeBE) { Data($0) })
            bytes.replaceSubrange(12..<16, with: Array(deviceClass.utf8))
            bytes.replaceSubrange(16..<20, with: Array(colorModel.utf8))
            bytes.replaceSubrange(36..<40, with: Array(signature.utf8))
            return bytes
        }

        var deviceLink = goodCMYK
        deviceLink.replaceSubrange(deviceLink.startIndex + 12..<deviceLink.startIndex + 16, with: Array("link".utf8))

        let missingAcsp = syntheticHeader(declaredSize: 256, deviceClass: "prtr", colorModel: "CMYK", signature: "XXXX", totalBytes: 256)

        var junkWithValidHeader = syntheticHeader(declaredSize: 512, deviceClass: "prtr", colorModel: "CMYK", signature: "acsp", totalBytes: 512)
        for i in 128..<512 { junkWithValidHeader[i] = 0xFF }

        let cases: [(String, () throws -> ColorProfile)] = [
            ("empty", { try ColorProfile.validated(iccData: Data(), as: .cmyk) }),
            ("too_short_64", { try ColorProfile.validated(iccData: Data(repeating: 0x41, count: 64), as: .cmyk) }),
            ("missing_acsp", { try ColorProfile.validated(iccData: missingAcsp, as: .cmyk) }),
            ("wrong_declared_size_too_large", {
                let d = syntheticHeader(declaredSize: 512, deviceClass: "prtr", colorModel: "CMYK", signature: "acsp", totalBytes: 256)
                return try ColorProfile.validated(iccData: d, as: .cmyk)
            }),
            ("wrong_declared_size_too_small", {
                let d = syntheticHeader(declaredSize: 100, deviceClass: "prtr", colorModel: "CMYK", signature: "acsp", totalBytes: 256)
                return try ColorProfile.validated(iccData: d, as: .cmyk)
            }),
            ("wrong_color_model_rgb_as_cmyk", { try ColorProfile.validated(iccData: goodSRGB, as: .cmyk) }),
            ("wrong_color_model_cmyk_as_rgb", { try ColorProfile.validated(iccData: goodCMYK, as: .rgb) }),
            ("device_link_header", { try ColorProfile.validated(iccData: deviceLink, as: .cmyk) }),
            ("junk_bytes_raw", { try ColorProfile.validated(iccData: Data(repeating: 0x41, count: 4096), as: .cmyk) }),
            ("junk_bytes_with_valid_header", { try ColorProfile.validated(iccData: junkWithValidHeader, as: .cmyk) }),
        ]

        var out: [String: BadInputErrorFixture] = [:]
        for (id, body) in cases {
            do {
                _ = try body()
                Issue.record("Bad input \(id) unexpectedly succeeded")
            } catch let error as ColorEngineError {
                out[id] = BadInputErrorFixture(
                    errorCase: describeCase(error),
                    localizedDescription: error.localizedDescription
                )
            }
        }
        return out
    }

    private static func describeCase(_ error: ColorEngineError) -> String {
        switch error {
        case .invalidProfile: "invalidProfile"
        case .wrongColorModel(let expected, let found): "wrongColorModel(\(expected.rawValue),\(found.rawValue))"
        case .unreadableFile: "unreadableFile"
        case .unavailableStandardProfile: "unavailableStandardProfile"
        case .transformUnavailable: "transformUnavailable"
        case .conversionFailed: "conversionFailed"
        }
    }

    static func recordAll() throws -> ColorParityFixtureFile {
        var numericCases: [String: NumericCaseFixture] = [:]
        func store(_ results: [NumericResult]) {
            for r in results {
                precondition(r.encoder.samples.count <= 16)
                numericCases[r.id] = NumericCaseFixture(
                    sha256: r.encoder.sha256Hex,
                    count: r.encoder.valueCount,
                    kind: r.kind,
                    samples: r.encoder.samples
                )
            }
        }

        let derivedCMYK = try ColorFixtures.genericCMYKCopy()
        store(try runMatrix(cmykID: "generic-cmyk", cmykProfile: .genericCMYK))
        store(try runMatrix(cmykID: "generic-cmyk-copy", cmykProfile: derivedCMYK))

        let vendors = ColorParityEnvironment.discoverVendorProfilesForRecording()
        for v in vendors {
            store(try runMatrix(cmykID: v.spec.id, cmykProfile: v.profile))
        }

        store(try runInkHandling(tag: "srgb__generic-cmyk", settings: ColorSettings(mode: .cmyk, rgbProfile: .sRGB, cmykProfile: .genericCMYK)))
        store(try runInkHandling(tag: "display-p3__generic-cmyk", settings: ColorSettings(mode: .cmyk, rgbProfile: .displayP3, cmykProfile: .genericCMYK)))
        store(try runInkHandling(tag: "adobe-rgb__generic-cmyk", settings: ColorSettings(mode: .cmyk, rgbProfile: .adobeRGB, cmykProfile: .genericCMYK)))
        if let firstVendor = vendors.first {
            store(try runInkHandling(
                tag: "srgb__\(firstVendor.spec.id)",
                settings: ColorSettings(mode: .cmyk, rgbProfile: .sRGB, cmykProfile: firstVendor.profile)
            ))
        }

        store(try runCoreDocumentConversions())
        if let firstVendor = vendors.first {
            store(try runVendorDocumentConversions(vendorID: firstVendor.spec.id, vendorProfile: firstVendor.profile))
        }

        var profileFacts: [String: ProfileFactFixture] = [:]
        profileFacts["srgb"] = try profileFact(for: .sRGB)
        profileFacts["display-p3"] = try profileFact(for: .displayP3)
        profileFacts["adobe-rgb"] = try profileFact(for: .adobeRGB)
        profileFacts["generic-cmyk"] = try profileFact(for: .genericCMYK)
        profileFacts["generic-cmyk-copy"] = try profileFact(for: derivedCMYK)
        for v in vendors {
            profileFacts[v.spec.id] = try profileFact(for: v.profile)
        }
        for (id, twin) in try embeddedTwins() { profileFacts[id] = try profileFact(for: twin) }

        let badInputs = try captureBadInputErrors()

        return ColorParityFixtureFile(
            environment: ColorParityEnvironment.currentSnapshot,
            vendorProfiles: vendors.map(\.spec),
            numericCases: numericCases,
            profileFacts: profileFacts,
            badInputErrors: badInputs
        )
    }
}
