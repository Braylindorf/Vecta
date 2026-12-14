import AppKit
import VectaCore

/// Colour edits from RGB inputs are separations in print documents. Ink inputs carry their own recipe.
extension EditorSession {
    func panelColorForStorage(_ color: RGBAColor) -> RGBAColor? {
        if color.inks != nil {
            guard let engine = colorEngine() else { return nil }
            return try? engine.refreshed(color)
        }
        let stored = documentColor(color)
        return colorMode == .cmyk && stored.inks == nil ? nil : stored
    }

    func panelPaintForStorage(_ paint: Paint) -> Paint? {
        switch paint {
        case .solid(let color):
            return panelColorForStorage(color).map(Paint.solid)
        case .gradient(var gradient):
            for index in gradient.stops.indices {
                guard let color = panelColorForStorage(gradient.stops[index].color) else { return nil }
                gradient.stops[index].color = color
            }
            return .gradient(gradient)
        }
    }

    /// The standard artwork paints use paper and K-only black in print documents.
    func panelStandardColor(white: Bool, alpha: Double = 1) -> RGBAColor? {
        if colorMode == .rgb { return (white ? RGBAColor.white : .black).withAlpha(alpha) }
        return inkColor(cyan: 0, magenta: 0, yellow: 0, black: white ? 0 : 1, alpha: alpha)
    }

    func panelProof(_ color: RGBAColor) -> RGBAColor? {
        guard let engine = colorEngine() else { return nil }
        // Keep the ink recipe of the proof so another RGB round trip cannot shift the result.
        return try? engine.separated(color)
    }

    func panelSample(_ sample: NSColor) -> RGBAColor? {
        guard let space = colorEngine()?.canvasColorSpace,
              let converted = sample.cgColor.converted(to: space, intent: .relativeColorimetric, options: nil),
              let components = converted.components, components.count == 4 else { return nil }
        return RGBAColor(r: clamp(components[0], 0, 1), g: clamp(components[1], 0, 1),
                         b: clamp(components[2], 0, 1), a: components[3])
    }
}

struct PanelColorDiagnostics {
    let outOfGamut: Bool
    let coverage: Double?
    var excessiveCoverage: Bool { (coverage ?? 0) > 3 }

    init(_ color: RGBAColor, engine: ColorEngine?) {
        outOfGamut = (try? engine?.isOutOfGamut(color)) == true
        coverage = color.totalInkCoverage
    }
}

enum PanelInkChannel: String, CaseIterable {
    case cyan = "Cyan", magenta = "Magenta", yellow = "Yellow", black = "Black"

    var key: WritableKeyPath<ProcessRecipe, Double> {
        switch self {
        case .cyan: \.cyan
        case .magenta: \.magenta
        case .yellow: \.yellow
        case .black: \.black
        }
    }
}

struct ProcessRecipe {
    var cyan: Double
    var magenta: Double
    var yellow: Double
    var black: Double

    /// A spot recipe is displayed at full strength, independently of the current spot tint.
    init(_ inks: InkComponents) {
        if case .spot(_, _, let c, let m, let y, let k) = inks {
            (cyan, magenta, yellow, black) = (c, m, y, k)
        } else {
            let p = inks.process
            (cyan, magenta, yellow, black) = (p.c, p.m, p.y, p.k)
        }
    }

    func color(in session: EditorSession, alpha: Double) -> RGBAColor? {
        session.inkColor(cyan: cyan, magenta: magenta, yellow: yellow, black: black, alpha: alpha)
    }

    func spot(in session: EditorSession, name: String, tint: Double, alpha: Double) -> RGBAColor? {
        try? session.colorEngine()?.spot(name: name, tint: tint, cyan: cyan, magenta: magenta,
                                         yellow: yellow, black: black, alpha: alpha)
    }

    var readout: String {
        zip(["C", "M", "Y", "K"], [cyan, magenta, yellow, black])
            .map { "\($0) \($1.formatted(.percent.precision(.fractionLength(0...2))))" }
            .joined(separator: "   ")
    }
}
