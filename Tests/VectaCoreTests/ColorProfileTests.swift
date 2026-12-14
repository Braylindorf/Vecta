import Foundation
import Testing
import VectaCore

@Suite struct ColorProfileTests {
    @Test func standardProfilesResolveWithTheirModels() throws {
        for (profile, model) in [(ColorProfile.sRGB, ProfileColorModel.rgb), (.displayP3, .rgb), (.adobeRGB, .rgb), (.genericCMYK, .cmyk)] {
            let resolved = try profile.resolved()
            #expect(resolved.colorModel == model)
            #expect(resolved.data.count >= 132)
            #expect(resolved.colorSpace.copyICCData() != nil)
            #expect(profile.colorModel == model)
        }
        #expect(try ColorProfile.genericCMYK.resolved().name == "Generic CMYK Profile")
        #expect(try ColorProfile.sRGB.resolved().colorSpace.name == CGColorSpace.sRGB)
    }

    @Test func resolvingTwiceReturnsTheCachedProfile() throws {
        #expect(try ColorProfile.sRGB.resolved() === ColorProfile.sRGB.resolved())
        let copy = try ColorFixtures.genericCMYKCopy()
        #expect(try copy.resolved() === copy.resolved())
    }

    @Test func customProfileKeepsItsOriginalBytes() throws {
        let original = try Data(contentsOf: URL(fileURLWithPath: "/System/Library/ColorSync/Profiles/Generic CMYK Profile.icc"))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("VectaColorTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("press.icc")
        try original.write(to: url)

        let loaded = try ColorProfile.load(contentsOf: url, as: .cmyk)
        #expect(loaded.iccData == original)
        #expect(loaded.name == "Generic CMYK Profile")
        let resolved = try loaded.resolved()
        #expect(resolved.data == original)
        #expect(resolved.colorSpace.model == .cmyk)
        #expect(resolved.deviceClass == .output)
    }

    @Test func rgbProfileOfferedAsCMYKIsRejected() throws {
        let srgb = try ColorProfile.sRGB.resolved().data
        #expect(throws: ColorEngineError.wrongColorModel(expected: .cmyk, found: .rgb)) {
            try ColorProfile.validated(iccData: srgb, as: .cmyk)
        }
        // A document whose CMYK slot holds an RGB profile cannot get an engine.
        let bad = ColorSettings(cmykProfile: ColorProfile(name: "sRGB", iccData: srgb))
        #expect(throws: ColorEngineError.wrongColorModel(expected: .cmyk, found: .rgb)) { try ColorEngine(settings: bad) }
        let message = ColorEngineError.wrongColorModel(expected: .cmyk, found: .rgb).errorDescription ?? ""
        #expect(message.contains("CMYK") && message.contains("RGB"))
    }

    @Test func corruptDataIsRejected() throws {
        let good = try ColorProfile.genericCMYK.resolved().data
        func rejects(_ data: Data) -> Bool {
            do { _ = try ColorProfile.validated(iccData: data, as: .cmyk); return false } catch let error as ColorEngineError {
                if case .invalidProfile = error { return true }
                return false
            } catch { return false }
        }
        #expect(rejects(Data()))
        #expect(rejects(Data(repeating: 0x41, count: 64)))
        #expect(rejects(Data(repeating: 0x41, count: 4096)))
        #expect(rejects(good.prefix(good.count / 2)))
        var noSignature = good
        noSignature[noSignature.startIndex + 36] = 0
        #expect(rejects(noSignature))
        var deviceLink = good
        deviceLink.replaceSubrange(deviceLink.startIndex + 12..<deviceLink.startIndex + 16, with: Array("link".utf8))
        #expect(rejects(deviceLink))
        var brokenTags = good
        for i in 132..<min(brokenTags.count, 2000) { brokenTags[brokenTags.startIndex + i] = 0xFF }
        #expect(rejects(brokenTags))
        // A custom profile with garbage bytes cannot be resolved either.
        #expect(throws: (any Error).self) { try ColorProfile(name: "Junk", iccData: Data(repeating: 7, count: 300)).resolved() }
        #expect(throws: ColorEngineError.self) {
            try ColorProfile.load(contentsOf: URL(fileURLWithPath: "/nonexistent/vecta.icc"), as: .cmyk)
        }
    }

    @Test func installedProfilesListPressConditions() throws {
        let cmyk = InstalledProfile.all(.cmyk)
        #expect(cmyk.contains { $0.name == "Generic CMYK Profile" })
        #expect(cmyk.allSatisfy { $0.colorModel == .cmyk && $0.deviceClass.describesColorSpace })
        #expect(cmyk == cmyk.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
        let rgb = InstalledProfile.all(.rgb)
        #expect(rgb.contains { $0.name.hasPrefix("sRGB") || $0.name.hasPrefix("Display P3") })
        print("Installed CMYK profiles:", cmyk.map(\.name).joined(separator: " | "))
        if let press = ColorFixtures.installedPress {
            let loaded = try press.load()
            #expect(try loaded.resolved().colorModel == .cmyk)
        }
    }
}
