import VectaCore

/// Counts painted RGB and process colours independently of palette defaults and the
/// number of samples used to encode a gradient.
struct PDFColorUsage {
    private(set) var process = 0.0
    private(set) var rgb = 0.0
    private(set) var hasInks = false

    init(_ document: Document, images: [AssetID: ImageColorModel]) {
        document.forEachNode { node, _ in
            for fill in node.appearance.fills { count(fill.paint) }
            for stroke in node.appearance.strokes { count(stroke.paint) }
            if let text = node.text {
                for run in text.runs { if let paint = run.style.fill { count(paint) } }
            }
            if let image = node.image {
                switch images[image.asset] {
                case .cmyk: process += 1; hasInks = true
                case .rgb: rgb += 1
                default: break
                }
            }
        }
    }

    private mutating func count(_ paint: Paint) {
        switch paint {
        case .solid(let color): count(color, weight: 1)
        case .gradient(let gradient):
            let weight = 1 / Double(max(gradient.stops.count, 1))
            for stop in gradient.stops { count(stop.color, weight: weight) }
        }
    }

    private mutating func count(_ color: RGBAColor, weight: Double) {
        if let ink = color.inks {
            hasInks = true
            if case .gray = ink { return }
            process += weight
        } else {
            rgb += weight
        }
    }
}
