// Colours the tools make up themselves (a default black stroke, the first white-to-black gradient) or bring in from
// another object, made native to the document they land in.
import VectaCore

/// Colours made native to a document's colour settings; shared by the tools and the commands.
enum DocumentColors {
    /// A colour chosen in RGB, as the document defines colours. In a CMYK document it is separated through the
    /// document's press profile (`ColorEngine.documentColor`), except pure black, which becomes 100% K so a default
    /// hairline never prints as four-colour black. An RGB document gets it unchanged.
    static func native(_ rgb: RGBAColor, _ settings: ColorSettings) -> RGBAColor {
        guard settings.mode == .cmyk, let engine = try? ColorEngine(settings: settings) else {
            var plain = rgb
            plain.inks = nil
            return plain
        }
        if rgb.r == 0, rgb.g == 0, rgb.b == 0, let black = try? engine.grayInk(1, alpha: rgb.a) { return black }
        return (try? engine.documentColor(rgb)) ?? rgb
    }
}

@MainActor
extension ToolSupport {
    /// A colour a tool chose in RGB, as the document defines colours (see `DocumentColors.native`).
    static func documentColor(_ rgb: RGBAColor, _ context: any ToolContext) -> RGBAColor {
        DocumentColors.native(rgb, context.document.colorSettings)
    }

    /// A colour taken from elsewhere (another object, possibly from a document in the other colour mode), in this
    /// document's terms. In a CMYK document an RGB colour is separated and an ink colour keeps its inks with a fresh
    /// preview for this document's profile. In an RGB document a process ink colour becomes its RGB preview; spot
    /// inks stay spot inks.
    static func conformed(_ color: RGBAColor, _ context: any ToolContext) -> RGBAColor {
        let settings = context.document.colorSettings
        switch (settings.mode, color.inks) {
        case (.cmyk, nil):
            return documentColor(color, context)
        case (.cmyk, .some):
            return (try? ColorEngine(settings: settings).refreshed(color)) ?? color
        case (.rgb, .spot?), (.rgb, nil):
            return color
        case (.rgb, .some):
            var plain = color
            plain.inks = nil
            return plain
        }
    }

    static func conformed(_ paint: Paint, _ context: any ToolContext) -> Paint {
        switch paint {
        case .solid(let color): return .solid(conformed(color, context))
        case .gradient(var gradient):
            gradient.stops = gradient.stops.map { stop in
                var copy = stop
                copy.color = conformed(stop.color, context)
                return copy
            }
            return .gradient(gradient)
        }
    }

    /// Every fill and stroke paint of an appearance conformed to the document.
    static func conformed(_ appearance: Appearance, _ context: any ToolContext) -> Appearance {
        var out = appearance
        for i in out.fills.indices { out.fills[i].paint = conformed(out.fills[i].paint, context) }
        for i in out.strokes.indices { out.strokes[i].paint = conformed(out.strokes[i].paint, context) }
        return out
    }

    /// The appearance for a new filled area: the current one, with the document's black when it has no fill.
    static func fillAppearance(_ context: any ToolContext) -> Appearance {
        var appearance = context.currentAppearance
        if !appearance.fills.contains(where: \.isVisible) {
            appearance.fills = [Fill(.solid(documentColor(.black, context)))]
        }
        return appearance
    }
}
