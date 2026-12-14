import CoreGraphics
import Foundation
import ImageIO

/// The colour model of a placed image's pixels, from its file.
public enum ImageColorModel: String, Sendable, Hashable, CaseIterable {
    case rgb, cmyk, gray, lab, unknown
}

/// What a placed image's file says about its colour.
public struct ImageColorInfo: Sendable, Hashable {
    public var model: ImageColorModel
    /// The embedded ICC profile's description, or nil when the file has none (it is then assumed to be in the
    /// document's working space of its model).
    public var profileName: String?
    /// The embedded profile, its bytes exactly as in the file; nil when there is none or it cannot be read.
    public var embeddedProfile: ColorProfile?
    public var bitsPerComponent: Int?
    public var hasAlpha: Bool

    public init(model: ImageColorModel, profileName: String?, embeddedProfile: ColorProfile?, bitsPerComponent: Int?, hasAlpha: Bool) {
        self.model = model; self.profileName = profileName; self.embeddedProfile = embeddedProfile
        self.bitsPerComponent = bitsPerComponent; self.hasAlpha = hasAlpha
    }

    /// True for CMYK images, whose pixels are ink values.
    public var isCMYK: Bool { model == .cmyk }
}

public extension ImageAsset {
    /// The image's colour model and embedded profile, read from the file's ImageIO properties without decoding
    /// pixels.
    var colorInfo: ImageColorInfo {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return ImageColorInfo(model: .unknown, profileName: nil, embeddedProfile: nil, bitsPerComponent: nil, hasAlpha: false)
        }
        let models: [String: ImageColorModel] = [
            kCGImagePropertyColorModelRGB as String: .rgb, kCGImagePropertyColorModelCMYK as String: .cmyk,
            kCGImagePropertyColorModelGray as String: .gray, kCGImagePropertyColorModelLab as String: .lab,
        ]
        var model = (props[kCGImagePropertyColorModel] as? String).flatMap { models[$0] } ?? .unknown
        let profileName = props[kCGImagePropertyProfileName] as? String
        var embedded: ColorProfile?
        // Creating the image reads the header and colour space; pixels are decoded only when drawn.
        if let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary),
           let space = image.colorSpace {
            if model == .unknown {
                model = switch space.model {
                case .rgb, .indexed: .rgb
                case .cmyk: .cmyk
                case .monochrome: .gray
                case .lab: .lab
                default: .unknown
                }
            }
            if let profileName, let icc = space.copyICCData() as Data? {
                embedded = ColorProfile(name: profileName, iccData: icc)
            }
        }
        return ImageColorInfo(model: model, profileName: profileName, embeddedProfile: embedded,
                              bitsPerComponent: props[kCGImagePropertyDepth] as? Int,
                              hasAlpha: props[kCGImagePropertyHasAlpha] as? Bool ?? false)
    }
}
