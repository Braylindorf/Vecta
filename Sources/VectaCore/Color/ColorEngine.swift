import CoreGraphics
import Foundation

/// Everything between a document's colour values and the colour engine, for one `ColorSettings`.
///
/// An `RGBAColor` without `inks` is defined by `r`, `g`, `b` in the document's RGB working space. One with
/// `inks` is defined by those ink values in the document's CMYK profile, and `r`, `g`, `b` is only their
/// preview. The engine keeps the two in step: it computes previews from inks, separates RGB colours into
/// inks, and never rebuilds inks from a preview.
///
/// Conversions:
/// - Separation (RGB → CMYK), CMYK → CMYK and RGB → RGB conversions use `settings.intent` with
///   `settings.blackPointCompensation`.
/// - Previews (inks → RGB) show what the press will print: relative colorimetric (paper white shows as white)
///   with `settings.blackPointCompensation`, or absolute colorimetric when that is the document's intent, which
///   simulates the paper colour.
/// - Lab values are D50, relative colorimetric.
///
/// Creating an engine resolves both profiles and fetches its conversions from a shared cache, so making one per
/// operation is cheap after the first. Engines are values, immutable and safe to use from any thread.
public struct ColorEngine: Sendable {
    public let settings: ColorSettings
    /// The validated RGB working space.
    public let rgbProfile: ResolvedProfile
    /// The validated press condition.
    public let cmykProfile: ResolvedProfile
    /// Document RGB → press inks, for separations.
    public let separationConversion: ColorConversion
    /// Press inks → document RGB, for previews.
    public let previewConversion: ColorConversion

    /// Throws when either profile does not resolve or is of the wrong colour model.
    public init(settings: ColorSettings) throws {
        self.settings = settings
        rgbProfile = try settings.rgbProfile.resolved(as: .rgb)
        cmykProfile = try settings.cmykProfile.resolved(as: .cmyk)
        separationConversion = try ColorConversion.make(from: rgbProfile, to: cmykProfile, purpose: .separation, intent: settings.intent,
                                                        blackPointCompensation: settings.blackPointCompensation)
        previewConversion = try ColorConversion.make(from: cmykProfile, to: rgbProfile, purpose: .preview, intent: settings.intent,
                                                     blackPointCompensation: settings.blackPointCompensation)
    }

    /// The engine for a document's own colour settings.
    public init(document: Document) throws { try self.init(settings: document.colorSettings) }

    /// The intent previews use: relative colorimetric, or absolute colorimetric to simulate the paper colour.
    public var previewIntent: RenderingIntent { ColorConversionPurpose.preview.intent(for: settings.intent) }

    /// The separation and preview backends selected for these document profiles.
    public var routes: [ColorConversionSummary] {
        [ColorConversionSummary(operation: .separation, sourceName: rgbProfile.name, destinationName: cmykProfile.name,
                                options: separationConversion.options, route: separationConversion.route),
         ColorConversionSummary(operation: .preview, sourceName: cmykProfile.name, destinationName: rgbProfile.name,
                                options: previewConversion.options, route: previewConversion.route)]
    }

    // MARK: Previews

    /// The RGB preview (alpha 1, no inks) of ink values: process inks directly, gray as black ink only, and a
    /// spot ink through its process recipe at its tint.
    public func preview(_ inks: InkComponents) throws -> RGBAColor {
        try previews([inks])[0]
    }

    /// Previews of many ink values in one batch.
    public func previews(_ inks: [InkComponents]) throws -> [RGBAColor] {
        guard !inks.isEmpty else { return [] }
        var process = [Float]()
        process.reserveCapacity(inks.count * 4)
        for ink in inks {
            let p = ink.process
            process.append(Float(p.c)); process.append(Float(p.m)); process.append(Float(p.y)); process.append(Float(p.k))
        }
        let rgb = try previewConversion.convert(process)
        return (0..<inks.count).map { i in
            RGBAColor(r: Self.unit(rgb[i * 3]), g: Self.unit(rgb[i * 3 + 1]), b: Self.unit(rgb[i * 3 + 2]))
        }
    }

    /// The colour with its preview recomputed from its inks; a colour without inks is returned unchanged.
    public func refreshed(_ color: RGBAColor) throws -> RGBAColor { try refreshed([color])[0] }

    /// Recomputes the previews of every colour that has inks, in one batch. Colours without inks are unchanged.
    public func refreshed(_ colors: [RGBAColor]) throws -> [RGBAColor] {
        let indices = colors.indices.filter { colors[$0].inks != nil }
        guard !indices.isEmpty else { return colors }
        let previews = try previews(indices.compactMap { colors[$0].inks })
        var out = colors
        for (j, i) in indices.enumerated() {
            out[i].r = previews[j].r; out[i].g = previews[j].g; out[i].b = previews[j].b
        }
        return out
    }

    // MARK: Making ink colours

    /// A colour defined by `inks`, with its preview.
    public func color(_ inks: InkComponents, alpha: Double = 1) throws -> RGBAColor {
        let inks = Self.clamped(inks)
        return RGBAColor(inks: inks, preview: try preview(inks), a: alpha)
    }

    /// A process colour (ink amounts 0…1), with its preview.
    public func cmyk(cyan: Double, magenta: Double, yellow: Double, black: Double, alpha: Double = 1) throws -> RGBAColor {
        try color(.cmyk(c: cyan, m: magenta, y: yellow, k: black), alpha: alpha)
    }

    /// A black-ink-only colour (0 = paper, 1 = solid black), with its preview.
    public func grayInk(_ black: Double, alpha: Double = 1) throws -> RGBAColor {
        try color(.gray(k: black), alpha: alpha)
    }

    /// A spot ink at `tint`, previewed through its full-strength process recipe scaled by the tint.
    public func spot(name: String, tint: Double = 1, cyan: Double, magenta: Double, yellow: Double, black: Double,
                     alpha: Double = 1) throws -> RGBAColor {
        try color(.spot(name: name, tint: tint, c: cyan, m: magenta, y: yellow, k: black), alpha: alpha)
    }

    /// The same spot ink at another tint, with a fresh preview. Nil when `color` is not a spot colour.
    public func spot(_ color: RGBAColor, tint: Double) throws -> RGBAColor? {
        guard case .spot(let name, _, let c, let m, let y, let k) = color.inks else { return nil }
        return try spot(name: name, tint: tint, cyan: c, magenta: m, yellow: y, black: k, alpha: color.a)
    }

    // MARK: Separating

    /// The process inks for a colour: its own inks when it has them (gray and spot become their process
    /// equivalent), otherwise its RGB separated through the press profile.
    public func separation(_ color: RGBAColor) throws -> InkComponents { try separations([color])[0] }

    /// Separations of many colours in one batch. Colours that already have inks keep them exactly.
    public func separations(_ colors: [RGBAColor]) throws -> [InkComponents] {
        let rgbIndices = colors.indices.filter { colors[$0].inks == nil }
        var out = colors.map { $0.inks ?? .cmyk(c: 0, m: 0, y: 0, k: 0) }
        guard !rgbIndices.isEmpty else { return out }
        var rgb = [Float]()
        rgb.reserveCapacity(rgbIndices.count * 3)
        for i in rgbIndices {
            rgb.append(Float(colors[i].r)); rgb.append(Float(colors[i].g)); rgb.append(Float(colors[i].b))
        }
        let inks = try separationConversion.convert(rgb)
        for (j, i) in rgbIndices.enumerated() {
            out[i] = .cmyk(c: Self.unit(inks[j * 4]), m: Self.unit(inks[j * 4 + 1]), y: Self.unit(inks[j * 4 + 2]),
                           k: Self.unit(inks[j * 4 + 3]))
        }
        return out
    }

    /// The colour as an ink colour: an RGB colour is separated and given the preview of its separation (so it
    /// shows what the press will print); a colour that has inks keeps them and gets a fresh preview.
    public func separated(_ color: RGBAColor) throws -> RGBAColor { try separated([color])[0] }

    /// Batch form of `separated(_:)`: one separation batch and one preview batch.
    public func separated(_ colors: [RGBAColor]) throws -> [RGBAColor] {
        let inks = try separations(colors)
        let previews = try previews(inks)
        return colors.indices.map { RGBAColor(inks: inks[$0], preview: previews[$0], a: colors[$0].a) }
    }

    /// A colour picked in RGB, made native to the document: separated in a CMYK document, plain RGB otherwise.
    public func documentColor(_ rgb: RGBAColor) throws -> RGBAColor {
        var plain = rgb
        plain.inks = nil
        return settings.mode == .cmyk ? try separated(plain) : plain
    }

    // MARK: Number handling

    /// A device value clamped to 0…1 (non-finite values become 0).
    static func unit(_ v: Float) -> Double { v.isFinite ? min(max(Double(v), 0), 1) : 0 }

    static func clamped(_ inks: InkComponents) -> InkComponents {
        func u(_ v: Double) -> Double { v.isFinite ? min(max(v, 0), 1) : 0 }
        return switch inks {
        case .cmyk(let c, let m, let y, let k): .cmyk(c: u(c), m: u(m), y: u(y), k: u(k))
        case .gray(let k): .gray(k: u(k))
        case .spot(let name, let tint, let c, let m, let y, let k): .spot(name: name, tint: u(tint), c: u(c), m: u(m), y: u(y), k: u(k))
        }
    }
}

public extension ColorConversionSummary {
    /// Why the system's colour management runs this conversion instead of Vecta's engine (empty when the system
    /// gave no reason), or nil when the engine evaluates it.
    var systemReason: String? {
        switch route {
        case .owned: nil
        case .colorSync: ""
        case .colorSyncFallback(let reason): reason
        }
    }
}

public extension InkComponents {
    /// Total ink coverage: the sum of the process amounts, 0…4 (4 = 400%). Presses limit this (often 3.0–3.4).
    var totalCoverage: Double { let p = process; return p.c + p.m + p.y + p.k }

    /// True when the colour uses black ink and nothing else (0/0/0/K, or a gray ink).
    var isBlackOnly: Bool {
        switch self {
        case .gray: true
        case .cmyk(let c, let m, let y, _): c == 0 && m == 0 && y == 0
        case .spot: false
        }
    }
}

public extension RGBAColor {
    /// Total ink coverage (0…4) of a colour with inks; nil for an RGB colour.
    var totalInkCoverage: Double? { inks?.totalCoverage }
}
