import Foundation

public extension ColorEngine {
    /// `count` evenly spaced colours along a gradient (t = 0…1), honouring stop midpoints, for a GPU ramp
    /// texture. Blends between ink stops are interpolated in ink values and previewed in one batch, so the
    /// screen shows the blend the press will print rather than a blend of previews.
    func ramp(_ gradient: Gradient, count: Int = 256) throws -> [RGBAColor] {
        let n = max(count, 2)
        let samples = (0..<n).map { gradient.color(at: Double($0) / Double(n - 1)) }
        return try refreshed(samples)
    }

    /// `ramp(_:count:)` as straight-alpha RGBA floats in the document's RGB space, ready to upload as a
    /// 1D `.rgba32Float` texture.
    func rampComponents(_ gradient: Gradient, count: Int = 256) throws -> [SIMD4<Float>] {
        try ramp(gradient, count: count).map { SIMD4(Float($0.r), Float($0.g), Float($0.b), Float($0.a)) }
    }
}
