@preconcurrency import ColorSync
import CoreGraphics
import Foundation
import PrismColorApple
import PrismColorCore
import Synchronization

/// The device values described by an ICC profile.
public typealias ProfileColorModel = PrismColorCore.ProfileColorModel
/// The ICC header’s device class.
public typealias ProfileDeviceClass = PrismColorCore.ProfileDeviceClass

extension ProfileColorModel {
    var article: String { self == .rgb ? "an" : "a" }
}

/// A document profile resolved for conversion and drawing. Standard profiles keep their named drawing space.
public final class ResolvedProfile: Sendable, Hashable, CustomStringConvertible {
    let apple: AppleProfile
    public let source: ColorProfile
    /// ColorSync’s localized description, or the document fallback.
    public let name: String
    public let colorSpace: CGColorSpace
    public let deviceClass: ProfileDeviceClass
    /// The exact ICC payload, including private tags and trailing bytes.
    public var data: Data { apple.profile.bytes }
    /// SHA-256 of the complete ICC payload.
    public var digest: String { apple.digest }
    public var colorModel: ProfileColorModel { apple.colorModel }
    public var channelCount: Int { colorModel.channelCount ?? colorSpace.numberOfComponents }
    public var description: String { "\(name) (\(colorModel.displayName), \(deviceClass.rawValue))" }

    private init(source: ColorProfile, apple: AppleProfile, name: String, space: CGColorSpace, deviceClass: ProfileDeviceClass) {
        self.source = source
        self.apple = apple
        self.name = name
        self.colorSpace = space
        self.deviceClass = deviceClass
    }

    public static func == (a: ResolvedProfile, b: ResolvedProfile) -> Bool { a === b || a.digest == b.digest }
    public func hash(into hasher: inout Hasher) { hasher.combine(digest) }

    /// Check the document-facing header requirements before inspecting any tags.
    fileprivate static func validate(_ data: Data, expected: ProfileColorModel?) throws -> (apple: AppleProfile, name: String) {
        let minimumSize = 132
        guard data.count >= minimumSize else {
            throw ColorEngineError.invalidProfile(reason: "it is \(data.count) bytes, shorter than an ICC header.")
        }
        let header = [UInt8](data.prefix(128))
        func signature(_ offset: Int) -> String { String(decoding: header[offset..<offset + 4], as: UTF8.self) }
        let declaredSize = header[0..<4].reduce(0) { $0 << 8 | Int($1) }
        guard signature(36) == "acsp" else { throw ColorEngineError.invalidProfile(reason: "the ICC signature is missing.") }
        guard declaredSize >= minimumSize, declaredSize <= data.count else {
            throw ColorEngineError.invalidProfile(reason: "the header declares \(declaredSize) bytes but the file has \(data.count).")
        }
        let deviceClass = ProfileDeviceClass(rawValue: signature(12)) ?? .unknown
        guard deviceClass.describesColorSpace else {
            throw ColorEngineError.invalidProfile(reason: "it is a \(deviceClass == .unknown ? "“\(signature(12))”" : "\(deviceClass)") profile, not a device or colour space profile.")
        }
        let model = ProfileColorModel(iccSignature: signature(16))
        if let expected, model != expected { throw ColorEngineError.wrongColorModel(expected: expected, found: model) }
        let apple: AppleProfile
        do {
            apple = try AppleProfile(PrismColorCore.ICCProfile(bytes: data))
        } catch let error as ColorError {
            // PrismColor exposes framework failures as messages. Preserve Vecta's specific diagnostics
            // where the bridge identifies the failed check, and forward tag inspection details otherwise.
            if error.message == "CoreGraphics rejected the ICC profile." {
                throw ColorEngineError.invalidProfile(reason: "CoreGraphics could not make a colour space from it.")
            }
            if error.message.hasPrefix("Unsupported or inconsistent model:"), let space = CGColorSpace(iccData: data as CFData) {
                let contents: ProfileColorModel = switch space.model {
                case .rgb: .rgb
                case .cmyk: .cmyk
                case .monochrome: .gray
                case .lab: .lab
                default: .other
                }
                if model != contents {
                    throw ColorEngineError.invalidProfile(reason: "its header says \(model.displayName) but its contents are \(contents.displayName).")
                }
            }
            throw ColorEngineError.invalidProfile(reason: error.message)
        }
        guard model != .xyz else {
            throw ColorEngineError.invalidProfile(reason: "its header says XYZ but its contents are another.")
        }
        let name = apple.localizedDescription?.trimmingCharacters(in: .controlCharacters.union(.whitespaces)) ?? ""
        return (apple, name.isEmpty ? "Untitled Profile" : name)
    }

    // MARK: Resolution and cache

    private static let cache = Mutex<[ColorProfile: ResolvedProfile]>([:])
    private static let cacheLimit = 24

    static func resolve(_ profile: ColorProfile) throws -> ResolvedProfile {
        if let hit = cache.withLock({ $0[profile] }) { return hit }
        let made = try make(profile)
        return cache.withLock { cache in
            if let raced = cache[profile] { return raced }
            if cache.count >= cacheLimit { cache.removeAll(keepingCapacity: true) }
            cache[profile] = made
            return made
        }
    }

    private static func make(_ profile: ColorProfile) throws -> ResolvedProfile {
        if let standard = profile.standard {
            let spaceName: CFString = switch standard {
            case .sRGB: CGColorSpace.sRGB
            case .displayP3: CGColorSpace.displayP3
            case .adobeRGB: CGColorSpace.adobeRGB1998
            case .genericCMYK: CGColorSpace.genericCMYK
            }
            guard let space = CGColorSpace(name: spaceName), let bytes = space.copyICCData(),
                  let apple = try? AppleProfile(PrismColorCore.ICCProfile(bytes: bytes as Data))
            else { throw ColorEngineError.unavailableStandardProfile(profile.name) }
            return ResolvedProfile(source: profile, apple: apple, name: apple.localizedDescription ?? profile.name,
                                   space: space, deviceClass: .colorSpace)
        }
        guard let data = profile.iccData else {
            throw ColorEngineError.invalidProfile(reason: "“\(profile.name)” has neither a standard name nor ICC data.")
        }
        let (apple, name) = try validate(data, expected: nil)
        return ResolvedProfile(source: profile, apple: apple, name: name, space: apple.colorSpace,
                               deviceClass: apple.profile.deviceClass)
    }

    /// Internal D50 Lab endpoint. PrismColor resolves the named XYZ endpoint for neutral compensation itself.
    static let lab: ResolvedProfile? = {
        let name = kColorSyncGenericLabProfile.takeUnretainedValue()
        guard let apple = try? AppleProfile.colorSyncNamed(name) else { return nil }
        let source = ColorProfile(name: name as String, iccData: apple.profile.bytes)
        return ResolvedProfile(source: source, apple: apple, name: name as String, space: apple.colorSpace,
                               deviceClass: .colorSpace)
    }()
}

public extension ColorProfile {
    static let displayP3 = ColorProfile(.displayP3)
    static let adobeRGB = ColorProfile(.adobeRGB)

    /// The colour model this profile describes, read from the standard kind or the ICC header without
    /// validating the rest; nil when the bytes are too short to have a header.
    var colorModel: ProfileColorModel? {
        if let standard { return standard == .genericCMYK ? .cmyk : .rgb }
        guard let iccData, iccData.count >= 20 else { return nil }
        return ProfileColorModel(iccSignature: String(decoding: iccData.dropFirst(16).prefix(4), as: UTF8.self))
    }

    /// The validated ICC profile, with its ColorSync profile and CoreGraphics colour space. Cached.
    /// Throws when the bytes are not a usable device or colour-space profile.
    func resolved() throws -> ResolvedProfile { try ResolvedProfile.resolve(self) }

    /// The validated ICC profile, which must describe `model` colour.
    func resolved(as model: ProfileColorModel) throws -> ResolvedProfile {
        let profile = try resolved()
        guard profile.colorModel == model else { throw ColorEngineError.wrongColorModel(expected: model, found: profile.colorModel) }
        return profile
    }

    /// The CoreGraphics colour space for this profile, or nil when it does not resolve.
    var cgColorSpace: CGColorSpace? { try? resolved().colorSpace }

    /// A profile from ICC bytes, after checking they describe `model` colour. The bytes are kept exactly, private
    /// tags included; the name is the profile's own description unless `name` is given.
    static func validated(iccData: Data, as model: ProfileColorModel, name: String? = nil) throws -> ColorProfile {
        let checked = try ResolvedProfile.validate(iccData, expected: model)
        return ColorProfile(name: name ?? checked.name, iccData: iccData)
    }

    /// Loads an ICC profile file (.icc or .icm) that must describe `model` colour.
    static func load(contentsOf url: URL, as model: ProfileColorModel) throws -> ColorProfile {
        let data: Data
        do { data = try Data(contentsOf: url) } catch {
            throw ColorEngineError.unreadableFile(path: url.path, reason: error.localizedDescription)
        }
        return try validated(iccData: data, as: model)
    }
}
