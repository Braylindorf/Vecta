import PrismColorApple
import Foundation

/// An installed device or working-space profile, including vendor-managed Adobe profile folders.
public struct InstalledProfile: Sendable, Hashable, Identifiable {
    /// The profile's localized description, for pickers.
    public var name: String
    public var url: URL
    public var colorModel: ProfileColorModel
    public var deviceClass: ProfileDeviceClass
    public var id: URL { url }

    /// Reads and validates the file. The result keeps the file's bytes exactly.
    public func load() throws -> ColorProfile { try ColorProfile.load(contentsOf: url, as: colorModel) }

    /// Installed profiles sorted by name. Discovery can wait for ColorSync and should run off the main thread.
    public static func all(_ model: ProfileColorModel? = nil) -> [InstalledProfile] {
        PrismColorApple.InstalledProfile.all(model).map {
            InstalledProfile(name: $0.name, url: $0.url, colorModel: $0.colorModel, deviceClass: $0.deviceClass)
        }
    }
}
