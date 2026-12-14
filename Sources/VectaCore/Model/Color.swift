// OWNER: lead (contract). Persisted: keep field names and raw values; add freely.
import CoreGraphics
import Foundation

/// The ink values a colour was specified in, kept exactly so print output carries them untouched: 100% K
/// text stays 0/0/0/100 and never becomes a four-colour black. All amounts are 0…1.
public enum InkComponents: Sendable, Hashable, Codable {
    /// Process inks in the document's CMYK profile.
    case cmyk(c: Double, m: Double, y: Double, k: Double)
    /// Black ink only: 0 is paper, 1 is solid black.
    case gray(k: Double)
    /// A named spot ink at `tint`, with the process recipe that stands in for it at full strength.
    case spot(name: String, tint: Double, c: Double, m: Double, y: Double, k: Double)

    /// The process recipe this colour prints with when spot inks are converted (tint applied).
    public var process: (c: Double, m: Double, y: Double, k: Double) {
        switch self {
        case .cmyk(let c, let m, let y, let k): (c, m, y, k)
        case .gray(let k): (0, 0, 0, k)
        case .spot(_, let tint, let c, let m, let y, let k): (c * tint, m * tint, y * tint, k * tint)
        }
    }
}

/// A colour with straight (non-premultiplied) alpha. Components are 0…1.
///
/// `r`, `g`, `b` are always present and are what the screen shows, in the document's RGB working space
/// (sRGB by default). When `inks` is set the colour is defined by those ink values and `r`, `g`, `b` are only
/// their preview through the document's CMYK profile: change them together, through the colour engine
/// (`ColorEngine`), never one without the other.
public struct RGBAColor: Sendable, Hashable, Codable {
    public var r, g, b, a: Double
    /// Native ink values; nil for a colour defined in RGB.
    public var inks: InkComponents?
    public init(r: Double, g: Double, b: Double, a: Double = 1) { self.r = r; self.g = g; self.b = b; self.a = a }
    /// A colour defined by ink values, with the RGB preview the colour engine computed for them.
    public init(inks: InkComponents, preview: RGBAColor, a: Double = 1) {
        r = preview.r; g = preview.g; b = preview.b; self.a = a; self.inks = inks
    }
    public init(white: Double, a: Double = 1) { r = white; g = white; b = white; self.a = a }
    /// 0xRRGGBB.
    public init(hex: UInt32, a: Double = 1) {
        r = Double((hex >> 16) & 0xFF) / 255; g = Double((hex >> 8) & 0xFF) / 255; b = Double(hex & 0xFF) / 255
        self.a = a
    }

    public static let black = RGBAColor(white: 0)
    public static let white = RGBAColor(white: 1)
    public static let clear = RGBAColor(r: 0, g: 0, b: 0, a: 0)

    public func withAlpha(_ alpha: Double) -> RGBAColor { var c = self; c.a = alpha; return c }
    public var cgColor: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
    /// "#RRGGBB" (alpha is not included).
    public var hexString: String {
        func byte(_ v: Double) -> Int { Int((clamp(v, 0, 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(r), byte(g), byte(b))
    }
    /// Linear blend towards `other`. Two process colours blend ink by ink, so a gradient between them stays
    /// in ink values; the RGB preview of the result is then only approximate until the colour engine refreshes it.
    public func mixed(with other: RGBAColor, _ t: Double) -> RGBAColor {
        var out = RGBAColor(r: r + (other.r - r) * t, g: g + (other.g - g) * t, b: b + (other.b - b) * t, a: a + (other.a - a) * t)
        if let x = inks, let y = other.inks {
            if case .spot(let name, let tintA, let c, let m, let yy, let k) = x, case .spot(let nameB, let tintB, _, _, _, _) = y, name == nameB {
                out.inks = .spot(name: name, tint: tintA + (tintB - tintA) * t, c: c, m: m, y: yy, k: k)
            } else {
                let p = x.process, q = y.process
                out.inks = .cmyk(c: p.c + (q.c - p.c) * t, m: p.m + (q.m - p.m) * t, y: p.y + (q.y - p.y) * t, k: p.k + (q.k - p.k) * t)
            }
        }
        return out
    }
}

/// An ICC colour profile: one of the standard ones macOS provides, or the bytes of a profile file.
public struct ColorProfile: Sendable, Hashable, Codable {
    public enum Standard: String, Sendable, Codable, CaseIterable { case sRGB, displayP3, adobeRGB, genericCMYK }
    /// The profile's own description ("Coated FOGRA39 (ISO 12647-2:2004)").
    public var name: String
    public var standard: Standard?
    /// The original ICC file bytes, private tags included, for a profile that is not a standard one.
    public var iccData: Data?

    public init(_ standard: Standard) {
        self.standard = standard
        name = switch standard {
        case .sRGB: "sRGB IEC61966-2.1"
        case .displayP3: "Display P3"
        case .adobeRGB: "Adobe RGB (1998)"
        case .genericCMYK: "Generic CMYK Profile"
        }
    }
    public init(name: String, iccData: Data) { self.name = name; self.iccData = iccData }

    public static let sRGB = ColorProfile(.sRGB)
    public static let genericCMYK = ColorProfile(.genericCMYK)
}

public enum DocumentColorMode: String, Sendable, Codable, CaseIterable { case rgb, cmyk }
public enum RenderingIntent: String, Sendable, Codable, CaseIterable { case perceptual, relativeColorimetric, saturation, absoluteColorimetric }

/// How a document's colours are defined and converted. Persisted with the document.
public struct ColorSettings: Sendable, Hashable, Codable {
    /// CMYK documents are for print: new colours are ink values and the canvas shows a press proof.
    public var mode: DocumentColorMode
    /// The space RGB colours are in.
    public var rgbProfile: ColorProfile
    /// The press condition ink values are meant for.
    public var cmykProfile: ColorProfile
    public var intent: RenderingIntent
    public var blackPointCompensation: Bool

    public init(mode: DocumentColorMode = .rgb, rgbProfile: ColorProfile = .sRGB, cmykProfile: ColorProfile = .genericCMYK,
                intent: RenderingIntent = .relativeColorimetric, blackPointCompensation: Bool = true) {
        self.mode = mode; self.rgbProfile = rgbProfile; self.cmykProfile = cmykProfile
        self.intent = intent; self.blackPointCompensation = blackPointCompensation
    }
}

/// Compositing mode of an object, fill or stroke against what is beneath it. Raw values are persisted.
public enum BlendMode: String, Sendable, Codable, CaseIterable {
    case normal, darken, multiply, colorBurn, lighten, screen, colorDodge, overlay, softLight, hardLight
    case difference, exclusion, hue, saturation, color, luminosity

    public var cgBlendMode: CGBlendMode {
        switch self {
        case .normal: .normal
        case .darken: .darken
        case .multiply: .multiply
        case .colorBurn: .colorBurn
        case .lighten: .lighten
        case .screen: .screen
        case .colorDodge: .colorDodge
        case .overlay: .overlay
        case .softLight: .softLight
        case .hardLight: .hardLight
        case .difference: .difference
        case .exclusion: .exclusion
        case .hue: .hue
        case .saturation: .saturation
        case .color: .color
        case .luminosity: .luminosity
        }
    }

    /// Stable index used by shaders. Never renumber.
    public var shaderIndex: Int { Self.allCases.firstIndex(of: self) ?? 0 }
}
