// CSS/SVG color syntax parser (including CSS Color 4 `device-cmyk()`), Vecta ink attribute
// codec (`cmyk(...)`, `gray(...)`, `spot(...)`), and blend-mode mapping.
import Foundation
import VectaCore

/// Result of parsing an SVG `fill` or `stroke` paint value.
enum SVGPaintValue: Equatable, Sendable {
    case none
    case color(RGBAColor)
    case currentColor
    case contextFill
    case contextStroke
    case url(id: String, fallback: RGBAColor?)
}

enum SVGColor {
    /// Parses a paint attribute (`none`, color syntax, `currentColor`, `context-fill`, `context-stroke`,
    /// `url(#id) [fallback]`, or `[fallback] device-cmyk(...)`).
    static func parsePaint(_ raw: String, currentColor: RGBAColor) -> SVGPaintValue? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        let lower = s.lowercased()
        if lower == "none" { return SVGPaintValue.none }
        if lower == "currentcolor" { return .currentColor }
        if lower == "context-fill" { return .contextFill }
        if lower == "context-stroke" { return .contextStroke }
        if lower.hasPrefix("url(") {
            if let closeIdx = s.firstIndex(of: ")") {
                let innerStart = s.index(s.startIndex, offsetBy: 4)
                var ref = s[innerStart..<closeIdx].trimmingCharacters(in: .whitespacesAndNewlines)
                if (ref.hasPrefix("\"") && ref.hasSuffix("\"")) || (ref.hasPrefix("'") && ref.hasSuffix("'")) {
                    ref = String(ref.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
                }
                if ref.hasPrefix("#") {
                    let id = String(ref.dropFirst())
                    let rest = s[s.index(after: closeIdx)...].trimmingCharacters(in: .whitespacesAndNewlines)
                    let fallback: RGBAColor?
                    if rest.isEmpty || rest.lowercased() == "none" {
                        fallback = nil
                    } else {
                        fallback = parseColor(rest, currentColor: currentColor)
                    }
                    return .url(id: id, fallback: fallback)
                }
            }
            return nil
        }
        // SVG/CSS fallback + device-cmyk(...) pair, e.g. `#ff0000 device-cmyk(0 1 1 0)`.
        if let range = lower.range(of: "device-cmyk("), range.lowerBound > lower.startIndex {
            let offset = lower.distance(from: lower.startIndex, to: range.lowerBound)
            let tail = String(s[s.index(s.startIndex, offsetBy: offset)...])
            if let c = parseColor(tail, currentColor: currentColor) {
                return .color(c)
            }
        }
        if let c = parseColor(s, currentColor: currentColor) {
            return .color(c)
        }
        return nil
    }

    /// Parses any CSS/SVG color syntax into an `RGBAColor` (sRGB or ink-carrying `device-cmyk()`, straight alpha).
    static func parseColor(_ raw: String, currentColor: RGBAColor = .black) -> RGBAColor? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        let lower = s.lowercased()

        if lower == "transparent" { return .clear }
        if lower == "currentcolor" { return currentColor }
        if lower == "none" { return nil }

        if lower.hasPrefix("#") {
            return parseHex(String(lower.dropFirst()))
        }
        if lower.hasPrefix("rgba(") && lower.hasSuffix(")") {
            return parseRGBFunction(String(lower.dropFirst(5).dropLast()))
        }
        if lower.hasPrefix("rgb(") && lower.hasSuffix(")") {
            return parseRGBFunction(String(lower.dropFirst(4).dropLast()))
        }
        if lower.hasPrefix("hsla(") && lower.hasSuffix(")") {
            return parseHSLFunction(String(lower.dropFirst(5).dropLast()))
        }
        if lower.hasPrefix("hsl(") && lower.hasSuffix(")") {
            return parseHSLFunction(String(lower.dropFirst(4).dropLast()))
        }
        if lower.hasPrefix("device-cmyk(") && lower.hasSuffix(")") {
            let inner = String(s.dropFirst(12).dropLast())
            return parseDeviceCMYK(inner)
        }
        if let hex = namedColors[lower] {
            return RGBAColor(hex: hex)
        }
        return nil
    }

    // MARK: - CSS `device-cmyk()`

    /// Parses CSS Color 4 and legacy `device-cmyk()` syntax into an ink-carrying `RGBAColor`.
    ///
    /// Supports:
    /// - `device-cmyk(C M Y K)` and `device-cmyk(C M Y K / A)` (numbers 0…1 or percentages 0%…100%)
    /// - `device-cmyk(C M Y K, fallback)` and `device-cmyk(C M Y K / A, fallback)`
    /// - Legacy comma-separated `device-cmyk(C, M, Y, K)` and `device-cmyk(C, M, Y, K, A)`
    ///
    /// The RGB fields hold a rough fallback preview until the caller refreshes them through `ColorEngine`.
    private static func parseDeviceCMYK(_ body: String) -> RGBAColor? {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Split top-level commas (outside nested parentheses such as `rgb(...)` fallbacks).
        var commaParts: [String] = []
        var cur = ""
        var depth = 0
        for ch in trimmed {
            if ch == "(" { depth += 1; cur.append(ch) }
            else if ch == ")" { depth = max(0, depth - 1); cur.append(ch) }
            else if ch == "," && depth == 0 {
                commaParts.append(cur.trimmingCharacters(in: .whitespacesAndNewlines))
                cur = ""
            } else {
                cur.append(ch)
            }
        }
        commaParts.append(cur.trimmingCharacters(in: .whitespacesAndNewlines))

        let channels: [String]
        let alphaStr: String?

        // Distinguish space-separated CSS Color 4 (`c m y k [/ a] [, fallback]`) from comma-separated legacy syntax.
        let firstPart = commaParts[0]
        let firstSlash = firstPart.split(separator: "/", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let firstTokens = firstSlash[0].split(whereSeparator: { $0.isWhitespace }).map(String.init)

        if firstTokens.count == 4 {
            channels = firstTokens
            alphaStr = firstSlash.count > 1 ? firstSlash[1] : nil
        } else if commaParts.count == 4 {
            channels = commaParts
            alphaStr = nil
        } else if commaParts.count == 5 {
            channels = Array(commaParts[0..<4])
            alphaStr = commaParts[4]
        } else {
            return nil
        }

        guard let c = parseUnitOrPercent(channels[0]),
              let m = parseUnitOrPercent(channels[1]),
              let y = parseUnitOrPercent(channels[2]),
              let k = parseUnitOrPercent(channels[3]),
              let a = parseAlpha(alphaStr) else {
            return nil
        }

        // Approximate preview; SVGImporter refreshes through the document's ColorEngine.
        let preview = RGBAColor(
            r: (1 - c) * (1 - k),
            g: (1 - m) * (1 - k),
            b: (1 - y) * (1 - k),
            a: a
        )
        return RGBAColor(inks: .cmyk(c: c, m: m, y: y, k: k), preview: preview, a: a)
    }

    // MARK: - Vecta ink attribute syntax (`data-vecta-*-ink`)

    /// Formats `InkComponents` for Vecta's SVG `data-vecta-*-ink` attributes.
    static func formatInk(_ inks: InkComponents) -> String {
        switch inks {
        case .cmyk(let c, let m, let y, let k):
            return "cmyk(\(fmtInk(c)) \(fmtInk(m)) \(fmtInk(y)) \(fmtInk(k)))"
        case .gray(let k):
            return "gray(\(fmtInk(k)))"
        case .spot(let name, let tint, let c, let m, let y, let k):
            let escaped = escapeSpotName(name)
            return "spot('\(escaped)' \(fmtInk(tint)) \(fmtInk(c)) \(fmtInk(m)) \(fmtInk(y)) \(fmtInk(k)))"
        }
    }

    /// Parses Vecta's `data-vecta-*-ink` attribute syntax (`cmyk(...)`, `gray(...)`, `spot(...)`).
    static func parseInk(_ raw: String) -> InkComponents? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.hasSuffix(")"), let openIdx = s.firstIndex(of: "(") else { return nil }
        let name = s[..<openIdx].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let inner = String(s[s.index(after: openIdx)..<s.index(before: s.endIndex)])
            .trimmingCharacters(in: .whitespacesAndNewlines)

        switch name {
        case "cmyk":
            let parts = inner.split(whereSeparator: { $0.isWhitespace || $0 == "," }).map(String.init)
            guard parts.count == 4,
                  let c = parseUnitOrPercent(parts[0]),
                  let m = parseUnitOrPercent(parts[1]),
                  let y = parseUnitOrPercent(parts[2]),
                  let k = parseUnitOrPercent(parts[3]) else { return nil }
            return .cmyk(c: c, m: m, y: y, k: k)

        case "gray":
            guard let k = parseUnitOrPercent(inner) else { return nil }
            return .gray(k: k)

        case "spot":
            guard let (spotName, remainder) = parseQuotedString(inner) else { return nil }
            let parts = remainder.split(whereSeparator: { $0.isWhitespace || $0 == "," }).map(String.init)
            guard parts.count == 5,
                  let tint = parseUnitOrPercent(parts[0]),
                  let c = parseUnitOrPercent(parts[1]),
                  let m = parseUnitOrPercent(parts[2]),
                  let y = parseUnitOrPercent(parts[3]),
                  let k = parseUnitOrPercent(parts[4]) else { return nil }
            return .spot(name: spotName, tint: tint, c: c, m: m, y: y, k: k)

        default:
            return nil
        }
    }

    private static func fmtInk(_ value: Double) -> String {
        let v = value.isFinite ? clamp(value, 0, 1) : 0
        let rounded = (v * 1_000_000.0).rounded() / 1_000_000.0
        if rounded == 0 { return "0" }
        var s = String(format: "%.6f", rounded)
        if s.contains(".") {
            while s.last == "0" { s.removeLast() }
            if s.last == "." { s.removeLast() }
        }
        return s == "-0" ? "0" : s
    }

    private static func escapeSpotName(_ name: String) -> String {
        var out = ""
        out.reserveCapacity(name.count)
        for ch in name {
            switch ch {
            case "\\": out += "\\\\"
            case "'": out += "\\'"
            default: out.append(ch)
            }
        }
        return out
    }

    private static func parseQuotedString(_ input: String) -> (String, String)? {
        let s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let quote = s.first, quote == "'" || quote == "\"" else { return nil }
        var idx = s.index(after: s.startIndex)
        var out = ""
        while idx < s.endIndex {
            let ch = s[idx]
            if ch == "\\" {
                let next = s.index(after: idx)
                guard next < s.endIndex else { return nil }
                out.append(s[next])
                idx = s.index(after: next)
            } else if ch == quote {
                let rest = String(s[s.index(after: idx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
                return (out, rest)
            } else {
                out.append(ch)
                idx = s.index(after: idx)
            }
        }
        return nil
    }

    private static func parseUnitOrPercent(_ token: String) -> Double? {
        let t = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        if t.hasSuffix("%") {
            guard let v = Double(t.dropLast()), v.isFinite else { return nil }
            return clamp(v / 100.0, 0, 1)
        }
        guard let v = Double(t), v.isFinite else { return nil }
        return clamp(v, 0, 1)
    }

    private static func parseHex(_ hex: String) -> RGBAColor? {
        let chars = Array(hex.utf8)
        func nib(_ c: UInt8) -> Int? {
            switch c {
            case 48...57: Int(c - 48)
            case 97...102: Int(c - 87)
            default: nil
            }
        }
        switch chars.count {
        case 3:
            guard let r = nib(chars[0]), let g = nib(chars[1]), let b = nib(chars[2]) else { return nil }
            return RGBAColor(r: Double(r * 17) / 255, g: Double(g * 17) / 255, b: Double(b * 17) / 255)
        case 4:
            guard let r = nib(chars[0]), let g = nib(chars[1]), let b = nib(chars[2]), let a = nib(chars[3]) else { return nil }
            return RGBAColor(r: Double(r * 17) / 255, g: Double(g * 17) / 255, b: Double(b * 17) / 255, a: Double(a * 17) / 255)
        case 6:
            guard let r1 = nib(chars[0]), let r2 = nib(chars[1]),
                  let g1 = nib(chars[2]), let g2 = nib(chars[3]),
                  let b1 = nib(chars[4]), let b2 = nib(chars[5]) else { return nil }
            return RGBAColor(r: Double(r1 * 16 + r2) / 255, g: Double(g1 * 16 + g2) / 255, b: Double(b1 * 16 + b2) / 255)
        case 8:
            guard let r1 = nib(chars[0]), let r2 = nib(chars[1]),
                  let g1 = nib(chars[2]), let g2 = nib(chars[3]),
                  let b1 = nib(chars[4]), let b2 = nib(chars[5]),
                  let a1 = nib(chars[6]), let a2 = nib(chars[7]) else { return nil }
            return RGBAColor(
                r: Double(r1 * 16 + r2) / 255,
                g: Double(g1 * 16 + g2) / 255,
                b: Double(b1 * 16 + b2) / 255,
                a: Double(a1 * 16 + a2) / 255
            )
        default:
            return nil
        }
    }

    /// Splits CSS functional arguments supporting both comma syntax (`r, g, b, a`) and CSS4 space/slash syntax (`r g b / a`).
    private static func splitColorArgs(_ body: String) -> (channels: [String], alpha: String?) {
        if body.contains(",") {
            let parts = body.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            if parts.count == 4 {
                return (Array(parts[0..<3]), parts[3])
            }
            return (parts, nil)
        }
        let slashParts = body.split(separator: "/", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let channels = slashParts[0].split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let alpha = slashParts.count > 1 ? slashParts[1] : nil
        return (channels, alpha)
    }

    private static func parseRGBComponent(_ token: String) -> Double? {
        if token.hasSuffix("%") {
            guard let v = Double(token.dropLast()) else { return nil }
            return clamp(v / 100.0, 0, 1)
        }
        guard let v = Double(token) else { return nil }
        return clamp(v / 255.0, 0, 1)
    }

    private static func parseAlpha(_ token: String?) -> Double? {
        guard let token else { return 1 }
        if token.hasSuffix("%") {
            guard let v = Double(token.dropLast()) else { return nil }
            return clamp(v / 100.0, 0, 1)
        }
        guard let v = Double(token) else { return nil }
        return clamp(v, 0, 1)
    }

    private static func parseRGBFunction(_ body: String) -> RGBAColor? {
        let (ch, alphaStr) = splitColorArgs(body)
        guard ch.count == 3,
              let r = parseRGBComponent(ch[0]),
              let g = parseRGBComponent(ch[1]),
              let b = parseRGBComponent(ch[2]),
              let a = parseAlpha(alphaStr) else { return nil }
        return RGBAColor(r: r, g: g, b: b, a: a)
    }

    private static func parseHueDegrees(_ token: String) -> Double? {
        if token.hasSuffix("deg") { return Double(token.dropLast(3)) }
        if token.hasSuffix("grad") { return Double(token.dropLast(4)).map { $0 * 0.9 } }
        if token.hasSuffix("rad") { return Double(token.dropLast(3)).map { $0 * 180.0 / .pi } }
        if token.hasSuffix("turn") { return Double(token.dropLast(4)).map { $0 * 360.0 } }
        return Double(token)
    }

    private static func parsePercent(_ token: String) -> Double? {
        let stripped = token.hasSuffix("%") ? String(token.dropLast()) : token
        guard let v = Double(stripped) else { return nil }
        return clamp(v / 100.0, 0, 1)
    }

    private static func parseHSLFunction(_ body: String) -> RGBAColor? {
        let (ch, alphaStr) = splitColorArgs(body)
        guard ch.count == 3,
              let rawH = parseHueDegrees(ch[0]),
              let s = parsePercent(ch[1]),
              let l = parsePercent(ch[2]),
              let a = parseAlpha(alphaStr) else { return nil }

        let h = ((rawH.truncatingRemainder(dividingBy: 360)) + 360).truncatingRemainder(dividingBy: 360) / 360.0
        if s == 0 {
            return RGBAColor(r: l, g: l, b: l, a: a)
        }
        let q = l < 0.5 ? l * (1 + s) : l + s - l * s
        let p = 2 * l - q
        func hue2rgb(_ tIn: Double) -> Double {
            var t = tIn
            if t < 0 { t += 1 }
            if t > 1 { t -= 1 }
            if t < 1.0 / 6.0 { return p + (q - p) * 6 * t }
            if t < 0.5 { return q }
            if t < 2.0 / 3.0 { return p + (q - p) * (2.0 / 3.0 - t) * 6 }
            return p
        }
        return RGBAColor(r: hue2rgb(h + 1.0 / 3.0), g: hue2rgb(h), b: hue2rgb(h - 1.0 / 3.0), a: a)
    }

    // MARK: - Blend modes

    static func parseBlendMode(_ raw: String) -> BlendMode? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "normal": .normal
        case "darken": .darken
        case "multiply": .multiply
        case "color-burn": .colorBurn
        case "lighten": .lighten
        case "screen": .screen
        case "color-dodge": .colorDodge
        case "overlay": .overlay
        case "soft-light": .softLight
        case "hard-light": .hardLight
        case "difference": .difference
        case "exclusion": .exclusion
        case "hue": .hue
        case "saturation": .saturation
        case "color": .color
        case "luminosity": .luminosity
        default: nil
        }
    }

    static func cssBlendMode(_ mode: BlendMode) -> String {
        switch mode {
        case .normal: "normal"
        case .darken: "darken"
        case .multiply: "multiply"
        case .colorBurn: "color-burn"
        case .lighten: "lighten"
        case .screen: "screen"
        case .colorDodge: "color-dodge"
        case .overlay: "overlay"
        case .softLight: "soft-light"
        case .hardLight: "hard-light"
        case .difference: "difference"
        case .exclusion: "exclusion"
        case .hue: "hue"
        case .saturation: "saturation"
        case .color: "color"
        case .luminosity: "luminosity"
        }
    }

    // MARK: - Complete SVG 1.1 / CSS Color 4 named colors (148 keywords)

    static let namedColors: [String: UInt32] = [
        "aliceblue": 0xF0F8FF, "antiquewhite": 0xFAEBD7, "aqua": 0x00FFFF, "aquamarine": 0x7FFFD4,
        "azure": 0xF0FFFF, "beige": 0xF5F5DC, "bisque": 0xFFE4C4, "black": 0x000000,
        "blanchedalmond": 0xFFEBCD, "blue": 0x0000FF, "blueviolet": 0x8A2BE2, "brown": 0xA52A2A,
        "burlywood": 0xDEB887, "cadetblue": 0x5F9EA0, "chartreuse": 0x7FFF00, "chocolate": 0xD2691E,
        "coral": 0xFF7F50, "cornflowerblue": 0x6495ED, "cornsilk": 0xFFF8DC, "crimson": 0xDC143C,
        "cyan": 0x00FFFF, "darkblue": 0x00008B, "darkcyan": 0x008B8B, "darkgoldenrod": 0xB8860B,
        "darkgray": 0xA9A9A9, "darkgreen": 0x006400, "darkgrey": 0xA9A9A9, "darkkhaki": 0xBDB76B,
        "darkmagenta": 0x8B008B, "darkolivegreen": 0x556B2F, "darkorange": 0xFF8C00, "darkorchid": 0x9932CC,
        "darkred": 0x8B0000, "darksalmon": 0xE9967A, "darkseagreen": 0x8FBC8F, "darkslateblue": 0x483D8B,
        "darkslategray": 0x2F4F4F, "darkslategrey": 0x2F4F4F, "darkturquoise": 0x00CED1, "darkviolet": 0x9400D3,
        "deeppink": 0xFF1493, "deepskyblue": 0x00BFFF, "dimgray": 0x696969, "dimgrey": 0x696969,
        "dodgerblue": 0x1E90FF, "firebrick": 0xB22222, "floralwhite": 0xFFFAF0, "forestgreen": 0x228B22,
        "fuchsia": 0xFF00FF, "gainsboro": 0xDCDCDC, "ghostwhite": 0xF8F8FF, "gold": 0xFFD700,
        "goldenrod": 0xDAA520, "gray": 0x808080, "green": 0x008000, "greenyellow": 0xADFF2F,
        "grey": 0x808080, "honeydew": 0xF0FFF0, "hotpink": 0xFF69B4, "indianred": 0xCD5C5C,
        "indigo": 0x4B0082, "ivory": 0xFFFFF0, "khaki": 0xF0E68C, "lavender": 0xE6E6FA,
        "lavenderblush": 0xFFF0F5, "lawngreen": 0x7CFC00, "lemonchiffon": 0xFFFACD, "lightblue": 0xADD8E6,
        "lightcoral": 0xF08080, "lightcyan": 0xE0FFFF, "lightgoldenrodyellow": 0xFAFAD2, "lightgray": 0xD3D3D3,
        "lightgreen": 0x90EE90, "lightgrey": 0xD3D3D3, "lightpink": 0xFFB6C1, "lightsalmon": 0xFFA07A,
        "lightseagreen": 0x20B2AA, "lightskyblue": 0x87CEFA, "lightslategray": 0x778899, "lightslategrey": 0x778899,
        "lightsteelblue": 0xB0C4DE, "lightyellow": 0xFFFFE0, "lime": 0x00FF00, "limegreen": 0x32CD32,
        "linen": 0xFAF0E6, "magenta": 0xFF00FF, "maroon": 0x800000, "mediumaquamarine": 0x66CDAA,
        "mediumblue": 0x0000CD, "mediumorchid": 0xBA55D3, "mediumpurple": 0x9370DB, "mediumseagreen": 0x3CB371,
        "mediumslateblue": 0x7B68EE, "mediumspringgreen": 0x00FA9A, "mediumturquoise": 0x48D1CC, "mediumvioletred": 0xC71585,
        "midnightblue": 0x191970, "mintcream": 0xF5FFFA, "mistyrose": 0xFFE4E1, "moccasin": 0xFFE4B5,
        "navajowhite": 0xFFDEAD, "navy": 0x000080, "oldlace": 0xFDF5E6, "olive": 0x808000,
        "olivedrab": 0x6B8E23, "orange": 0xFFA500, "orangered": 0xFF4500, "orchid": 0xDA70D6,
        "palegoldenrod": 0xEEE8AA, "palegreen": 0x98FB98, "paleturquoise": 0xAFEEEE, "palevioletred": 0xDB7093,
        "papayawhip": 0xFFEFD5, "peachpuff": 0xFFDAB9, "peru": 0xCD853F, "pink": 0xFFC0CB,
        "plum": 0xDDA0DD, "powderblue": 0xB0E0E6, "purple": 0x800080, "rebeccapurple": 0x663399,
        "red": 0xFF0000, "rosybrown": 0xBC8F8F, "royalblue": 0x4169E1, "saddlebrown": 0x8B4513,
        "salmon": 0xFA8072, "sandybrown": 0xF4A460, "seagreen": 0x2E8B57, "seashell": 0xFFF5EE,
        "sienna": 0xA0522D, "silver": 0xC0C0C0, "skyblue": 0x87CEEB, "slateblue": 0x6A5ACD,
        "slategray": 0x708090, "slategrey": 0x708090, "snow": 0xFFFAFA, "springgreen": 0x00FF7F,
        "steelblue": 0x4682B4, "tan": 0xD2B48C, "teal": 0x008080, "thistle": 0xD8BFD8,
        "tomato": 0xFF6347, "turquoise": 0x40E0D0, "violet": 0xEE82EE, "wheat": 0xF5DEB3,
        "white": 0xFFFFFF, "whitesmoke": 0xF5F5F5, "yellow": 0xFFFF00, "yellowgreen": 0x9ACD32,
    ]
}
