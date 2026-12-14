import CoreGraphics
import Foundation
import VectaCore

struct QuartzColor {
    let engine: ColorEngine?
    let destination: OutputDestination
    let embedProfiles: Bool
    let proof: QuartzProof?

    init(document: Document, destination: OutputDestination, embedProfiles: Bool = true, proofColors: Bool = false) {
        let engine = try? document.colorEngine()
        self.engine = engine
        self.destination = destination
        self.embedProfiles = embedProfiles
        proof = proofColors && destination == .screen ? engine.map(QuartzProof.init) : nil
    }

    var rgbSpace: CGColorSpace {
        engine?.rgbProfile.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    }

    var cmykSpace: CGColorSpace { engine?.cmykProfile.colorSpace ?? CGColorSpaceCreateDeviceCMYK() }

    static func deviceSpace(for space: CGColorSpace) -> CGColorSpace? {
        switch space.model {
        case .rgb: CGColorSpaceCreateDeviceRGB()
        case .cmyk: CGColorSpaceCreateDeviceCMYK()
        case .monochrome: CGColorSpaceCreateDeviceGray()
        default: nil
        }
    }

    func solid(_ color: RGBAColor) -> CGColor {
        let resolved = resolvedSolid(color, for: destination)
        guard !embedProfiles, let space = resolved.colorSpace, let device = Self.deviceSpace(for: space),
              let components = resolved.components else { return resolved }
        return CGColor(colorSpace: device, components: components) ?? resolved
    }

    /// Resolves the paint before any device-space override for vector export.
    func resolvedSolid(_ color: RGBAColor, for output: OutputDestination) -> CGColor {
        let shown = proof?.color(color) ?? color
        return engine?.cgColor(shown, for: output) ?? shown.cgColor
    }

    func gradient(_ gradient: Gradient) -> CGGradient? {
        guard let engine else { return gradient.cgGradient }
        if let proof, let sampled = proof.gradient(gradient) { return sampled }
        if embedProfiles {
            return try? engine.cgGradient(gradient, for: destination)
        }
        let stops = gradient.midpointExpandedStops
        guard !stops.isEmpty else { return nil }
        let useInks = destination == .print && stops.allSatisfy { $0.color.inks != nil }
        let colors = stops.map(\.color)
        let components: [CGFloat]
        if useInks {
            components = colors.flatMap { engine.cgColor($0, for: .print).components ?? [] }
        } else {
            guard let refreshed = try? engine.refreshed(colors) else { return nil }
            components = refreshed.flatMap { engine.cgColor($0, for: .screen).components ?? [] }
        }
        let space = useInks ? CGColorSpaceCreateDeviceCMYK() : CGColorSpaceCreateDeviceRGB()
        guard components.count == stops.count * (space.numberOfComponents + 1) else { return nil }
        return CGGradient(colorSpace: space, colorComponents: components,
                          locations: stops.map { min(max($0.offset, 0), 1) }, count: stops.count)
    }
}
