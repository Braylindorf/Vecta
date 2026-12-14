import CryptoKit
import Foundation
import VectaCore

// MARK: - Environment & Configuration

enum ColorReferenceReportConfig {
    static var outputDirectory: URL? {
        guard let raw = ProcessInfo.processInfo.environment["VECTA_COLOR_REPORT"],
              !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return URL(fileURLWithPath: raw, isDirectory: true)
    }

    static var comparePair: (before: URL, after: URL)? {
        guard let raw = ProcessInfo.processInfo.environment["VECTA_COLOR_REPORT_COMPARE"],
              !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let parts = raw.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
        return (
            before: URL(fileURLWithPath: String(parts[0])),
            after: URL(fileURLWithPath: String(parts[1]))
        )
    }

    static var hasCompareEnvVar: Bool {
        guard let raw = ProcessInfo.processInfo.environment["VECTA_COLOR_REPORT_COMPARE"] else { return false }
        return !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static var sampleJobID: String? {
        guard let raw = ProcessInfo.processInfo.environment["VECTA_COLOR_REPORT_SAMPLE"],
              !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return raw
    }

    static var packageRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // VectaCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
    }

    /// Resolves the reference directory from `VECTA_COLOR_REFERENCES`.
    static func resolveReferencesDirectory() -> (url: URL?, detail: String) {
        let fm = FileManager.default
        if let raw = ProcessInfo.processInfo.environment["VECTA_COLOR_REFERENCES"],
           !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            let url = URL(fileURLWithPath: raw, isDirectory: true)
            let indexURL = url.appendingPathComponent("index.json")
            if fm.fileExists(atPath: indexURL.path) {
                return (url, "VECTA_COLOR_REFERENCES=\(url.path)")
            }
            return (nil, "VECTA_COLOR_REFERENCES was set to \(url.path), but index.json was not found there.")
        }

        return (nil, "Set VECTA_COLOR_REFERENCES to a folder of reference tables with an index.json.")
    }

    /// Cheaply reads the Vecta git commit SHA from `.git` (handling worktrees) without launching a subprocess.
    static func readGitCommit() -> String? {
        let fm = FileManager.default
        let dotGit = packageRoot.appendingPathComponent(".git")
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: dotGit.path, isDirectory: &isDir) else { return nil }

        let gitDir: URL
        if isDir.boolValue {
            gitDir = dotGit
        } else if let text = try? String(contentsOf: dotGit, encoding: .utf8) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("gitdir:") else { return nil }
            let rawPath = trimmed.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
            gitDir = rawPath.hasPrefix("/")
                ? URL(fileURLWithPath: rawPath, isDirectory: true)
                : packageRoot.appendingPathComponent(rawPath, isDirectory: true).standardizedFileURL
        } else {
            return nil
        }

        guard let headText = try? String(contentsOf: gitDir.appendingPathComponent("HEAD"), encoding: .utf8) else {
            return nil
        }
        let head = headText.trimmingCharacters(in: .whitespacesAndNewlines)
        if isHexSHA(head) { return head }
        guard head.hasPrefix("ref:") else { return nil }
        let refName = head.dropFirst("ref:".count).trimmingCharacters(in: .whitespaces)

        let commonDir: URL
        if let commonText = try? String(contentsOf: gitDir.appendingPathComponent("commondir"), encoding: .utf8) {
            let rel = commonText.trimmingCharacters(in: .whitespacesAndNewlines)
            commonDir = rel.hasPrefix("/")
                ? URL(fileURLWithPath: rel, isDirectory: true)
                : gitDir.appendingPathComponent(rel, isDirectory: true).standardizedFileURL
        } else {
            commonDir = gitDir
        }

        for base in [gitDir, commonDir] {
            let refURL = base.appendingPathComponent(refName)
            if let refText = try? String(contentsOf: refURL, encoding: .utf8) {
                let sha = refText.trimmingCharacters(in: .whitespacesAndNewlines)
                if isHexSHA(sha) { return sha }
            }
        }
        if let packed = try? String(contentsOf: commonDir.appendingPathComponent("packed-refs"), encoding: .utf8) {
            for line in packed.split(separator: "\n") {
                if line.hasPrefix("#") || line.hasPrefix("^") { continue }
                let parts = line.split(separator: " ", maxSplits: 1)
                if parts.count == 2, parts[1] == refName {
                    let sha = String(parts[0])
                    if isHexSHA(sha) { return sha }
                }
            }
        }
        return nil
    }

    private static func isHexSHA(_ s: String) -> Bool {
        s.count == 40 && s.utf8.allSatisfy { b in
            (b >= 48 && b <= 57) || (b >= 97 && b <= 102) || (b >= 65 && b <= 70)
        }
    }
}

// MARK: - Reference Index & Verified Payload Loading

struct ReferenceIndex: Decodable, Sendable {
    struct PhotoshopInfo: Decodable, Sendable {
        let version: String?
        let engine: String?
    }

    struct ChartEntry: Decodable, Sendable {
        struct Section: Decodable, Sendable {
            let name: String
            let start: Int
            let count: Int
        }
        let id: String
        let model: String
        let bits: Int
        let patchCount: Int
        let sections: [Section]
        let file: String
        let sha256: String
    }

    struct ProfileEntry: Decodable, Sendable {
        let name: String
        let model: String
        let sha256: String
        let byteCount: Int
    }

    struct ConversionEntry: Decodable, Sendable {
        let id: String
        let group: Int
        let chart: String
        let bits: Int
        let source: String
        let sourceSHA256: String
        let destination: String
        let destinationSHA256: String
        let outputModel: String
        let intent: String
        let blackPointCompensation: Bool
        let dither: Bool
        let reproduced: Bool
        let file: String
        let sha256: String
    }

    struct SkippedEntry: Decodable, Sendable {
        let id: String
        let group: Int
        let source: String
        let destination: String?
        let intent: String?
        let blackPointCompensation: Bool?
        let reason: String
    }

    let format: Int
    let photoshop: PhotoshopInfo?
    let charts: [ChartEntry]
    let profiles: [ProfileEntry]
    let conversions: [ConversionEntry]
    let skipped: [SkippedEntry]?
}

enum ColorReferenceError: Error, CustomStringConvertible {
    case message(String)
    var description: String {
        switch self {
        case .message(let text): text
        }
    }
}

struct VerifiedReferenceLoader: Sendable {
    let rootURL: URL
    let index: ReferenceIndex
    let charts: [String: (entry: ReferenceIndex.ChartEntry, codes: [UInt16])]

    init(rootURL: URL) throws {
        self.rootURL = rootURL
        let indexURL = rootURL.appendingPathComponent("index.json")
        let data = try Data(contentsOf: indexURL)
        let decoded = try JSONDecoder().decode(ReferenceIndex.self, from: data)
        guard decoded.format == 1 else {
            throw ColorReferenceError.message("Unsupported reference index format \(decoded.format).")
        }
        self.index = decoded

        var loadedCharts: [String: (ReferenceIndex.ChartEntry, [UInt16])] = [:]
        for chart in decoded.charts {
            let channels = try Self.channelCount(for: chart.model)
            let codes = try Self.loadVerifiedU16(
                rootURL: rootURL,
                relativePath: chart.file,
                expectedSHA256: chart.sha256,
                expectedCount: chart.patchCount * channels,
                bits: chart.bits
            )
            loadedCharts[chart.id] = (chart, codes)
        }
        self.charts = loadedCharts
    }

    func loadConversionCodes(for entry: ReferenceIndex.ConversionEntry, patchCount: Int) throws -> [UInt16] {
        let channels = try Self.channelCount(for: entry.outputModel)
        return try Self.loadVerifiedU16(
            rootURL: rootURL,
            relativePath: entry.file,
            expectedSHA256: entry.sha256,
            expectedCount: patchCount * channels,
            bits: entry.bits
        )
    }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func channelCount(for model: String) throws -> Int {
        switch model {
        case "gray": 1
        case "rgb": 3
        case "cmyk": 4
        default: throw ColorReferenceError.message("Unknown reference color model \(model).")
        }
    }

    static func channelNames(for model: String) -> [String] {
        switch model {
        case "gray": ["G"]
        case "rgb": ["R", "G", "B"]
        case "cmyk": ["C", "M", "Y", "K"]
        default: []
        }
    }

    static func renderingIntent(for raw: String) throws -> RenderingIntent {
        switch raw {
        case "perceptual": .perceptual
        case "relative": .relativeColorimetric
        case "saturation": .saturation
        case "absolute": .absoluteColorimetric
        default: throw ColorReferenceError.message("Unknown reference rendering intent \(raw).")
        }
    }

    private static func loadVerifiedU16(
        rootURL: URL,
        relativePath: String,
        expectedSHA256: String,
        expectedCount: Int,
        bits: Int
    ) throws -> [UInt16] {
        let fileURL = rootURL.appendingPathComponent(relativePath)
        let data = try Data(contentsOf: fileURL)
        let actualSHA = sha256Hex(data)
        guard actualSHA == expectedSHA256 else {
            throw ColorReferenceError.message(
                "SHA-256 mismatch for \(relativePath): expected \(expectedSHA256), got \(actualSHA)."
            )
        }
        guard data.count.isMultiple(of: 2) else {
            throw ColorReferenceError.message("Payload \(relativePath) has odd byte count \(data.count).")
        }
        let codes: [UInt16] = data.withUnsafeBytes { raw in
            let count = raw.count / 2
            var out = [UInt16]()
            out.reserveCapacity(count)
            for i in 0..<count {
                let lo = UInt16(raw[i * 2])
                let hi = UInt16(raw[i * 2 + 1])
                out.append(lo | (hi << 8))
            }
            return out
        }
        guard codes.count == expectedCount else {
            throw ColorReferenceError.message(
                "Payload \(relativePath) code count mismatch: expected \(expectedCount), got \(codes.count)."
            )
        }
        if bits == 8 {
            guard codes.allSatisfy({ $0 <= 255 }) else {
                throw ColorReferenceError.message("8-bit payload \(relativePath) contains code > 255.")
            }
        } else if bits != 16 {
            throw ColorReferenceError.message("Unsupported bit depth \(bits) for \(relativePath).")
        }
        return codes
    }
}

// MARK: - Profile Registry (by exact SHA-256 digest)

struct ProfileRegistry: Sendable {
    let systemSRGBDigest: String?
    let systemDisplayP3Digest: String?
    let systemAdobeRGBDigest: String?
    let systemGenericCMYKDigest: String?

    let rgbByDigest: [String: ColorProfile]
    let cmykByDigest: [String: ColorProfile]
    let loadFailuresByDigest: [String: String]

    /// Discovers installed RGB and CMYK profiles on demand and indexes them by `resolved().digest`.
    static func discover() -> ProfileRegistry {
        var rgbByDigest: [String: ColorProfile] = [:]
        var cmykByDigest: [String: ColorProfile] = [:]
        var loadFailures: [String: String] = [:]

        let systemSRGB = try? ColorProfile.sRGB.resolved()
        let systemP3 = try? ColorProfile.displayP3.resolved()
        let systemAdobe = try? ColorProfile.adobeRGB.resolved()
        let systemGenericCMYK = try? ColorProfile.genericCMYK.resolved()

        if let r = systemSRGB { rgbByDigest[r.digest] = .sRGB }
        if let r = systemP3 { rgbByDigest[r.digest] = .displayP3 }
        if let r = systemAdobe { rgbByDigest[r.digest] = .adobeRGB }
        if let r = systemGenericCMYK { cmykByDigest[r.digest] = .genericCMYK }

        let installedRGB = InstalledProfile.all(.rgb).sorted {
            $0.url.path.utf8.lexicographicallyPrecedes($1.url.path.utf8)
        }
        for item in installedRGB {
            do {
                let loaded = try item.load()
                let resolved = try loaded.resolved(as: .rgb)
                if rgbByDigest[resolved.digest] == nil {
                    rgbByDigest[resolved.digest] = loaded
                }
            } catch {
                if let bytes = try? Data(contentsOf: item.url) {
                    let digest = VerifiedReferenceLoader.sha256Hex(bytes)
                    if loadFailures[digest] == nil {
                        loadFailures[digest] = "\(item.name): \(error)"
                    }
                }
            }
        }

        let installedCMYK = InstalledProfile.all(.cmyk).sorted {
            $0.url.path.utf8.lexicographicallyPrecedes($1.url.path.utf8)
        }
        for item in installedCMYK {
            do {
                let loaded = try item.load()
                let resolved = try loaded.resolved(as: .cmyk)
                if cmykByDigest[resolved.digest] == nil {
                    cmykByDigest[resolved.digest] = loaded
                }
            } catch {
                if let bytes = try? Data(contentsOf: item.url) {
                    let digest = VerifiedReferenceLoader.sha256Hex(bytes)
                    if loadFailures[digest] == nil {
                        loadFailures[digest] = "\(item.name): \(error)"
                    }
                }
            }
        }

        return ProfileRegistry(
            systemSRGBDigest: systemSRGB?.digest,
            systemDisplayP3Digest: systemP3?.digest,
            systemAdobeRGBDigest: systemAdobe?.digest,
            systemGenericCMYKDigest: systemGenericCMYK?.digest,
            rgbByDigest: rgbByDigest,
            cmykByDigest: cmykByDigest,
            loadFailuresByDigest: loadFailures
        )
    }

    func missingReason(name: String, digest: String) -> String {
        if let failure = loadFailuresByDigest[digest] {
            return "Profile \(name) (\(digest)) found on disk but failed Vecta validation: \(failure)"
        }
        if name == "Adobe RGB (1998)" {
            let sysInfo = systemAdobeRGBDigest.map {
                "Vecta's system Adobe RGB has digest \($0), which differs from Photoshop's recorded bytes"
            } ?? "Vecta's system Adobe RGB is unavailable"
            return "Profile not installed with exact digest: \(name) (\(digest)); \(sysInfo)"
        }
        return "Profile not installed with exact digest: \(name) (\(digest))"
    }
}

// MARK: - Report Schema (Deterministic JSON)

struct ColorReferenceReport: Codable, Sendable {
    let formatVersion: Int
    let macOSVersion: String
    let vectaGitCommit: String?
    let referenceFormat: Int
    let photoshopVersion: String?
    let photoshopEngine: String?
    let p99Definition: String
    let overall: AggregateMetrics
    let groups: [GroupSummary]
    let jobs: [JobReport]
    let skipped: [SkippedJobReport]
}

struct AggregateMetrics: Codable, Sendable {
    let evaluatedJobCount: Int
    let skippedJobCount: Int
    let totalChannelValues: Int
    let conversionPooledMeanPercent: Double
    let conversionUnweightedMeanPercent: Double
    let conversionMaxP99Percent: Double
    let conversionMaxPercent: Double
    let modelPooledMeanPercent: Double
    let modelUnweightedMeanPercent: Double
    let modelMaxP99Percent: Double
    let modelMaxPercent: Double
}

struct GroupSummary: Codable, Sendable {
    let group: Int
    let title: String
    let conversionAPI: String
    let modelAPI: String
    let metrics: AggregateMetrics
}

struct WorstPatchReport: Codable, Sendable {
    let patchIndex: Int
    let section: String
    let channelIndex: Int
    let channelName: String
    let errorPercent: Double
    let inputCodes: [UInt16]
    let vectaOutput: [Double]
    let recordedCodes: [UInt16]
    let recordedOutput: [Double]
}

struct PathMetrics: Codable, Sendable {
    let channelValueCount: Int
    let meanPercent: Double
    let p99Percent: Double
    let maxPercent: Double
    let worstPatch: WorstPatchReport
}

struct SpecialPatchReport: Codable, Sendable {
    let patchIndex: Int
    let inputCodes: [UInt16]
    let conversionOutput: [Double]
    let modelOutput: [Double]
    let recordedCodes: [UInt16]
    let recordedOutput: [Double]
}

struct JobReport: Codable, Sendable {
    let id: String
    let group: Int
    let chart: String
    let bits: Int
    let patchCount: Int
    let source: String
    let sourceSHA256: String
    let destination: String
    let destinationSHA256: String
    let inputModel: String
    let outputModel: String
    let intent: String
    let blackPointCompensation: Bool
    let conversionAPI: String
    let modelAPI: String
    let conversion: PathMetrics
    let model: PathMetrics
    let whitePatch: SpecialPatchReport?
    let blackPatch: SpecialPatchReport?
}

struct SkippedJobReport: Codable, Sendable {
    let id: String
    let group: Int
    let source: String
    let sourceSHA256: String
    let destination: String
    let destinationSHA256: String
    let intent: String
    let blackPointCompensation: Bool
    let bits: Int
    let category: String
    let reason: String
}

// MARK: - Evaluation Engine

enum ColorReferenceEvaluator {
    private static let groupMetadata: [Int: (title: String, conversionAPI: String, modelAPI: String)] = [
        1: ("G1: sRGB → Press CMYK (Separations)", "ColorEngine.separationConversion.convert([Float])", "ColorEngine.separations(_:)"),
        2: ("G2: Press CMYK → sRGB (Previews)", "ColorEngine.previewConversion.convert([Float])", "ColorEngine.previews(_:)"),
        3: ("G3: Press CMYK ↔ Press CMYK", "ColorConversion.make(...).convert([Float])", "Document.convertedToCMYKProfile(_:preserving:[])"),
        4: ("G4: Wide-Gamut RGB → Press CMYK (Separations)", "ColorEngine.separationConversion.convert([Float])", "ColorEngine.separations(_:)"),
        5: ("G5: sRGB ↔ RGB", "ColorConversion.make(...).convert([Float])", "Document.convertedToRGBProfile(_:)"),
        6: ("G6: sRGB ↔ Gray", "n/a", "n/a"),
        7: ("G7: sRGB ↔ HDR / Log", "n/a", "n/a"),
    ]

    static func run(referencesRoot: URL, sampleJobID: String? = nil) throws -> ColorReferenceReport {
        let loader = try VerifiedReferenceLoader(rootURL: referencesRoot)
        let registry = ProfileRegistry.discover()

        let sortedConversions = loader.index.conversions.sorted { lhs, rhs in
            if lhs.group != rhs.group { return lhs.group < rhs.group }
            return lhs.id.utf8.lexicographicallyPrecedes(rhs.id.utf8)
        }

        var jobReports: [JobReport] = []
        var skippedReports: [SkippedJobReport] = []

        for entry in sortedConversions {
            switch try evaluateEntry(entry, loader: loader, registry: registry, sampleJobID: sampleJobID) {
            case .evaluated(let report):
                jobReports.append(report)
            case .skipped(let skip):
                skippedReports.append(skip)
            }
        }

        let groupsInIndex = Set(sortedConversions.map(\.group)).sorted()
        var groupSummaries: [GroupSummary] = []
        for group in groupsInIndex {
            let groupJobs = jobReports.filter { $0.group == group }
            let groupSkipped = skippedReports.filter { $0.group == group }
            let meta = groupMetadata[group] ?? ("G\(group)", "n/a", "n/a")
            groupSummaries.append(GroupSummary(
                group: group,
                title: meta.title,
                conversionAPI: meta.conversionAPI,
                modelAPI: meta.modelAPI,
                metrics: aggregate(jobs: groupJobs, skippedCount: groupSkipped.count)
            ))
        }

        let overall = aggregate(jobs: jobReports, skippedCount: skippedReports.count)

        return ColorReferenceReport(
            formatVersion: 1,
            macOSVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            vectaGitCommit: ColorReferenceReportConfig.readGitCommit(),
            referenceFormat: loader.index.format,
            photoshopVersion: loader.index.photoshop?.version,
            photoshopEngine: loader.index.photoshop?.engine,
            p99Definition: "Nearest-rank 99th percentile across all evaluated channel values: sorted[min(N - 1, ceil(0.99 * N) - 1)]",
            overall: overall,
            groups: groupSummaries,
            jobs: jobReports,
            skipped: skippedReports
        )
    }

    private enum EntryOutcome {
        case evaluated(JobReport)
        case skipped(SkippedJobReport)
    }

    private static func skip(
        _ entry: ReferenceIndex.ConversionEntry,
        category: String,
        reason: String
    ) -> EntryOutcome {
        .skipped(SkippedJobReport(
            id: entry.id,
            group: entry.group,
            source: entry.source,
            sourceSHA256: entry.sourceSHA256,
            destination: entry.destination,
            destinationSHA256: entry.destinationSHA256,
            intent: entry.intent,
            blackPointCompensation: entry.blackPointCompensation,
            bits: entry.bits,
            category: category,
            reason: reason
        ))
    }

    private static func evaluateEntry(
        _ entry: ReferenceIndex.ConversionEntry,
        loader: VerifiedReferenceLoader,
        registry: ProfileRegistry,
        sampleJobID: String?
    ) throws -> EntryOutcome {
        // Groups 6 & 7 do not correspond to Vecta operations.
        if entry.group == 6 {
            return skip(entry, category: "not_applicable", reason: "Not applicable: Vecta does not perform RGB ↔ Gray ICC profile conversions.")
        }
        if entry.group == 7 {
            return skip(entry, category: "not_applicable", reason: "Not applicable: Vecta does not perform HDR/Log ICC profile conversions.")
        }

        // G2: Vecta previews are relative colorimetric unless document intent is absolute colorimetric.
        if entry.group == 2 && entry.intent != "relative" && entry.intent != "absolute" {
            return skip(
                entry,
                category: "not_applicable",
                reason: "Not applicable: Vecta previews use relative colorimetric (covering relative, perceptual, and saturation documents) or absolute colorimetric, never \(entry.intent)."
            )
        }

        guard let chart = loader.charts[entry.chart] else {
            throw ColorReferenceError.message("Missing chart \(entry.chart) referenced by \(entry.id).")
        }
        guard chart.entry.bits == entry.bits else {
            throw ColorReferenceError.message("Bit depth mismatch between chart \(chart.entry.id) and conversion \(entry.id).")
        }

        let intent = try VerifiedReferenceLoader.renderingIntent(for: entry.intent)
        let maxCode = Double(entry.bits == 8 ? 255 : 65535)
        let inputChannels = try VerifiedReferenceLoader.channelCount(for: chart.entry.model)
        let outputChannels = try VerifiedReferenceLoader.channelCount(for: entry.outputModel)
        let patchCount = chart.entry.patchCount

        switch entry.group {
        case 1:
            guard registry.systemSRGBDigest == entry.sourceSHA256 else {
                let actual = registry.systemSRGBDigest ?? "unavailable"
                return skip(
                    entry,
                    category: "missing_profile",
                    reason: "Vecta's system sRGB digest (\(actual)) does not match recorded \(entry.source) digest (\(entry.sourceSHA256))."
                )
            }
            guard let pressProfile = registry.cmykByDigest[entry.destinationSHA256] else {
                return skip(
                    entry,
                    category: "missing_profile",
                    reason: registry.missingReason(name: entry.destination, digest: entry.destinationSHA256)
                )
            }
            let referenceCodes = try loader.loadConversionCodes(for: entry, patchCount: patchCount)
            let settings = ColorSettings(
                mode: .cmyk,
                rgbProfile: .sRGB,
                cmykProfile: pressProfile,
                intent: intent,
                blackPointCompensation: entry.blackPointCompensation
            )
            let engine = try ColorEngine(settings: settings)
            let inputFloats = chart.codes.map { Float(Double($0) / maxCode) }
            let rawOutputs = try engine.separationConversion.convert(inputFloats).map(Double.init)
            let colors = makeRGBColors(codes: chart.codes, patchCount: patchCount, maxCode: maxCode)
            let modelOutputs = flattenInks(try engine.separations(colors))

            return .evaluated(try buildJobReport(
                entry: entry,
                chart: chart,
                inputChannels: inputChannels,
                outputChannels: outputChannels,
                maxCode: maxCode,
                conversionOutputs: rawOutputs,
                modelOutputs: modelOutputs,
                referenceCodes: referenceCodes,
                conversionAPI: groupMetadata[1]!.conversionAPI,
                modelAPI: groupMetadata[1]!.modelAPI,
                includeRGBWhiteBlack: true,
                printSample: sampleJobID == entry.id
            ))

        case 2:
            guard let pressProfile = registry.cmykByDigest[entry.sourceSHA256] else {
                return skip(
                    entry,
                    category: "missing_profile",
                    reason: registry.missingReason(name: entry.source, digest: entry.sourceSHA256)
                )
            }
            guard registry.systemSRGBDigest == entry.destinationSHA256 else {
                let actual = registry.systemSRGBDigest ?? "unavailable"
                return skip(
                    entry,
                    category: "missing_profile",
                    reason: "Vecta's system sRGB digest (\(actual)) does not match recorded \(entry.destination) digest (\(entry.destinationSHA256))."
                )
            }
            let referenceCodes = try loader.loadConversionCodes(for: entry, patchCount: patchCount)
            let settings = ColorSettings(
                mode: .cmyk,
                rgbProfile: .sRGB,
                cmykProfile: pressProfile,
                intent: intent,
                blackPointCompensation: entry.blackPointCompensation
            )
            let engine = try ColorEngine(settings: settings)
            let inputFloats = chart.codes.map { Float(Double($0) / maxCode) }
            let rawOutputs = try engine.previewConversion.convert(inputFloats).map(Double.init)
            let inks = makeCMYKInks(codes: chart.codes, patchCount: patchCount, maxCode: maxCode)
            let modelOutputs = flattenRGB(try engine.previews(inks))

            return .evaluated(try buildJobReport(
                entry: entry,
                chart: chart,
                inputChannels: inputChannels,
                outputChannels: outputChannels,
                maxCode: maxCode,
                conversionOutputs: rawOutputs,
                modelOutputs: modelOutputs,
                referenceCodes: referenceCodes,
                conversionAPI: groupMetadata[2]!.conversionAPI,
                modelAPI: groupMetadata[2]!.modelAPI,
                includeRGBWhiteBlack: false,
                printSample: sampleJobID == entry.id
            ))

        case 3:
            var missing: [String] = []
            if registry.cmykByDigest[entry.sourceSHA256] == nil {
                missing.append(registry.missingReason(name: entry.source, digest: entry.sourceSHA256))
            }
            if registry.cmykByDigest[entry.destinationSHA256] == nil && entry.destinationSHA256 != entry.sourceSHA256 {
                missing.append(registry.missingReason(name: entry.destination, digest: entry.destinationSHA256))
            }
            guard missing.isEmpty,
                  let sourceProfile = registry.cmykByDigest[entry.sourceSHA256],
                  let destProfile = registry.cmykByDigest[entry.destinationSHA256] else {
                return skip(entry, category: "missing_profile", reason: missing.joined(separator: "; "))
            }
            let referenceCodes = try loader.loadConversionCodes(for: entry, patchCount: patchCount)
            let srcResolved = try sourceProfile.resolved(as: .cmyk)
            let dstResolved = try destProfile.resolved(as: .cmyk)
            let conversion = try ColorConversion.make(
                from: srcResolved,
                to: dstResolved,
                intent: intent,
                blackPointCompensation: entry.blackPointCompensation
            )
            let inputFloats = chart.codes.map { Float(Double($0) / maxCode) }
            let rawOutputs = try conversion.convert(inputFloats).map(Double.init)

            // Model path: Document.convertedToCMYKProfile with no preservation.
            var doc = Document(size: CGSize(width: 10, height: 10))
            doc.colorSettings = ColorSettings(
                mode: .cmyk,
                rgbProfile: .sRGB,
                cmykProfile: sourceProfile,
                intent: intent,
                blackPointCompensation: entry.blackPointCompensation
            )
            let inks = makeCMYKInks(codes: chart.codes, patchCount: patchCount, maxCode: maxCode)
            doc.swatches = inks.enumerated().map { idx, ink in
                Swatch(name: "p\(idx)", paint: .solid(RGBAColor(inks: ink, preview: .black)))
            }
            let convertedDoc = try doc.convertedToCMYKProfile(
                destProfile,
                intent: intent,
                blackPointCompensation: entry.blackPointCompensation,
                preserving: []
            )
            let convertedInks: [InkComponents] = try convertedDoc.swatches.map { swatch in
                guard let inks = swatch.paint.solidColor?.inks else {
                    throw ColorReferenceError.message("Converted CMYK swatch missing inks in \(entry.id).")
                }
                return inks
            }
            let modelOutputs = flattenInks(convertedInks)

            return .evaluated(try buildJobReport(
                entry: entry,
                chart: chart,
                inputChannels: inputChannels,
                outputChannels: outputChannels,
                maxCode: maxCode,
                conversionOutputs: rawOutputs,
                modelOutputs: modelOutputs,
                referenceCodes: referenceCodes,
                conversionAPI: groupMetadata[3]!.conversionAPI,
                modelAPI: groupMetadata[3]!.modelAPI,
                includeRGBWhiteBlack: false,
                printSample: sampleJobID == entry.id
            ))

        case 4:
            var missing: [String] = []
            if registry.rgbByDigest[entry.sourceSHA256] == nil {
                missing.append(registry.missingReason(name: entry.source, digest: entry.sourceSHA256))
            }
            if registry.cmykByDigest[entry.destinationSHA256] == nil {
                missing.append(registry.missingReason(name: entry.destination, digest: entry.destinationSHA256))
            }
            guard missing.isEmpty,
                  let rgbProfile = registry.rgbByDigest[entry.sourceSHA256],
                  let pressProfile = registry.cmykByDigest[entry.destinationSHA256] else {
                return skip(entry, category: "missing_profile", reason: missing.joined(separator: "; "))
            }
            let referenceCodes = try loader.loadConversionCodes(for: entry, patchCount: patchCount)
            let settings = ColorSettings(
                mode: .cmyk,
                rgbProfile: rgbProfile,
                cmykProfile: pressProfile,
                intent: intent,
                blackPointCompensation: entry.blackPointCompensation
            )
            let engine = try ColorEngine(settings: settings)
            let inputFloats = chart.codes.map { Float(Double($0) / maxCode) }
            let rawOutputs = try engine.separationConversion.convert(inputFloats).map(Double.init)
            let colors = makeRGBColors(codes: chart.codes, patchCount: patchCount, maxCode: maxCode)
            let modelOutputs = flattenInks(try engine.separations(colors))

            return .evaluated(try buildJobReport(
                entry: entry,
                chart: chart,
                inputChannels: inputChannels,
                outputChannels: outputChannels,
                maxCode: maxCode,
                conversionOutputs: rawOutputs,
                modelOutputs: modelOutputs,
                referenceCodes: referenceCodes,
                conversionAPI: groupMetadata[4]!.conversionAPI,
                modelAPI: groupMetadata[4]!.modelAPI,
                includeRGBWhiteBlack: true,
                printSample: sampleJobID == entry.id
            ))

        case 5:
            var missing: [String] = []
            if registry.rgbByDigest[entry.sourceSHA256] == nil {
                missing.append(registry.missingReason(name: entry.source, digest: entry.sourceSHA256))
            }
            if registry.rgbByDigest[entry.destinationSHA256] == nil && entry.destinationSHA256 != entry.sourceSHA256 {
                missing.append(registry.missingReason(name: entry.destination, digest: entry.destinationSHA256))
            }
            guard missing.isEmpty,
                  let sourceProfile = registry.rgbByDigest[entry.sourceSHA256],
                  let destProfile = registry.rgbByDigest[entry.destinationSHA256] else {
                return skip(entry, category: "missing_profile", reason: missing.joined(separator: "; "))
            }
            let referenceCodes = try loader.loadConversionCodes(for: entry, patchCount: patchCount)
            let srcResolved = try sourceProfile.resolved(as: .rgb)
            let dstResolved = try destProfile.resolved(as: .rgb)
            let conversion = try ColorConversion.make(
                from: srcResolved,
                to: dstResolved,
                intent: intent,
                blackPointCompensation: entry.blackPointCompensation
            )
            let inputFloats = chart.codes.map { Float(Double($0) / maxCode) }
            let rawOutputs = try conversion.convert(inputFloats).map(Double.init)

            // Model path: Document.convertedToRGBProfile.
            var doc = Document(size: CGSize(width: 10, height: 10))
            doc.colorSettings = ColorSettings(
                mode: .rgb,
                rgbProfile: sourceProfile,
                cmykProfile: .genericCMYK,
                intent: intent,
                blackPointCompensation: entry.blackPointCompensation
            )
            let colors = makeRGBColors(codes: chart.codes, patchCount: patchCount, maxCode: maxCode)
            doc.swatches = colors.enumerated().map { idx, color in
                Swatch(name: "p\(idx)", paint: .solid(color))
            }
            let convertedDoc = try doc.convertedToRGBProfile(
                destProfile,
                intent: intent,
                blackPointCompensation: entry.blackPointCompensation
            )
            let convertedRGB: [RGBAColor] = try convertedDoc.swatches.map { swatch in
                guard let color = swatch.paint.solidColor else {
                    throw ColorReferenceError.message("Converted RGB swatch missing solid color in \(entry.id).")
                }
                return color
            }
            let modelOutputs = flattenRGB(convertedRGB)

            return .evaluated(try buildJobReport(
                entry: entry,
                chart: chart,
                inputChannels: inputChannels,
                outputChannels: outputChannels,
                maxCode: maxCode,
                conversionOutputs: rawOutputs,
                modelOutputs: modelOutputs,
                referenceCodes: referenceCodes,
                conversionAPI: groupMetadata[5]!.conversionAPI,
                modelAPI: groupMetadata[5]!.modelAPI,
                includeRGBWhiteBlack: false,
                printSample: sampleJobID == entry.id
            ))

        default:
            return skip(entry, category: "not_applicable", reason: "Not applicable: unknown group \(entry.group).")
        }
    }

    private static func makeRGBColors(codes: [UInt16], patchCount: Int, maxCode: Double) -> [RGBAColor] {
        var out: [RGBAColor] = []
        out.reserveCapacity(patchCount)
        for i in 0..<patchCount {
            let base = i * 3
            out.append(RGBAColor(
                r: Double(codes[base]) / maxCode,
                g: Double(codes[base + 1]) / maxCode,
                b: Double(codes[base + 2]) / maxCode
            ))
        }
        return out
    }

    private static func makeCMYKInks(codes: [UInt16], patchCount: Int, maxCode: Double) -> [InkComponents] {
        var out: [InkComponents] = []
        out.reserveCapacity(patchCount)
        for i in 0..<patchCount {
            let base = i * 4
            out.append(.cmyk(
                c: Double(codes[base]) / maxCode,
                m: Double(codes[base + 1]) / maxCode,
                y: Double(codes[base + 2]) / maxCode,
                k: Double(codes[base + 3]) / maxCode
            ))
        }
        return out
    }

    private static func flattenInks(_ inks: [InkComponents]) -> [Double] {
        var out: [Double] = []
        out.reserveCapacity(inks.count * 4)
        for ink in inks {
            let p = ink.process
            out.append(p.c); out.append(p.m); out.append(p.y); out.append(p.k)
        }
        return out
    }

    private static func flattenRGB(_ colors: [RGBAColor]) -> [Double] {
        var out: [Double] = []
        out.reserveCapacity(colors.count * 3)
        for c in colors {
            out.append(c.r); out.append(c.g); out.append(c.b)
        }
        return out
    }

    private static func buildJobReport(
        entry: ReferenceIndex.ConversionEntry,
        chart: (entry: ReferenceIndex.ChartEntry, codes: [UInt16]),
        inputChannels: Int,
        outputChannels: Int,
        maxCode: Double,
        conversionOutputs: [Double],
        modelOutputs: [Double],
        referenceCodes: [UInt16],
        conversionAPI: String,
        modelAPI: String,
        includeRGBWhiteBlack: Bool,
        printSample: Bool
    ) throws -> JobReport {
        guard conversionOutputs.count == referenceCodes.count, modelOutputs.count == referenceCodes.count else {
            throw ColorReferenceError.message(
                "Output count mismatch for \(entry.id): conversion=\(conversionOutputs.count), model=\(modelOutputs.count), expected=\(referenceCodes.count)."
            )
        }

        let convMetrics = measurePath(
            outputs: conversionOutputs,
            referenceCodes: referenceCodes,
            chart: chart,
            inputChannels: inputChannels,
            outputChannels: outputChannels,
            outputModel: entry.outputModel,
            maxCode: maxCode
        )
        let modelMetrics = measurePath(
            outputs: modelOutputs,
            referenceCodes: referenceCodes,
            chart: chart,
            inputChannels: inputChannels,
            outputChannels: outputChannels,
            outputModel: entry.outputModel,
            maxCode: maxCode
        )

        var whitePatch: SpecialPatchReport?
        var blackPatch: SpecialPatchReport?
        if includeRGBWhiteBlack && inputChannels == 3 {
            let maxCodeU16 = UInt16(maxCode)
            if let whiteIdx = findPatch(codes: chart.codes, channels: 3, target: [maxCodeU16, maxCodeU16, maxCodeU16]) {
                whitePatch = makeSpecialPatch(
                    index: whiteIdx,
                    chartCodes: chart.codes,
                    inputChannels: inputChannels,
                    outputChannels: outputChannels,
                    maxCode: maxCode,
                    conversionOutputs: conversionOutputs,
                    modelOutputs: modelOutputs,
                    referenceCodes: referenceCodes
                )
            }
            if let blackIdx = findPatch(codes: chart.codes, channels: 3, target: [0, 0, 0]) {
                blackPatch = makeSpecialPatch(
                    index: blackIdx,
                    chartCodes: chart.codes,
                    inputChannels: inputChannels,
                    outputChannels: outputChannels,
                    maxCode: maxCode,
                    conversionOutputs: conversionOutputs,
                    modelOutputs: modelOutputs,
                    referenceCodes: referenceCodes
                )
            }
        }

        if printSample {
            printSamplePatches(
                entry: entry,
                chart: chart,
                inputChannels: inputChannels,
                outputChannels: outputChannels,
                maxCode: maxCode,
                conversionOutputs: conversionOutputs,
                modelOutputs: modelOutputs,
                referenceCodes: referenceCodes,
                worstPatchIndex: modelMetrics.worstPatch.patchIndex
            )
        }

        return JobReport(
            id: entry.id,
            group: entry.group,
            chart: entry.chart,
            bits: entry.bits,
            patchCount: chart.entry.patchCount,
            source: entry.source,
            sourceSHA256: entry.sourceSHA256,
            destination: entry.destination,
            destinationSHA256: entry.destinationSHA256,
            inputModel: chart.entry.model,
            outputModel: entry.outputModel,
            intent: entry.intent,
            blackPointCompensation: entry.blackPointCompensation,
            conversionAPI: conversionAPI,
            modelAPI: modelAPI,
            conversion: convMetrics,
            model: modelMetrics,
            whitePatch: whitePatch,
            blackPatch: blackPatch
        )
    }

    private static func measurePath(
        outputs: [Double],
        referenceCodes: [UInt16],
        chart: (entry: ReferenceIndex.ChartEntry, codes: [UInt16]),
        inputChannels: Int,
        outputChannels: Int,
        outputModel: String,
        maxCode: Double
    ) -> PathMetrics {
        let count = referenceCodes.count
        var errors = [Double]()
        errors.reserveCapacity(count)
        var sumError = 0.0
        var maxError = -1.0
        var worstPatch = 0
        var worstChannel = 0

        for idx in 0..<count {
            let recordedFrac = Double(referenceCodes[idx]) / maxCode
            let errPct = abs(outputs[idx] - recordedFrac) * 100.0
            errors.append(errPct)
            sumError += errPct
            if errPct > maxError {
                maxError = errPct
                worstPatch = idx / outputChannels
                worstChannel = idx % outputChannels
            }
        }

        errors.sort()
        let p99Index = min(count - 1, max(0, Int(ceil(0.99 * Double(count))) - 1))
        let p99 = errors[p99Index]
        let mean = sumError / Double(count)

        let section = chart.entry.sections.first {
            worstPatch >= $0.start && worstPatch < $0.start + $0.count
        }?.name ?? "unknown"
        let channelNames = VerifiedReferenceLoader.channelNames(for: outputModel)
        let channelName = worstChannel < channelNames.count ? channelNames[worstChannel] : "ch\(worstChannel)"

        let inBase = worstPatch * inputChannels
        let outBase = worstPatch * outputChannels
        let inCodes = Array(chart.codes[inBase..<(inBase + inputChannels)])
        let vectaOut = Array(outputs[outBase..<(outBase + outputChannels)])
        let recCodes = Array(referenceCodes[outBase..<(outBase + outputChannels)])
        let recOut = recCodes.map { Double($0) / maxCode }

        return PathMetrics(
            channelValueCount: count,
            meanPercent: mean,
            p99Percent: p99,
            maxPercent: max(0.0, maxError),
            worstPatch: WorstPatchReport(
                patchIndex: worstPatch,
                section: section,
                channelIndex: worstChannel,
                channelName: channelName,
                errorPercent: max(0.0, maxError),
                inputCodes: inCodes,
                vectaOutput: vectaOut,
                recordedCodes: recCodes,
                recordedOutput: recOut
            )
        )
    }

    private static func findPatch(codes: [UInt16], channels: Int, target: [UInt16]) -> Int? {
        let patchCount = codes.count / channels
        for p in 0..<patchCount {
            let base = p * channels
            var match = true
            for c in 0..<channels {
                if codes[base + c] != target[c] {
                    match = false
                    break
                }
            }
            if match { return p }
        }
        return nil
    }

    private static func makeSpecialPatch(
        index: Int,
        chartCodes: [UInt16],
        inputChannels: Int,
        outputChannels: Int,
        maxCode: Double,
        conversionOutputs: [Double],
        modelOutputs: [Double],
        referenceCodes: [UInt16]
    ) -> SpecialPatchReport {
        let inBase = index * inputChannels
        let outBase = index * outputChannels
        let recCodes = Array(referenceCodes[outBase..<(outBase + outputChannels)])
        return SpecialPatchReport(
            patchIndex: index,
            inputCodes: Array(chartCodes[inBase..<(inBase + inputChannels)]),
            conversionOutput: Array(conversionOutputs[outBase..<(outBase + outputChannels)]),
            modelOutput: Array(modelOutputs[outBase..<(outBase + outputChannels)]),
            recordedCodes: recCodes,
            recordedOutput: recCodes.map { Double($0) / maxCode }
        )
    }

    private static func aggregate(jobs: [JobReport], skippedCount: Int) -> AggregateMetrics {
        guard !jobs.isEmpty else {
            return AggregateMetrics(
                evaluatedJobCount: 0,
                skippedJobCount: skippedCount,
                totalChannelValues: 0,
                conversionPooledMeanPercent: 0,
                conversionUnweightedMeanPercent: 0,
                conversionMaxP99Percent: 0,
                conversionMaxPercent: 0,
                modelPooledMeanPercent: 0,
                modelUnweightedMeanPercent: 0,
                modelMaxP99Percent: 0,
                modelMaxPercent: 0
            )
        }
        var totalChannels = 0
        var convWeightedSum = 0.0
        var convMeanSum = 0.0
        var convMaxP99 = 0.0
        var convMax = 0.0
        var modelWeightedSum = 0.0
        var modelMeanSum = 0.0
        var modelMaxP99 = 0.0
        var modelMax = 0.0

        for job in jobs {
            let n = job.conversion.channelValueCount
            totalChannels += n
            convWeightedSum += job.conversion.meanPercent * Double(n)
            convMeanSum += job.conversion.meanPercent
            convMaxP99 = max(convMaxP99, job.conversion.p99Percent)
            convMax = max(convMax, job.conversion.maxPercent)

            modelWeightedSum += job.model.meanPercent * Double(n)
            modelMeanSum += job.model.meanPercent
            modelMaxP99 = max(modelMaxP99, job.model.p99Percent)
            modelMax = max(modelMax, job.model.maxPercent)
        }
        let jobCount = Double(jobs.count)
        let denom = Double(max(1, totalChannels))
        return AggregateMetrics(
            evaluatedJobCount: jobs.count,
            skippedJobCount: skippedCount,
            totalChannelValues: totalChannels,
            conversionPooledMeanPercent: convWeightedSum / denom,
            conversionUnweightedMeanPercent: convMeanSum / jobCount,
            conversionMaxP99Percent: convMaxP99,
            conversionMaxPercent: convMax,
            modelPooledMeanPercent: modelWeightedSum / denom,
            modelUnweightedMeanPercent: modelMeanSum / jobCount,
            modelMaxP99Percent: modelMaxP99,
            modelMaxPercent: modelMax
        )
    }

    private static func printSamplePatches(
        entry: ReferenceIndex.ConversionEntry,
        chart: (entry: ReferenceIndex.ChartEntry, codes: [UInt16]),
        inputChannels: Int,
        outputChannels: Int,
        maxCode: Double,
        conversionOutputs: [Double],
        modelOutputs: [Double],
        referenceCodes: [UInt16],
        worstPatchIndex: Int
    ) {
        let patchCount = chart.entry.patchCount
        var indices = [0, patchCount / 4, patchCount / 2, min(728, patchCount - 1), worstPatchIndex]
        // Ensure 5 distinct valid indices
        var unique: [Int] = []
        for i in indices where i >= 0 && i < patchCount && !unique.contains(i) {
            unique.append(i)
        }
        var candidate = 1
        while unique.count < 5 && candidate < patchCount {
            if !unique.contains(candidate) { unique.append(candidate) }
            candidate += 1
        }
        indices = unique

        print("=== Hand cross-check sample for \(entry.id) (\(entry.bits)-bit, maxCode=\(Int(maxCode))) ===")
        for p in indices {
            let inBase = p * inputChannels
            let outBase = p * outputChannels
            let inCodes = Array(chart.codes[inBase..<(inBase + inputChannels)])
            let inFracs = inCodes.map { Double($0) / maxCode }
            let convOut = Array(conversionOutputs[outBase..<(outBase + outputChannels)])
            let modelOut = Array(modelOutputs[outBase..<(outBase + outputChannels)])
            let recCodes = Array(referenceCodes[outBase..<(outBase + outputChannels)])
            let recFracs = recCodes.map { Double($0) / maxCode }
            let convErrs = zip(convOut, recFracs).map { abs($0 - $1) * 100.0 }
            let modelErrs = zip(modelOut, recFracs).map { abs($0 - $1) * 100.0 }
            let section = chart.entry.sections.first { p >= $0.start && p < $0.start + $0.count }?.name ?? "unknown"
            print("Patch \(p) [\(section)]:")
            print("  input codes:    \(inCodes)  (frac: \(formatTuple(inFracs)))")
            print("  conv output:    \(formatTuple(convOut))  (err%: \(formatTuple(convErrs)))")
            print("  model output:   \(formatTuple(modelOut))  (err%: \(formatTuple(modelErrs)))")
            print("  recorded codes: \(recCodes)  (frac: \(formatTuple(recFracs)))")
        }
    }

    static func formatTuple(_ values: [Double], decimals: Int = 5) -> String {
        "[" + values.map { String(format: "%.\(decimals)f", $0) }.joined(separator: ", ") + "]"
    }
}

// MARK: - Deterministic JSON & Markdown Writers

enum ColorReferenceReportWriter {
    static func writeReport(_ report: ColorReferenceReport, to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var jsonData = try encoder.encode(report)
        jsonData.append(0x0A)
        try jsonData.write(to: directory.appendingPathComponent("report.json"), options: .atomic)

        let markdown = renderMarkdown(report)
        try Data(markdown.utf8).write(to: directory.appendingPathComponent("report.md"), options: .atomic)
    }

    static func writeComparison(beforeURL: URL, afterURL: URL, to directory: URL) throws {
        let decoder = JSONDecoder()
        let before = try decoder.decode(ColorReferenceReport.self, from: Data(contentsOf: beforeURL))
        let after = try decoder.decode(ColorReferenceReport.self, from: Data(contentsOf: afterURL))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let markdown = renderComparisonMarkdown(before: before, after: after)
        try Data(markdown.utf8).write(to: directory.appendingPathComponent("comparison.md"), options: .atomic)
    }

    static func renderMarkdown(_ report: ColorReferenceReport) -> String {
        var lines: [String] = []
        lines.append("# Vecta Colour Reference Report")
        lines.append("")
        lines.append("- **macOS**: \(report.macOSVersion)")
        lines.append("- **Vecta git commit**: \(report.vectaGitCommit ?? "unavailable")")
        lines.append("- **Reference index format**: \(report.referenceFormat)")
        if let psVersion = report.photoshopVersion {
            let engine = report.photoshopEngine ?? "unknown"
            lines.append("- **Reference source**: Adobe Photoshop \(psVersion) (\(engine))")
        }
        lines.append("- **Error convention**: `|Vecta output fraction − recorded code / maxCode| × 100` (% of full scale, `maxCode = 255` at 8-bit, `65535` at 16-bit)")
        lines.append("- **99th percentile**: \(report.p99Definition)")
        lines.append("")

        // Totals table
        lines.append("## Totals")
        lines.append("")
        lines.append("| Scope | Evaluated | Skipped | Channel Values | Conv Mean % (Pooled) | Conv Max p99 % | Conv Max % | Model Mean % (Pooled) | Model Max p99 % | Model Max % |")
        lines.append("| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |")
        for g in report.groups {
            let m = g.metrics
            if m.evaluatedJobCount == 0 {
                lines.append("| \(mdEscape(g.title)) | 0 | \(m.skippedJobCount) | 0 | — | — | — | — | — | — |")
            } else {
                lines.append(
                    "| \(mdEscape(g.title)) | \(m.evaluatedJobCount) | \(m.skippedJobCount) | \(m.totalChannelValues) | "
                        + "\(fmt4(m.conversionPooledMeanPercent)) | \(fmt4(m.conversionMaxP99Percent)) | \(fmt4(m.conversionMaxPercent)) | "
                        + "\(fmt4(m.modelPooledMeanPercent)) | \(fmt4(m.modelMaxP99Percent)) | \(fmt4(m.modelMaxPercent)) |"
                )
            }
        }
        let ov = report.overall
        if ov.evaluatedJobCount == 0 {
            lines.append("| **Overall** | 0 | \(ov.skippedJobCount) | 0 | — | — | — | — | — | — |")
        } else {
            lines.append(
                "| **Overall** | **\(ov.evaluatedJobCount)** | **\(ov.skippedJobCount)** | **\(ov.totalChannelValues)** | "
                    + "**\(fmt4(ov.conversionPooledMeanPercent))** | **\(fmt4(ov.conversionMaxP99Percent))** | **\(fmt4(ov.conversionMaxPercent))** | "
                    + "**\(fmt4(ov.modelPooledMeanPercent))** | **\(fmt4(ov.modelMaxP99Percent))** | **\(fmt4(ov.modelMaxPercent))** |"
            )
        }
        lines.append("")

        // Per-group tables
        for groupSummary in report.groups {
            let groupJobs = report.jobs.filter { $0.group == groupSummary.group }
            lines.append("## \(groupSummary.title)")
            lines.append("")
            if groupJobs.isEmpty {
                lines.append("No jobs evaluated in this group (\(groupSummary.metrics.skippedJobCount) skipped; see Skipped Jobs below).")
                lines.append("")
                continue
            }
            lines.append("- **Conversion path**: `\(groupSummary.conversionAPI)`")
            lines.append("- **Model path**: `\(groupSummary.modelAPI)`")
            lines.append("")

            let hasWhiteBlack = groupSummary.group == 1 || groupSummary.group == 4
            if hasWhiteBlack {
                lines.append(
                    "| Source | Destination | Intent | BPC | Bits | Patches | Conv Mean / p99 / Max (%) | Model Mean / p99 / Max (%) | Worst Patch (Model) | Exact White (Conv / Model / Ref) | Exact Black (Conv / Model / Ref) |"
                )
                lines.append("| --- | --- | --- | --- | ---: | ---: | ---: | ---: | --- | --- | --- |")
            } else {
                lines.append(
                    "| Source | Destination | Intent | BPC | Bits | Patches | Conv Mean / p99 / Max (%) | Model Mean / p99 / Max (%) | Worst Patch (Model) |"
                )
                lines.append("| --- | --- | --- | --- | ---: | ---: | ---: | ---: | --- |")
            }

            for job in groupJobs {
                let bpc = job.blackPointCompensation ? "on" : "off"
                let convTriple = "\(fmt4(job.conversion.meanPercent)) / \(fmt4(job.conversion.p99Percent)) / \(fmt4(job.conversion.maxPercent))"
                let modelTriple = "\(fmt4(job.model.meanPercent)) / \(fmt4(job.model.p99Percent)) / \(fmt4(job.model.maxPercent))"
                let worst = formatWorstPatch(job.model.worstPatch, convWorst: job.conversion.worstPatch)
                if hasWhiteBlack {
                    let whiteCol = job.whitePatch.map(formatSpecialPatch) ?? "—"
                    let blackCol = job.blackPatch.map(formatSpecialPatch) ?? "—"
                    lines.append(
                        "| \(mdEscape(job.source)) | \(mdEscape(job.destination)) | \(job.intent) | \(bpc) | \(job.bits) | \(job.patchCount) | "
                            + "\(convTriple) | \(modelTriple) | \(worst) | \(whiteCol) | \(blackCol) |"
                    )
                } else {
                    lines.append(
                        "| \(mdEscape(job.source)) | \(mdEscape(job.destination)) | \(job.intent) | \(bpc) | \(job.bits) | \(job.patchCount) | "
                            + "\(convTriple) | \(modelTriple) | \(worst) |"
                    )
                }
            }
            lines.append("")
        }

        // Skipped jobs
        lines.append("## Skipped Jobs")
        lines.append("")
        if report.skipped.isEmpty {
            lines.append("None.")
        } else {
            lines.append("| Group | Job ID | Source | Destination | Intent | BPC | Bits | Reason |")
            lines.append("| ---: | --- | --- | --- | --- | --- | ---: | --- |")
            for item in report.skipped {
                let bpc = item.blackPointCompensation ? "on" : "off"
                lines.append(
                    "| G\(item.group) | `\(item.id)` | \(mdEscape(item.source)) | \(mdEscape(item.destination)) | "
                        + "\(item.intent) | \(bpc) | \(item.bits) | \(mdEscape(item.reason)) |"
                )
            }
        }
        lines.append("")
        return lines.joined(separator: "\n")
    }

    static func renderComparisonMarkdown(before: ColorReferenceReport, after: ColorReferenceReport) -> String {
        var lines: [String] = []
        lines.append("# Vecta Colour Reference Comparison")
        lines.append("")
        lines.append("- **Before**: commit `\(before.vectaGitCommit ?? "unavailable")`, macOS \(before.macOSVersion), \(before.overall.evaluatedJobCount) evaluated / \(before.overall.skippedJobCount) skipped")
        lines.append("- **After**: commit `\(after.vectaGitCommit ?? "unavailable")`, macOS \(after.macOSVersion), \(after.overall.evaluatedJobCount) evaluated / \(after.overall.skippedJobCount) skipped")
        lines.append("- **Sign convention**: `Δ = after − before` in percentage points of full scale (positive = worsening, negative = improvement).")
        lines.append("")

        let beforeByID = Dictionary(uniqueKeysWithValues: before.jobs.map { ($0.id, $0) })
        let afterByID = Dictionary(uniqueKeysWithValues: after.jobs.map { ($0.id, $0) })
        let commonIDs = Set(beforeByID.keys).intersection(afterByID.keys)
        let onlyBefore = Set(beforeByID.keys).subtracting(afterByID.keys).sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        let onlyAfter = Set(afterByID.keys).subtracting(beforeByID.keys).sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }

        struct JobDelta {
            let before: JobReport
            let after: JobReport
            var modelMeanDelta: Double { after.model.meanPercent - before.model.meanPercent }
            var modelMaxDelta: Double { after.model.maxPercent - before.model.maxPercent }
            var convMeanDelta: Double { after.conversion.meanPercent - before.conversion.meanPercent }
            var convMaxDelta: Double { after.conversion.maxPercent - before.conversion.maxPercent }
        }

        let matched: [JobDelta] = commonIDs.compactMap { id in
            guard let b = beforeByID[id], let a = afterByID[id] else { return nil }
            return JobDelta(before: b, after: a)
        }.sorted { lhs, rhs in
            if lhs.modelMeanDelta != rhs.modelMeanDelta { return lhs.modelMeanDelta > rhs.modelMeanDelta }
            if lhs.modelMaxDelta != rhs.modelMaxDelta { return lhs.modelMaxDelta > rhs.modelMaxDelta }
            return lhs.before.id.utf8.lexicographicallyPrecedes(rhs.before.id.utf8)
        }

        // Totals comparison (over matched jobs, per group and overall)
        lines.append("## Totals (Matched Jobs)")
        lines.append("")
        lines.append(
            "| Scope | Jobs | Model Mean Before → After (Δ) | Model Max Before → After (Δ) | Conv Mean Before → After (Δ) | Conv Max Before → After (Δ) |"
        )
        lines.append("| --- | ---: | ---: | ---: | ---: | ---: |")

        let allGroups = Set(matched.map(\.before.group)).sorted()
        for group in allGroups {
            let groupMatches = matched.filter { $0.before.group == group }
            let bAgg = aggregateOnly(groupMatches.map(\.before))
            let aAgg = aggregateOnly(groupMatches.map(\.after))
            let title = after.groups.first(where: { $0.group == group })?.title
                ?? before.groups.first(where: { $0.group == group })?.title
                ?? "G\(group)"
            lines.append(
                "| \(mdEscape(title)) | \(groupMatches.count) | "
                    + "\(fmt4(bAgg.modelPooledMeanPercent)) → \(fmt4(aAgg.modelPooledMeanPercent)) (\(fmtSigned4(aAgg.modelPooledMeanPercent - bAgg.modelPooledMeanPercent))) | "
                    + "\(fmt4(bAgg.modelMaxPercent)) → \(fmt4(aAgg.modelMaxPercent)) (\(fmtSigned4(aAgg.modelMaxPercent - bAgg.modelMaxPercent))) | "
                    + "\(fmt4(bAgg.conversionPooledMeanPercent)) → \(fmt4(aAgg.conversionPooledMeanPercent)) (\(fmtSigned4(aAgg.conversionPooledMeanPercent - bAgg.conversionPooledMeanPercent))) | "
                    + "\(fmt4(bAgg.conversionMaxPercent)) → \(fmt4(aAgg.conversionMaxPercent)) (\(fmtSigned4(aAgg.conversionMaxPercent - bAgg.conversionMaxPercent))) |"
            )
        }
        let bOverall = aggregateOnly(matched.map(\.before))
        let aOverall = aggregateOnly(matched.map(\.after))
        lines.append(
            "| **Overall** | **\(matched.count)** | "
                + "**\(fmt4(bOverall.modelPooledMeanPercent)) → \(fmt4(aOverall.modelPooledMeanPercent)) (\(fmtSigned4(aOverall.modelPooledMeanPercent - bOverall.modelPooledMeanPercent)))** | "
                + "**\(fmt4(bOverall.modelMaxPercent)) → \(fmt4(aOverall.modelMaxPercent)) (\(fmtSigned4(aOverall.modelMaxPercent - bOverall.modelMaxPercent)))** | "
                + "**\(fmt4(bOverall.conversionPooledMeanPercent)) → \(fmt4(aOverall.conversionPooledMeanPercent)) (\(fmtSigned4(aOverall.conversionPooledMeanPercent - bOverall.conversionPooledMeanPercent)))** | "
                + "**\(fmt4(bOverall.conversionMaxPercent)) → \(fmt4(aOverall.conversionMaxPercent)) (\(fmtSigned4(aOverall.conversionMaxPercent - bOverall.conversionMaxPercent)))** |"
        )
        lines.append("")

        // Per-job table sorted by largest worsening first
        lines.append("## Per-Job Comparison (Sorted by Largest Worsening First)")
        lines.append("")
        lines.append("Sorted descending by Model Δ Mean, then Model Δ Max, then Job ID.")
        lines.append("")
        if matched.isEmpty {
            lines.append("No matching evaluated jobs between before and after reports.")
        } else {
            lines.append(
                "| Group | Job ID | Model Mean Before / After / Δ (%) | Model Max Before / After / Δ (%) | Conv Mean Before / After / Δ (%) | Conv Max Before / After / Δ (%) |"
            )
            lines.append("| ---: | --- | ---: | ---: | ---: | ---: |")
            for item in matched {
                let b = item.before, a = item.after
                lines.append(
                    "| G\(b.group) | `\(b.id)` | "
                        + "\(fmt4(b.model.meanPercent)) / \(fmt4(a.model.meanPercent)) / \(fmtSigned4(item.modelMeanDelta)) | "
                        + "\(fmt4(b.model.maxPercent)) / \(fmt4(a.model.maxPercent)) / \(fmtSigned4(item.modelMaxDelta)) | "
                        + "\(fmt4(b.conversion.meanPercent)) / \(fmt4(a.conversion.meanPercent)) / \(fmtSigned4(item.convMeanDelta)) | "
                        + "\(fmt4(b.conversion.maxPercent)) / \(fmt4(a.conversion.maxPercent)) / \(fmtSigned4(item.convMaxDelta)) |"
                )
            }
        }
        lines.append("")

        if !onlyBefore.isEmpty || !onlyAfter.isEmpty {
            lines.append("## Unmatched Jobs")
            lines.append("")
            if !onlyBefore.isEmpty {
                lines.append("- **Present only in before** (\(onlyBefore.count)): " + onlyBefore.map { "`\($0)`" }.joined(separator: ", "))
            }
            if !onlyAfter.isEmpty {
                lines.append("- **Present only in after** (\(onlyAfter.count)): " + onlyAfter.map { "`\($0)`" }.joined(separator: ", "))
            }
            lines.append("")
        }

        return lines.joined(separator: "\n")
    }

    private static func aggregateOnly(_ jobs: [JobReport]) -> AggregateMetrics {
        guard !jobs.isEmpty else {
            return AggregateMetrics(
                evaluatedJobCount: 0, skippedJobCount: 0, totalChannelValues: 0,
                conversionPooledMeanPercent: 0, conversionUnweightedMeanPercent: 0, conversionMaxP99Percent: 0, conversionMaxPercent: 0,
                modelPooledMeanPercent: 0, modelUnweightedMeanPercent: 0, modelMaxP99Percent: 0, modelMaxPercent: 0
            )
        }
        var totalChannels = 0
        var convWeightedSum = 0.0, convMeanSum = 0.0, convMaxP99 = 0.0, convMax = 0.0
        var modelWeightedSum = 0.0, modelMeanSum = 0.0, modelMaxP99 = 0.0, modelMax = 0.0
        for job in jobs {
            let n = job.conversion.channelValueCount
            totalChannels += n
            convWeightedSum += job.conversion.meanPercent * Double(n)
            convMeanSum += job.conversion.meanPercent
            convMaxP99 = max(convMaxP99, job.conversion.p99Percent)
            convMax = max(convMax, job.conversion.maxPercent)
            modelWeightedSum += job.model.meanPercent * Double(n)
            modelMeanSum += job.model.meanPercent
            modelMaxP99 = max(modelMaxP99, job.model.p99Percent)
            modelMax = max(modelMax, job.model.maxPercent)
        }
        let denom = Double(max(1, totalChannels))
        let count = Double(jobs.count)
        return AggregateMetrics(
            evaluatedJobCount: jobs.count,
            skippedJobCount: 0,
            totalChannelValues: totalChannels,
            conversionPooledMeanPercent: convWeightedSum / denom,
            conversionUnweightedMeanPercent: convMeanSum / count,
            conversionMaxP99Percent: convMaxP99,
            conversionMaxPercent: convMax,
            modelPooledMeanPercent: modelWeightedSum / denom,
            modelUnweightedMeanPercent: modelMeanSum / count,
            modelMaxP99Percent: modelMaxP99,
            modelMaxPercent: modelMax
        )
    }

    private static func formatWorstPatch(_ modelWorst: WorstPatchReport, convWorst: WorstPatchReport) -> String {
        let base = "p\(modelWorst.patchIndex) (\(modelWorst.section), \(modelWorst.channelName)) "
            + "in=\(formatCodes(modelWorst.inputCodes)) "
            + "out=\(formatPctTuple(modelWorst.vectaOutput)) "
            + "ref=\(formatPctTuple(modelWorst.recordedOutput))"
        if convWorst.patchIndex != modelWorst.patchIndex || abs(convWorst.errorPercent - modelWorst.errorPercent) >= 0.0005 {
            return base + "; conv: p\(convWorst.patchIndex) (\(convWorst.section), \(convWorst.channelName)) "
                + "in=\(formatCodes(convWorst.inputCodes)) "
                + "out=\(formatPctTuple(convWorst.vectaOutput)) ref=\(formatPctTuple(convWorst.recordedOutput))"
        }
        return base
    }

    private static func formatSpecialPatch(_ patch: SpecialPatchReport) -> String {
        "\(formatPctTuple(patch.conversionOutput)) / \(formatPctTuple(patch.modelOutput)) / \(formatPctTuple(patch.recordedOutput))"
    }

    private static func formatCodes(_ codes: [UInt16]) -> String {
        "[" + codes.map(String.init).joined(separator: ",") + "]"
    }

    private static func formatPctTuple(_ fractions: [Double]) -> String {
        "[" + fractions.map { String(format: "%.2f", $0 * 100.0) }.joined(separator: ",") + "]%"
    }

    private static func fmt4(_ value: Double) -> String {
        String(format: "%.4f", value)
    }

    private static func fmtSigned4(_ value: Double) -> String {
        let rounded = (value * 10000.0).rounded() / 10000.0
        if rounded == 0 { return "0.0000" }
        return String(format: "%+.4f", rounded)
    }

    private static func mdEscape(_ text: String) -> String {
        text.replacingOccurrences(of: "|", with: "\\|")
            .replacingOccurrences(of: "\n", with: " ")
    }
}
