// Canvas chrome colours and sizes. The renderer draws artwork, selection and guides from `CanvasAppearance`,
// which is resolved here from the Aurora theme for the view's light or dark appearance. Rulers and the HUD are
// chrome and use Theme tokens directly.
import AppKit
import VectaCore
import VectaRender

@MainActor
enum CanvasStyle {
    // MARK: Renderer colours

    /// The renderer's colours for `appearance`: the pasteboard is the theme's recessed stage, artboard edges and
    /// labels follow the theme's lines and muted text, and selection uses the accent.
    static func canvasAppearance(for appearance: NSAppearance) -> CanvasAppearance {
        var out = CanvasAppearance()
        appearance.performAsCurrentDrawingAppearance {
            let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            out = CanvasAppearance(
                pasteboard: rgba(Theme.NS.stage),
                artboardBorder: rgba(Theme.NS.lineStrong),
                artboardLabel: rgba(Theme.NS.muted),
                accent: rgba(Theme.NS.accent),
                // Guides: a cyan distinct from the accent so they aren't read as selection; smart guides magenta.
                guide: dark ? RGBAColor(hex: 0x3FD2D8) : RGBAColor(hex: 0x00A6B2),
                smartGuide: dark ? RGBAColor(hex: 0xFF5FD9) : RGBAColor(hex: 0xE0179C),
                grid: rgba(Theme.NS.lineStrong).withAlpha(dark ? 0.55 : 0.7),
                isDark: dark)
        }
        return out
    }

    /// A dynamic colour resolved against the current drawing appearance, as sRGB.
    static func rgba(_ color: NSColor) -> RGBAColor {
        guard let c = color.usingColorSpace(.sRGB) else { return RGBAColor(white: 0.5) }
        return RGBAColor(r: Double(c.redComponent), g: Double(c.greenComponent), b: Double(c.blueComponent),
                         a: Double(c.alphaComponent))
    }

    // MARK: Rulers

    static let rulerThickness: CGFloat = 18
    static var rulerBackground: NSColor { Theme.NS.surface }
    static var rulerTick: NSColor { Theme.NS.muted }
    static var rulerEdge: NSColor { Theme.NS.line }
    static var rulerPointer: NSColor { Theme.NS.accent }
    static let rulerFont = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .regular)

    /// How close (view points) the pointer must be to grab a guide.
    static let guideHitSlop: CGFloat = 3
    /// Hit radius (view points) for picking an object under the pointer (context menu).
    static let pickTolerance: Double = 3
}

/// Aurora's ease-out curve, cubic-bezier(0.2, 0, 0, 1), evaluated for scripted animations.
enum AuroraEase {
    static func value(at t: Double) -> Double {
        let t = min(max(t, 0), 1)
        func x(_ u: Double) -> Double { 3 * (1 - u) * (1 - u) * u * 0.2 + u * u * u }
        func y(_ u: Double) -> Double { 3 * (1 - u) * u * u + u * u * u }
        var lo = 0.0, hi = 1.0, u = t
        for _ in 0..<24 {
            u = (lo + hi) / 2
            if x(u) < t { lo = u } else { hi = u }
        }
        return y(u)
    }
}
