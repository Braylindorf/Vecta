import CoreGraphics
import VectaCore

/// Exact CPU press previews, scoped to a single bitmap or frame and its colour settings.
final class QuartzProof {
    let engine: ColorEngine
    private var solids: [RGBAColor: RGBAColor] = [:]
    private var gradients: [[GradientStop]: CGGradient] = [:]
    private var images: [AssetID: CGImage] = [:]
    private var imageBytes = 0

    init(engine: ColorEngine) { self.engine = engine }

    func prepare(_ colors: Set<RGBAColor>) {
        let colors = Array(colors)
        for start in stride(from: 0, to: colors.count, by: 8192) {
            let batch = Array(colors[start..<min(start + 8192, colors.count)])
            guard let proofed = try? engine.proofs(batch) else { continue }
            for (source, result) in zip(batch, proofed) { solids[source] = result }
        }
    }

    func color(_ color: RGBAColor) -> RGBAColor {
        solids[color.withAlpha(1)]?.withAlpha(color.a) ?? color
    }

    func gradient(_ gradient: Gradient) -> CGGradient? {
        let key = gradient.stops
        // An all-ink ramp is already a press preview and follows the ordinary screen path.
        guard key.contains(where: { $0.color.inks == nil }) else { return nil }
        if let cached = gradients[key] { return cached }
        // Sample the original blend, including midpoints and hard stops, before separating it.
        let samples = Self.samples(of: gradient)
        guard let colors = try? engine.proofs(samples.map(\.color)) else { return nil }
        let components = colors.flatMap { [CGFloat($0.r), CGFloat($0.g), CGFloat($0.b), CGFloat($0.a)] }
        let locations = samples.map { CGFloat(min(max($0.offset, 0), 1)) }
        guard let result = CGGradient(colorSpace: engine.rgbProfile.colorSpace,
                                      colorComponents: components,
                                      locations: locations, count: samples.count) else { return nil }
        if gradients.count < 128 { gradients[key] = result }
        return result
    }

    private static func samples(of gradient: Gradient) -> [GradientStop] {
        let stops = gradient.midpointExpandedStops
        guard let first = stops.first else { return [] }
        var samples = [first]
        for (a, b) in zip(stops, stops.dropFirst()) {
            let span = b.offset - a.offset
            if span > 0, span.isFinite, a.color != b.color {
                // Even a short segment can span the whole gamut. Give it its own sampling budget.
                let count = max(256, Int((min(span, 1) * 1024).rounded(.up)))
                for step in 1..<count {
                    let t = Double(step) / Double(count)
                    samples.append(GradientStop(offset: a.offset + span * t, color: a.color.mixed(with: b.color, t)))
                }
            }
            samples.append(b)
        }
        return samples
    }

    func image(for asset: AssetID, make: () -> CGImage?) -> CGImage? {
        if let cached = images[asset] { return cached }
        guard let made = make() else { return nil }
        // Limit intermediates retained for assets placed multiple times in this render.
        let available = 64 * 1024 * 1024 - imageBytes
        if made.height <= available / made.bytesPerRow {
            images[asset] = made
            imageBytes += made.height * made.bytesPerRow
        }
        return made
    }
}

extension QuartzRenderer.Environment {
    func prepareProof(backgrounds: [RGBAColor]) {
        guard let proof = colors.proof else { return }
        var solids = Set(backgrounds.map { $0.withAlpha(1) })
        if outlineColor == nil {
            for layer in document.layers where layer.isVisible && layer.opacity > 0 {
                collectProofColors(layer.children, parentIncluded: only == nil, into: &solids)
            }
        }
        proof.prepare(solids)
    }

    private func collectProofColors(_ nodes: some Collection<Node>, parentIncluded: Bool,
                                    into colors: inout Set<RGBAColor>) {
        for node in nodes {
            guard let included = inclusion(of: node, parentIncluded: parentIncluded) else { continue }
            for effect in node.appearance.effects {
                switch effect {
                case .dropShadow(_, _, let color), .outerGlow(_, let color), .innerShadow(_, _, let color):
                    colors.insert(color.withAlpha(1))
                case .gaussianBlur, .feather: break
                }
            }
            switch node.content {
            case .group(let group):
                let children = group.isClipGroup ? group.children.dropLast() : group.children[...]
                collectProofColors(children, parentIncluded: included, into: &colors)
                continue
            case .image: continue
            case .path: break
            case .text(let text):
                for run in text.runs {
                    if let color = run.style.fill?.solidColor { colors.insert(color.withAlpha(1)) }
                }
            }
            for fill in node.appearance.fills where fill.isVisible {
                if let color = fill.paint.solidColor { colors.insert(color.withAlpha(1)) }
            }
            for stroke in node.appearance.strokes where stroke.isVisible && stroke.width.isFinite && stroke.width > 0 {
                if let color = stroke.paint.solidColor { colors.insert(color.withAlpha(1)) }
            }
        }
    }
}
