import CoreGraphics
import PrismColorMetal

/// Encoded document RGB proof values, laid out for a 3D RGBA16 unorm texture.
public typealias SoftProofTable = PrismColorMetal.SoftProofTable

public extension ColorEngine {
    /// The default soft-proof grid: 33 points per axis, the size press profiles' own tables use.
    static let softProofGridSize = 33

    /// The colour space to tag the canvas's Metal layer (and any CGImage of canvas pixels) with: the document's
    /// RGB working space, so the window server converts it to the display.
    var canvasColorSpace: CGColorSpace { rgbProfile.colorSpace }

    /// The soft proof of an RGB colour: separated with the document's intent and previewed back. A colour with
    /// inks is returned with its preview refreshed (it is already a press colour).
    func proof(_ color: RGBAColor) throws -> RGBAColor { try proofs([color])[0] }

    /// Soft proofs of many colours in two ColorSync batches.
    func proofs(_ colors: [RGBAColor]) throws -> [RGBAColor] {
        let separated = try separated(colors)
        return colors.indices.map { i in
            if colors[i].inks != nil { return separated[i] }
            var c = colors[i]
            c.r = separated[i].r; c.g = separated[i].g; c.b = separated[i].b
            return c
        }
    }

    /// The soft-proof lookup table for this engine's profiles, intent and black point setting. Built once per
    /// combination and grid size, then shared.
    func softProofTable(gridSize: Int = ColorEngine.softProofGridSize) throws -> SoftProofTable {
        try Self.softProofCache.table(separation: separationConversion, preview: previewConversion, gridSize: gridSize)
    }

    private static let softProofCache = SoftProofCache()
}
