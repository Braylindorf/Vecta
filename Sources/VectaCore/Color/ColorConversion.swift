import PrismColorApple
import PrismColorCore

/// A cached transform between two ICC profiles.
public typealias ColorConversion = PrismColorApple.ColorConversion

/// The document operation that selects an ICC transform's numerical options.
public enum ColorConversionPurpose: Sendable {
    case separation, preview, profileConversion, svgExport, lab, gamutSeparation, gamutPreview

    func intent(for requested: RenderingIntent) -> RenderingIntent {
        switch self {
        case .preview: requested == .absoluteColorimetric ? .absoluteColorimetric : .relativeColorimetric
        case .gamutSeparation, .gamutPreview, .lab: .relativeColorimetric
        default: requested
        }
    }

    /// Exact additive white represents unprinted stock except when simulating the paper.
    static func separationPaperWhite(for intent: RenderingIntent, nonAbsolute: PaperWhiteMode = .zeroInk) -> PaperWhiteMode {
        intent == .absoluteColorimetric ? .profile : nonAbsolute
    }

    func options(intent requested: RenderingIntent, blackPointCompensation: Bool) -> ConversionOptions {
        let intent = intent(for: requested)
        let engineIntent: PrismColorCore.RenderingIntent = switch intent {
        case .perceptual: .perceptual
        case .relativeColorimetric: .relativeColorimetric
        case .saturation: .saturation
        case .absoluteColorimetric: .absoluteColorimetric
        }
        return ConversionOptions(intent: engineIntent, blackPoint: self != .lab && blackPointCompensation ? .iso18619 : .off,
                                 policy: .prismV1,
                                 paperWhite: self == .separation ? Self.separationPaperWhite(for: intent) : .profile)
    }
}

/// The actual backend and effective options for one document conversion.
public struct ColorConversionSummary: Equatable, Sendable {
    public let operation: ColorConversionPurpose
    public let sourceName: String
    public let destinationName: String
    public let options: ConversionOptions
    public let route: ConversionRoute
}

public extension ColorConversion {
    /// Whether the document requested compensation, including for absolute colorimetric intent.
    var blackPointCompensation: Bool { options.blackPoint != .off }

    /// Builds the transform for a document operation, applying its intent and paper treatment.
    static func make(from source: ResolvedProfile, to destination: ResolvedProfile, purpose: ColorConversionPurpose,
                     intent: RenderingIntent, blackPointCompensation: Bool) throws -> ColorConversion {
        try make(from: source.apple, to: destination.apple,
                 options: purpose.options(intent: intent, blackPointCompensation: blackPointCompensation))
    }

    /// Builds a transform from the endpoints and the requested intent and compensation.
    static func make(from source: ResolvedProfile, to destination: ResolvedProfile, intent: RenderingIntent,
                     blackPointCompensation: Bool) throws -> ColorConversion {
        let purpose: ColorConversionPurpose = switch (source.colorModel, destination.colorModel) {
        case (.rgb, .cmyk): .separation
        case (_, .lab), (.lab, _): .lab
        default: .profileConversion
        }
        return try make(from: source, to: destination, purpose: purpose, intent: intent, blackPointCompensation: blackPointCompensation)
    }
}
