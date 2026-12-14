import Foundation

/// Why the colour engine could not load a profile or convert a colour. Messages are written for the user.
public enum ColorEngineError: LocalizedError, Sendable, Equatable {
    /// The bytes are not a usable ICC profile; `reason` says what is wrong with them.
    case invalidProfile(reason: String)
    /// A valid profile of the wrong kind, such as an RGB profile offered as the CMYK press condition.
    case wrongColorModel(expected: ProfileColorModel, found: ProfileColorModel)
    /// The profile file could not be read.
    case unreadableFile(path: String, reason: String)
    /// macOS did not provide one of its built-in profiles.
    case unavailableStandardProfile(String)
    /// ColorSync could not build a conversion between two profiles.
    case transformUnavailable(source: String, destination: String)
    /// ColorSync refused to convert colour data, or the data had the wrong number of components.
    case conversionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidProfile(let reason): "This is not a usable ICC colour profile: \(reason)"
        case .wrongColorModel(let expected, let found):
            "Choose \(expected.article) \(expected.displayName) profile. This one is for \(found.displayName) colour."
        case .unreadableFile(let path, let reason): "The profile “\((path as NSString).lastPathComponent)” could not be read: \(reason)"
        case .unavailableStandardProfile(let name): "macOS did not provide the built-in profile “\(name)”."
        case .transformUnavailable(let source, let destination):
            "ColorSync could not convert from “\(source)” to “\(destination)”."
        case .conversionFailed(let detail): "ColorSync could not convert the colours: \(detail)"
        }
    }
}
