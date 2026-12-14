// File ▸ New's template gallery: the built-in catalog by category and the user's saved templates (kept in
// ShellDefaults as JSON, app-wide). Every template carries the unit it's usually quoted in (US Letter in inches,
// A4 in millimeters, screens in pixels) so the dialog shows it that way.
import Foundation
import Observation
import VectaCore

extension MeasurementUnit {
    /// Human-readable unit name for menus ("Pixels", "Inches", "Millimeters"…).
    var displayName: String {
        switch self {
        case .points: "Points"
        case .pixels: "Pixels"
        case .inches: "Inches"
        case .millimeters: "Millimeters"
        case .centimeters: "Centimeters"
        case .picas: "Picas"
        }
    }

    /// Display precision for a value in this unit: pixels are whole; inches and picas keep 3 decimals so
    /// fractions like 6.875 in or 0.125 in survive the round trip; metric and points keep 2.
    var fieldPrecision: Int {
        switch self {
        case .pixels: 0
        case .inches, .picas: 3
        case .millimeters, .centimeters, .points: 2
        }
    }

    /// Formats a point measurement in this unit with trailing zeros trimmed.
    func formatPoints(_ points: Double) -> String {
        let value = points / pointsPerUnit
        let precision = fieldPrecision
        if precision <= 0 { return String(Int(value.rounded())) }
        var text = String(format: "%.\(precision)f", value)
        while text.contains("."), text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        if text == "-0" { text = "0" }
        return text
    }

    /// The standard order shown in the New Document Units menu.
    static let documentOrder: [MeasurementUnit] = [.pixels, .points, .inches, .millimeters, .centimeters, .picas]
}

/// A document setup: a built-in preset or one the user saved.
///
/// Dimensions (`width`, `height`, `artboardSpacing`) are stored in document points so physical sizes such as
/// 210 × 297 mm or 8.5 × 11 in round-trip accurately without rounding drift.
struct DocumentTemplate: Hashable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    /// Artboard width in document points.
    var width: Double
    /// Artboard height in document points.
    var height: Double
    /// The unit the size is shown in when the template is picked.
    var units: MeasurementUnit = .pixels
    var artboardCount: Int = 1
    var artboardLayout: NewDocumentSettings.BoardLayout = .row
    /// Gap between artboards, in document points.
    var artboardSpacing: Double = 40
    var colorSettings: ColorSettings = ColorSettings()
    var created = Date()

    var isPortrait: Bool { height > width }

    /// The size in the template's own unit: "8.5 × 11 in", "210 × 297 mm", "1920 × 1080 px".
    var sizeSummary: String {
        "\(units.formatPoints(width)) × \(units.formatPoints(height)) \(units.abbreviation)"
    }

    /// The size in document points: "612 × 792 pt".
    var pointSummary: String {
        "\(MeasurementUnit.points.formatPoints(width)) × \(MeasurementUnit.points.formatPoints(height)) pt"
    }

    var colorModeLabel: String {
        colorSettings.mode == .cmyk ? "CMYK" : "RGB"
    }

    /// Secondary caption line under a template tile.
    func secondaryDetail(isSaved: Bool) -> String {
        if isSaved, artboardCount > 1 {
            return "\(colorModeLabel) · \(artboardCount) artboards"
        }
        return colorModeLabel
    }

    /// Full summary used in tooltips and accessibility labels.
    var detail: String {
        var parts = [sizeSummary]
        if units != .pixels && units != .points { parts.append(pointSummary) }
        if artboardCount > 1 { parts.append("\(artboardCount) artboards") }
        parts.append(colorModeLabel)
        return parts.joined(separator: " · ")
    }

    /// A template defined in a given unit: `sized("Letter", 8.5, 11, .inches, mode: .cmyk)`.
    static func sized(_ name: String, _ w: Double, _ h: Double, _ units: MeasurementUnit,
                      mode: DocumentColorMode? = nil, created: Date = .distantPast) -> DocumentTemplate {
        let colorMode = mode ?? (units == .pixels ? .rgb : .cmyk)
        return DocumentTemplate(
            name: name,
            width: w * units.pointsPerUnit,
            height: h * units.pointsPerUnit,
            units: units,
            colorSettings: ColorSettings(mode: colorMode),
            created: created
        )
    }
}

extension DocumentTemplate: Codable {
    private enum CodingKeys: String, CodingKey {
        case id, name, width, height, units, artboardCount, artboardLayout, artboardSpacing, colorSettings, created
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Template"
        let w = try c.decode(Double.self, forKey: .width)
        let h = try c.decode(Double.self, forKey: .height)
        guard w.isFinite, h.isFinite, (0.1...1_000_000).contains(w), (0.1...1_000_000).contains(h) else {
            throw DecodingError.dataCorruptedError(forKey: .width, in: c, debugDescription: "Invalid template dimensions.")
        }
        width = w
        height = h
        units = (try? c.decodeIfPresent(MeasurementUnit.self, forKey: .units)) ?? .pixels
        let count = (try? c.decodeIfPresent(Int.self, forKey: .artboardCount)) ?? 1
        artboardCount = min(max(count, 1), 100)
        artboardLayout = (try? c.decodeIfPresent(NewDocumentSettings.BoardLayout.self, forKey: .artboardLayout)) ?? .row
        let spacing = (try? c.decodeIfPresent(Double.self, forKey: .artboardSpacing)) ?? 40
        artboardSpacing = spacing.isFinite ? min(max(spacing, 0), 100_000) : 40
        colorSettings = (try? c.decodeIfPresent(ColorSettings.self, forKey: .colorSettings)) ?? ColorSettings()
        created = (try? c.decodeIfPresent(Date.self, forKey: .created)) ?? Date()
    }
}

/// The New Document sidebar categories.
enum TemplateCategory: String, CaseIterable, Identifiable {
    case saved, print, web, social, mobile, video, art
    var id: String { rawValue }

    var title: String {
        switch self {
        case .saved: "Saved"
        case .print: "Print"
        case .web: "Web"
        case .social: "Social"
        case .mobile: "Mobile"
        case .video: "Film & Video"
        case .art: "Art & Illustration"
        }
    }

    var symbol: String {
        switch self {
        case .saved: "bookmark"
        case .print: "doc"
        case .web: "globe"
        case .social: "bubble.left.and.text.bubble.right"
        case .mobile: "iphone"
        case .video: "film"
        case .art: "paintbrush.pointed"
        }
    }

    /// The built-in presets of a category (empty for Saved).
    var builtIns: [DocumentTemplate] { BuiltInTemplates.all[self] ?? [] }
}

/// The built-in catalog, in the units each trade quotes: print paper in inches (US sizes first) and
/// millimeters (ISO A sizes) in CMYK; web, social, mobile, video and icons in pixels in RGB.
enum BuiltInTemplates {
    private static func px(_ name: String, _ w: Double, _ h: Double) -> DocumentTemplate {
        .sized(name, w, h, .pixels, mode: .rgb)
    }
    private static func inches(_ name: String, _ w: Double, _ h: Double, mode: DocumentColorMode = .cmyk) -> DocumentTemplate {
        .sized(name, w, h, .inches, mode: mode)
    }
    private static func mm(_ name: String, _ w: Double, _ h: Double, mode: DocumentColorMode = .cmyk) -> DocumentTemplate {
        .sized(name, w, h, .millimeters, mode: mode)
    }

    static let all: [TemplateCategory: [DocumentTemplate]] = [
        .print: [
            inches("Letter", 8.5, 11), inches("Legal", 8.5, 14), inches("Tabloid", 11, 17),
            inches("Half Letter", 5.5, 8.5), inches("Postcard", 6, 4), inches("Business Card", 3.5, 2),
            inches("Poster 18 × 24", 18, 24), inches("Poster 24 × 36", 24, 36),
            mm("A5", 148, 210), mm("A4", 210, 297), mm("A3", 297, 420),
        ],
        .web: [
            px("Full HD", 1920, 1080), px("Desktop", 1440, 900), px("Laptop", 1366, 768),
            px("Large Desktop", 2560, 1440), px("Web Banner", 1200, 628), px("Leaderboard Ad", 728, 90),
            px("Medium Rectangle Ad", 300, 250),
        ],
        .social: [
            px("Square Post", 1080, 1080), px("Portrait Post", 1080, 1350), px("Story / Reel", 1080, 1920),
            px("Link Preview", 1200, 630), px("Video Thumbnail", 1280, 720), px("Profile Header", 1500, 500),
        ],
        .mobile: [
            px("iPhone 17 Pro", 1206, 2622), px("iPhone 17 Pro Max", 1320, 2868),
            px("iPad Pro 13\"", 2064, 2752), px("iPad Air 11\"", 1640, 2360),
            px("MacBook Pro 14\"", 3024, 1964), px("Android (FHD+)", 1080, 2400),
        ],
        .video: [
            px("HD 720p", 1280, 720), px("Full HD 1080p", 1920, 1080), px("4K UHD", 3840, 2160),
            px("DCI 4K", 4096, 2160), px("8K UHD", 7680, 4320), px("Vertical 1080p", 1080, 1920),
        ],
        .art: [
            inches("Sketch 9 × 12", 9, 12, mode: .rgb), inches("Drawing 11 × 14", 11, 14, mode: .rgb),
            inches("Drawing 18 × 24", 18, 24, mode: .rgb), inches("Square 10 × 10", 10, 10, mode: .rgb),
            inches("Comic Page (Bleed)", 6.875, 10.4375, mode: .cmyk),
            px("App Icon", 1024, 1024), px("Icon", 512, 512), px("Wallpaper 5K", 5120, 2880),
        ],
    ]
}

/// The user's saved New Document templates, newest first. App-wide; survives relaunch.
@Observable
@MainActor
final class DocumentTemplates {
    /// The app's list. Tests and scripted runs install an instance on `MemorySettingsStore`.
    static var shared = DocumentTemplates()
    private(set) var saved: [DocumentTemplate]
    @ObservationIgnored private let defaults: any ShellSettingsStore
    static let key = "vecta.documentTemplates"

    init(defaults: any ShellSettingsStore = ShellDefaults.store) {
        self.defaults = defaults
        saved = Self.decode(defaults.data(forKey: Self.key))
    }

    /// Decodes a saved list, skipping (not losing the whole list over) any entry that can't be read.
    static func decode(_ data: Data?) -> [DocumentTemplate] {
        guard let data, let items = try? JSONDecoder().decode([LossyTemplate].self, from: data) else { return [] }
        return items.compactMap(\.template)
    }

    private struct LossyTemplate: Decodable {
        let template: DocumentTemplate?
        init(from decoder: Decoder) throws { template = try? DocumentTemplate(from: decoder) }
    }

    @discardableResult
    func add(_ template: DocumentTemplate) -> DocumentTemplate {
        var t = template
        t.id = UUID()
        t.created = Date()
        t.name = Self.cleanName(t.name, fallback: t.sizeSummary)
        saved.insert(t, at: 0)
        save()
        return t
    }

    func rename(_ id: UUID, to name: String) {
        guard let i = saved.firstIndex(where: { $0.id == id }) else { return }
        saved[i].name = Self.cleanName(name, fallback: saved[i].name)
        save()
    }

    func remove(_ id: UUID) {
        saved.removeAll { $0.id == id }
        save()
    }

    private static func cleanName(_ name: String, fallback: String) -> String {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return n.isEmpty ? fallback : String(n.prefix(80))
    }

    private func save() {
        if let data = try? JSONEncoder().encode(saved) { defaults.set(data, forKey: Self.key) }
    }
}
