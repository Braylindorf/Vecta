import Foundation

/// A CIE L*a*b* colour (D50). L is 0…100; a and b are roughly −128…127.
public struct LabColor: Sendable, Hashable, Codable {
    public var l, a, b: Double
    public init(l: Double, a: Double, b: Double) { self.l = l; self.a = a; self.b = b }

    /// CIE76 colour difference (ΔE*ab): about 1 is a just-noticeable difference, 2–3 is visible side by side.
    public func distance(to other: LabColor) -> Double {
        let dl = l - other.l, da = a - other.a, db = b - other.b
        return (dl * dl + da * da + db * db).squareRoot()
    }
}

public extension ColorEngine {
    /// The ΔE*ab above which `isOutOfGamut` flags a colour. The measure includes the press profile's own
    /// round-trip error, about 1–2 for characterization profiles such as FOGRA39 or GRACoL (more near the gamut
    /// edge, and up to about 6 in the cyans of Apple's coarse Generic CMYK); sRGB's primaries measure 20–100.
    static let defaultGamutTolerance = 4.0

    /// The Lab value of a colour: its inks through the CMYK profile when it has them, else its RGB through the
    /// RGB working space. Relative colorimetric, D50.
    func lab(_ color: RGBAColor) throws -> LabColor { try labs([color])[0] }

    /// Lab values of many colours, in at most two ColorSync batches (RGB colours and ink colours).
    func labs(_ colors: [RGBAColor]) throws -> [LabColor] {
        var out = [LabColor](repeating: LabColor(l: 0, a: 0, b: 0), count: colors.count)
        let inkIndices = colors.indices.filter { colors[$0].inks != nil }
        let rgbIndices = colors.indices.filter { colors[$0].inks == nil }
        if !rgbIndices.isEmpty {
            let labs = try rgbLabs(rgbIndices.flatMap { [Float(colors[$0].r), Float(colors[$0].g), Float(colors[$0].b)] })
            for (j, i) in rgbIndices.enumerated() { out[i] = labs[j] }
        }
        if !inkIndices.isEmpty {
            let labs = try inkLabs(inkIndices.compactMap { colors[$0].inks })
            for (j, i) in inkIndices.enumerated() { out[i] = labs[j] }
        }
        return out
    }

    /// Lab values of ink values through the CMYK profile.
    func inkLabs(_ inks: [InkComponents]) throws -> [LabColor] {
        let conversion = try ColorConversion.make(from: cmykProfile, to: try Self.labProfile(), purpose: .lab, intent: settings.intent,
                                                  blackPointCompensation: settings.blackPointCompensation)
        let process = inks.flatMap { ink -> [Float] in let p = ink.process; return [Float(p.c), Float(p.m), Float(p.y), Float(p.k)] }
        return Self.decodeLab(try conversion.convert(process))
    }

    /// How far an RGB colour moves when it goes to press: the ΔE*ab between the colour and its soft proof (the
    /// RGB colour separated and previewed back, both relative colorimetric with the document's black point
    /// compensation, so intent compression does not count). 0 for a colour that already has inks, which is in
    /// gamut by definition. Interior colours of a characterization profile measure below `defaultGamutTolerance`.
    func gamutDistance(_ color: RGBAColor) throws -> Double { try gamutDistances([color])[0] }

    /// Gamut distances of many colours in a few ColorSync batches.
    func gamutDistances(_ colors: [RGBAColor]) throws -> [Double] {
        var out = [Double](repeating: 0, count: colors.count)
        let rgbIndices = colors.indices.filter { colors[$0].inks == nil }
        guard !rgbIndices.isEmpty else { return out }
        let rgb = rgbIndices.flatMap { [Float(colors[$0].r), Float(colors[$0].g), Float(colors[$0].b)] }
        let bpc = settings.blackPointCompensation
        let toPress = try ColorConversion.make(from: rgbProfile, to: cmykProfile, purpose: .gamutSeparation, intent: settings.intent,
                                               blackPointCompensation: bpc)
        let toScreen = try ColorConversion.make(from: cmykProfile, to: rgbProfile, purpose: .gamutPreview, intent: settings.intent,
                                                blackPointCompensation: bpc)
        let inks = try toPress.convert(rgb).map { Float(Self.unit($0)) }
        let proof = try toScreen.convert(inks)
        let before = try rgbLabs(rgb), after = try rgbLabs(proof)
        for (j, i) in rgbIndices.enumerated() { out[i] = before[j].distance(to: after[j]) }
        return out
    }

    /// True when an RGB colour cannot be printed within `tolerance` ΔE*ab on the document's press.
    func isOutOfGamut(_ color: RGBAColor, tolerance: Double = ColorEngine.defaultGamutTolerance) throws -> Bool {
        try gamutDistance(color) > tolerance
    }

    private func rgbLabs(_ rgb: [Float]) throws -> [LabColor] {
        let conversion = try ColorConversion.make(from: rgbProfile, to: try Self.labProfile(), purpose: .lab, intent: settings.intent,
                                                  blackPointCompensation: settings.blackPointCompensation)
        return Self.decodeLab(try conversion.convert(rgb))
    }

    internal static func labProfile() throws -> ResolvedProfile {
        guard let lab = ResolvedProfile.lab else { throw ColorEngineError.unavailableStandardProfile("Generic Lab Profile") }
        return lab
    }

    /// ColorSync's float Lab encoding: L/100, a/256 + 0.5, b/256 + 0.5.
    internal static func decodeLab(_ values: [Float]) -> [LabColor] {
        (0..<values.count / 3).map { i in
            LabColor(l: Double(values[i * 3]) * 100, a: Double(values[i * 3 + 1]) * 256 - 128, b: Double(values[i * 3 + 2]) * 256 - 128)
        }
    }
}
