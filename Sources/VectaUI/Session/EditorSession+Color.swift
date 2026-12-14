// OWNER: lead (contract). The session's colour entry points. Panels, menus and tools change document colour
// through these so ink values and their previews never drift apart.
import VectaCore

public extension EditorSession {
    /// The colour engine for the document's current colour settings. Engines are cheap: the expensive
    /// ColorSync transforms behind them are cached per profile pair.
    func colorEngine() -> ColorEngine? { try? ColorEngine(settings: document.colorSettings) }

    var colorMode: DocumentColorMode { document.colorSettings.mode }

    /// A colour picked in RGB, as this document should store it: separated into inks in a CMYK document,
    /// unchanged in an RGB one.
    func documentColor(_ rgb: RGBAColor) -> RGBAColor {
        guard let engine = colorEngine(), let converted = try? engine.documentColor(rgb) else { return rgb }
        return converted
    }

    /// A process colour with a fresh preview, or nil when the document's profiles cannot be used.
    func inkColor(cyan: Double, magenta: Double, yellow: Double, black: Double, alpha: Double = 1) -> RGBAColor? {
        try? colorEngine()?.cmyk(cyan: cyan, magenta: magenta, yellow: yellow, black: black, alpha: alpha)
    }

    /// Converts every colour in the document to the other mode as one undo step. Returns false, with a
    /// message, when the conversion fails.
    @discardableResult
    func convertColorMode(to mode: DocumentColorMode) -> Bool {
        guard mode != colorMode else { return false }
        do {
            let converted = mode == .cmyk ? try document.convertedToCMYK() : document.convertedToRGB()
            return perform(mode == .cmyk ? "Convert to CMYK" : "Convert to RGB") { doc, _ in doc = converted; return true }
        } catch {
            showMessage(error.localizedDescription)
            return false
        }
    }

    /// Assigns new colour settings (profiles, intent) without changing any ink values, refreshing every
    /// preview, as one undo step.
    @discardableResult
    func assignColorSettings(_ settings: ColorSettings) -> Bool {
        guard settings != document.colorSettings else { return false }
        do {
            let assigned = try document.assigningColorSettings(settings)
            return perform("Assign Profile") { doc, _ in doc = assigned; return true }
        } catch {
            showMessage(error.localizedDescription)
            return false
        }
    }
}
