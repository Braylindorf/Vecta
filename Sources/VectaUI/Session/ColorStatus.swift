// What the interface says about how colour is evaluated: the document's conversions (Document Color), the
// canvas display when it cannot use its normal path, and Proof Colors progress (status bar). The words are for a
// print designer; the engine's own reasons are kept for help text.
import VectaCore
import VectaRender

/// What the canvas last reported about colour. The canvas writes it only when a value changes, so views may
/// observe it (`SessionShell.canvasColor`).
public struct CanvasColorStatus: Equatable, Sendable {
    public enum Display: Equatable, Sendable {
        /// Tagged with the working space, or converted by the engine on the GPU.
        case standard
        /// Converted by the engine on the CPU.
        case engineWithoutGPU(reason: String)
        /// Converted by the system's colour management.
        case system(reason: String)
    }

    public enum Proof: Equatable, Sendable {
        case idle, preparing, failed(reason: String)
    }

    public var display = Display.standard
    public var proof = Proof.idle

    public init() {}

    init(route: CanvasPresentation.Route?, proof state: CanvasRenderer.ProofState) {
        display = switch route {
        case .ownedCPU(let reason)?: .engineWithoutGPU(reason: reason)
        case .colorSyncFallback(let reason)?: .system(reason: reason)
        case .tagged?, .ownedMetal?, nil: .standard
        }
        proof = switch state {
        case .preparing, .preparingImages: .preparing
        case .failed(let reason): .failed(reason: reason)
        case .off, .ready: .idle
        }
    }
}

/// One line of colour status: a short label and value, with the full explanation as help.
struct ColorStatusLine: Equatable {
    var label: String
    var value: String
    var help: String
}

enum ColorStatusText {
    /// The document's separation and preview conversions in one line.
    /// `routes` pairs each conversion with why the system runs it (nil when Vecta's engine does).
    static func conversions(_ routes: [(operation: ColorConversionPurpose, systemReason: String?)]) -> ColorStatusLine {
        let separation = routes.contains { $0.operation == .separation && $0.systemReason != nil }
        let preview = routes.contains { $0.operation == .preview && $0.systemReason != nil }
        let reasons = routes.compactMap(\.systemReason).filter { !$0.isEmpty }
        let because = reasons.isEmpty ? ""
            : " Vecta’s engine can’t read part of a profile here (\(Set(reasons).sorted().joined(separator: "; ")))."
        switch (separation, preview) {
        case (false, false):
            return ColorStatusLine(label: "Conversions", value: "Vecta engine",
                                   help: "Separations and ink previews are calculated by Vecta’s color engine.")
        case (true, false):
            return ColorStatusLine(label: "Separations", value: "System color management",
                                   help: "RGB colors are separated into inks by macOS color management." + because
                                       + " Ink previews use Vecta’s color engine.")
        case (false, true):
            return ColorStatusLine(label: "Ink Previews", value: "System color management",
                                   help: "Ink previews are calculated by macOS color management." + because
                                       + " Separations use Vecta’s color engine.")
        case (true, true):
            return ColorStatusLine(label: "Conversions", value: "System color management",
                                   help: "Separations and ink previews are calculated by macOS color management." + because)
        }
    }

    /// The canvas display line, or nil when the canvas shows the working space the normal way.
    static func canvas(_ display: CanvasColorStatus.Display) -> ColorStatusLine? {
        switch display {
        case .standard:
            return nil
        case .engineWithoutGPU(let reason):
            return ColorStatusLine(label: "Canvas", value: "Vecta engine, slower drawing",
                                   help: "The canvas shows exact colors from Vecta’s engine, but this RGB profile is "
                                       + "converted without graphics acceleration, so redrawing is slower (\(reason)).")
        case .system(let reason):
            return ColorStatusLine(label: "Canvas", value: "System color management",
                                   help: "The canvas shows this RGB profile through macOS color management because "
                                       + "Vecta’s engine can’t read part of it (\(reason)).")
        }
    }

    /// The status bar's Proof Colors text, or nil when there is nothing to say.
    static func proof(_ proof: CanvasColorStatus.Proof) -> (text: String, help: String)? {
        switch proof {
        case .idle: nil
        case .preparing: ("Preparing proof…", "The canvas shows a temporary picture until the press proof is ready.")
        case .failed(let reason): ("Proof Colors couldn’t be shown.", reason)
        }
    }
}

extension ColorEngine {
    /// The routes as the status line reads them.
    var statusRoutes: [(operation: ColorConversionPurpose, systemReason: String?)] {
        routes.map { ($0.operation, $0.systemReason) }
    }
}
