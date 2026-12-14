import Foundation
import VectaCore

/// Shared fixtures for the colour engine tests.
enum ColorFixtures {
    static let generic = ColorSettings(mode: .cmyk)

    static func engine(_ settings: ColorSettings = generic) throws -> ColorEngine { try ColorEngine(settings: settings) }

    /// Generic CMYK's bytes with another creation date and the least significant bit of one entry of its
    /// relative colorimetric output table changed: a distinct profile (its own digest, and tables ColorSync
    /// does not recognise as Generic CMYK's, so it does not short-circuit the conversion to an identity) that
    /// prints like Generic CMYK. Converting into it goes through Lab and Generic CMYK's black generation, so
    /// 0/0/0/100 comes back as a four-colour black unless preserved.
    static func genericCMYKCopy() throws -> ColorProfile {
        var bytes = try ColorProfile.genericCMYK.resolved().data
        let start = bytes.startIndex
        func u32(_ at: Int) -> Int { (0..<4).reduce(0) { $0 << 8 | Int(bytes[start + at + $1]) } }
        for i in 24..<36 { bytes[start + i] = UInt8(1 + i % 7) }
        for i in 84..<100 { bytes[start + i] = 0 }
        for t in 0..<u32(128) {
            let entry = 132 + t * 12
            guard String(decoding: bytes[(start + entry)..<(start + entry + 4)], as: UTF8.self) == "B2A1" else { continue }
            let end = u32(entry + 4) + u32(entry + 8)
            bytes[start + end - 1] ^= 1
        }
        return try ColorProfile.validated(iccData: bytes, as: .cmyk, name: "Generic CMYK copy")
    }

    /// A press profile other than Generic CMYK when one is installed (FOGRA39, GRACoL, SWOP…).
    static let installedPress: InstalledProfile? = {
        let all = InstalledProfile.all(.cmyk)
        let preferred = ["Coated FOGRA39", "Coated GRACoL", "U.S. Web Coated (SWOP)"]
        for name in preferred { if let hit = all.first(where: { $0.name.hasPrefix(name) }) { return hit } }
        return all.first { !$0.name.hasPrefix("Generic CMYK") }
    }()

    /// RGB colours inside Generic CMYK's gamut: previews of moderate ink values.
    static func inGamutColors(_ engine: ColorEngine) throws -> [RGBAColor] {
        let inks: [InkComponents] = [
            .cmyk(c: 0.2, m: 0.4, y: 0.6, k: 0.1), .cmyk(c: 0.6, m: 0.1, y: 0.3, k: 0), .cmyk(c: 0, m: 0.5, y: 0.5, k: 0),
            .cmyk(c: 0.4, m: 0.4, y: 0, k: 0.2), .cmyk(c: 0.1, m: 0.1, y: 0.1, k: 0.3), .cmyk(c: 0.7, m: 0.2, y: 0.8, k: 0.1),
            .cmyk(c: 0, m: 0, y: 0, k: 0.5), .cmyk(c: 0.5, m: 0, y: 0, k: 0),
        ]
        return try engine.previews(inks)
    }
}
