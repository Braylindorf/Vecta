import CoreGraphics
import Foundation

/// Where colours handed to CoreGraphics end up.
public enum OutputDestination: String, Sendable, Hashable, CaseIterable {
    /// A window, a thumbnail or an RGB export: everything is the RGB preview in the document's RGB space.
    case screen
    /// PDF for print, a CMYK TIFF, a CMYK bitmap: ink colours keep their exact ink values in the document's
    /// CMYK ICC space.
    case print
}

public extension ColorEngine {
    /// The CGColor to draw `color` with.
    ///
    /// - `.print` and a colour with inks: a colour in the document's CMYK ICC space carrying the process values
    ///   untouched, so 0/0/0/100 stays 0/0/0/100 and a CoreGraphics PDF or CMYK bitmap context writes real CMYK.
    ///   A spot ink prints as its process recipe at its tint (CoreGraphics has no Separation colour spaces).
    /// - Otherwise: `r`, `g`, `b` in the document's RGB working space.
    func cgColor(_ color: RGBAColor, for destination: OutputDestination) -> CGColor {
        if destination == .print, let inks = color.inks {
            let p = inks.process
            if let made = CGColor(colorSpace: cmykProfile.colorSpace, components: [p.c, p.m, p.y, p.k, color.a].map { CGFloat($0) }) {
                return made
            }
        }
        return CGColor(colorSpace: rgbProfile.colorSpace, components: [color.r, color.g, color.b, color.a].map { CGFloat($0) })
            ?? color.cgColor
    }

    /// The colour space `cgColor(color, for:)` uses.
    func outputColorSpace(for color: RGBAColor, destination: OutputDestination) -> CGColorSpace {
        destination == .print && color.inks != nil ? cmykProfile.colorSpace : rgbProfile.colorSpace
    }

    /// The CGGradient to draw `gradient` with, its stop midpoints expanded into explicit stops.
    ///
    /// - `.print`: in the CMYK ICC space with exact ink values when every stop has inks, so ink blends stay in
    ///   ink values on the plates; otherwise in the RGB space from the stops' previews.
    /// - `.screen`: in the RGB space. Stops that have inks are interpolated in ink values and previewed, sampled
    ///   finely enough that the screen shows the blend the press will print.
    func cgGradient(_ gradient: Gradient, for destination: OutputDestination) throws -> CGGradient {
        let stops = gradient.midpointExpandedStops
        guard !stops.isEmpty else { throw ColorEngineError.conversionFailed("The gradient has no stops.") }
        let hasInks = stops.contains { $0.color.inks != nil }
        if destination == .print, stops.allSatisfy({ $0.color.inks != nil }) {
            var components = [CGFloat]()
            for stop in stops {
                let p = stop.color.inks?.process ?? (c: 0, m: 0, y: 0, k: 0)
                components += [p.c, p.m, p.y, p.k, stop.color.a].map { CGFloat($0) }
            }
            return try Self.gradient(cmykProfile.colorSpace, components, stops.map { CGFloat($0.offset) })
        }
        let samples: [GradientStop]
        if destination == .screen, hasInks {
            samples = gradient.sampledStops(perSegment: Self.screenSamplesPerSegment)
        } else {
            samples = stops
        }
        let colors = try refreshed(samples.map(\.color))
        let components = colors.flatMap { [$0.r, $0.g, $0.b, $0.a].map { CGFloat($0) } }
        return try Self.gradient(rgbProfile.colorSpace, components, samples.map { CGFloat($0.offset) })
    }

    /// Samples per full-length gradient segment when an ink blend is previewed on screen.
    static let screenSamplesPerSegment = 64

    private static func gradient(_ space: CGColorSpace, _ components: [CGFloat], _ locations: [CGFloat]) throws -> CGGradient {
        let clampedLocations = locations.map { min(max($0, 0), 1) }
        guard let made = CGGradient(colorSpace: space, colorComponents: components, locations: clampedLocations,
                                    count: clampedLocations.count) else {
            throw ColorEngineError.conversionFailed("CoreGraphics could not build the gradient.")
        }
        return made
    }
}

public extension Gradient {
    /// The stops with every non-linear midpoint made explicit: an extra stop where the blend reaches halfway,
    /// so a renderer that interpolates linearly between stops (CoreGraphics, PDF, SVG, a GPU ramp) reproduces
    /// `color(at:)` exactly. Every returned stop has midpoint 0.5. Inserted colours of ink stops are blended in
    /// ink values; refresh their previews with `ColorEngine.refreshed` before showing them.
    var midpointExpandedStops: [GradientStop] {
        let sorted = stops.enumerated().sorted { ($0.element.offset, $0.offset) < ($1.element.offset, $1.offset) }.map(\.element)
        var out: [GradientStop] = []
        for (i, stop) in sorted.enumerated() {
            out.append(GradientStop(offset: stop.offset, color: stop.color))
            guard i + 1 < sorted.count else { break }
            let next = sorted[i + 1], span = next.offset - stop.offset
            let m = clamp(stop.midpoint, 0.01, 0.99)
            if span > 0, m != 0.5 {
                out.append(GradientStop(offset: stop.offset + span * m, color: stop.color.mixed(with: next.color, 0.5)))
            }
        }
        return out
    }

    /// Stops sampled along each segment of the midpoint-expanded gradient (`perSegment` samples across a
    /// segment as long as the whole gradient, fewer for shorter ones). Hard stops stay hard. Ink colours are
    /// blended in ink values with approximate previews; refresh them with `ColorEngine.refreshed`.
    func sampledStops(perSegment: Int) -> [GradientStop] {
        let expanded = midpointExpandedStops
        guard let first = expanded.first else { return [] }
        var out = [first]
        for i in expanded.indices.dropFirst() {
            let a = expanded[i - 1], b = expanded[i], span = b.offset - a.offset
            let n = span > 0 ? max(1, Int((span * Double(max(perSegment, 1))).rounded(.up))) : 1
            for j in 1...n {
                let t = Double(j) / Double(n)
                out.append(GradientStop(offset: a.offset + span * t, color: j == n ? b.color : a.color.mixed(with: b.color, t)))
            }
        }
        return out
    }
}
