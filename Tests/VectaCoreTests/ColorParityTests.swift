import Foundation
import Testing
import VectaCore

/// Parity net for the colour engine: freezes exact bit patterns (via SHA-256 + 16 diagnostic samples)
/// across the colour settings matrix, ink handling, document conversions, profile facts and error paths.
///
/// - Record mode: `VECTA_COLOR_RECORD=1 swift test --filter ColorParityTests`
/// - A/B dump mode: `VECTA_COLOR_DUMP=<dir> swift test --filter ColorParity`
@Suite struct ColorParityTests {
    private static func verifyAll(_ results: [ColorParityComputation.NumericResult]) throws {
        try ColorParityStore.verifyBatch(results)
    }

    // MARK: - Matrix: built-in & derived CMYK profiles

    @Test func matrixGenericCMYK() throws {
        try Self.verifyAll(try ColorParityComputation.runMatrix(cmykID: "generic-cmyk", cmykProfile: .genericCMYK))
    }

    @Test func matrixGenericCMYKCopy() throws {
        let derived = try ColorFixtures.genericCMYKCopy()
        try Self.verifyAll(try ColorParityComputation.runMatrix(cmykID: "generic-cmyk-copy", cmykProfile: derived))
    }

    // MARK: - Matrix: installed vendor press profiles (keyed by SHA-256)

    @Test(.enabled(
        if: ColorParityEnvironment.installedCMYK(digest: ColorParityStore.vendorDigest(id: "fogra39")) != nil,
        "Skipped: installed CMYK profile \(ColorParityStore.vendorName(id: "fogra39")) (SHA-256 \(ColorParityStore.vendorDigest(id: "fogra39") ?? "unrecorded")) not present"
    ))
    func matrixVendorFOGRA39() throws {
        let profile = try #require(ColorParityEnvironment.installedCMYK(digest: ColorParityStore.vendorDigest(id: "fogra39")))
        try Self.verifyAll(try ColorParityComputation.runMatrix(cmykID: "fogra39", cmykProfile: profile))
    }

    @Test(.enabled(
        if: ColorParityEnvironment.installedCMYK(digest: ColorParityStore.vendorDigest(id: "gracol2006")) != nil,
        "Skipped: installed CMYK profile \(ColorParityStore.vendorName(id: "gracol2006")) (SHA-256 \(ColorParityStore.vendorDigest(id: "gracol2006") ?? "unrecorded")) not present"
    ))
    func matrixVendorGRACoL2006() throws {
        let profile = try #require(ColorParityEnvironment.installedCMYK(digest: ColorParityStore.vendorDigest(id: "gracol2006")))
        try Self.verifyAll(try ColorParityComputation.runMatrix(cmykID: "gracol2006", cmykProfile: profile))
    }

    @Test(.enabled(
        if: ColorParityEnvironment.installedCMYK(digest: ColorParityStore.vendorDigest(id: "swopv2")) != nil,
        "Skipped: installed CMYK profile \(ColorParityStore.vendorName(id: "swopv2")) (SHA-256 \(ColorParityStore.vendorDigest(id: "swopv2") ?? "unrecorded")) not present"
    ))
    func matrixVendorSWOPv2() throws {
        let profile = try #require(ColorParityEnvironment.installedCMYK(digest: ColorParityStore.vendorDigest(id: "swopv2")))
        try Self.verifyAll(try ColorParityComputation.runMatrix(cmykID: "swopv2", cmykProfile: profile))
    }

    // MARK: - Ink handling

    @Test func inkHandlingBuiltInProfiles() throws {
        try Self.verifyAll(try ColorParityComputation.runInkHandling(
            tag: "srgb__generic-cmyk",
            settings: ColorSettings(mode: .cmyk, rgbProfile: .sRGB, cmykProfile: .genericCMYK)
        ))
        try Self.verifyAll(try ColorParityComputation.runInkHandling(
            tag: "display-p3__generic-cmyk",
            settings: ColorSettings(mode: .cmyk, rgbProfile: .displayP3, cmykProfile: .genericCMYK)
        ))
        try Self.verifyAll(try ColorParityComputation.runInkHandling(
            tag: "adobe-rgb__generic-cmyk",
            settings: ColorSettings(mode: .cmyk, rgbProfile: .adobeRGB, cmykProfile: .genericCMYK)
        ))
    }

    @Test(.enabled(
        if: ColorParityStore.loaded.vendorProfiles.first.flatMap { ColorParityEnvironment.installedCMYK(digest: $0.digest) } != nil,
        "Skipped: recorded primary vendor CMYK profile not installed on this Mac"
    ))
    func inkHandlingAndDocumentConversionsWithVendorProfile() throws {
        let primary = try #require(ColorParityStore.loaded.vendorProfiles.first)
        let profile = try #require(ColorParityEnvironment.installedCMYK(digest: primary.digest))
        try Self.verifyAll(try ColorParityComputation.runInkHandling(
            tag: "srgb__\(primary.id)",
            settings: ColorSettings(mode: .cmyk, rgbProfile: .sRGB, cmykProfile: profile)
        ))
        try Self.verifyAll(try ColorParityComputation.runVendorDocumentConversions(vendorID: primary.id, vendorProfile: profile))
    }

    // MARK: - Document conversions

    @Test func documentConversions() throws {
        try Self.verifyAll(try ColorParityComputation.runCoreDocumentConversions())
    }

    // MARK: - Profile facts & bad inputs

    @Test func standardAndDerivedProfileFactsAndBadInputs() throws {
        let standardAndDerived: [(String, ColorProfile, ProfileColorModel)] = [
            ("srgb", .sRGB, .rgb),
            ("display-p3", .displayP3, .rgb),
            ("adobe-rgb", .adobeRGB, .rgb),
            ("generic-cmyk", .genericCMYK, .cmyk),
            ("generic-cmyk-copy", try ColorFixtures.genericCMYKCopy(), .cmyk),
        ]
        for (id, profile, expectedModel) in standardAndDerived {
            #expect(profile.colorModel == expectedModel)
            #expect(profile.cgColorSpace != nil)
            let resolved = try profile.resolved(as: expectedModel)
            #expect(resolved.colorModel == expectedModel)
            try ColorParityStore.verifyProfileFact(
                id: id,
                actual: try ColorParityComputation.profileFact(for: profile),
                dependsOnSystemProfileBytes: true
            )
        }

        let standards: [String: ColorProfile] = ["srgb-embedded": .sRGB, "generic-cmyk-embedded": .genericCMYK]
        for (id, twin) in try ColorParityComputation.embeddedTwins() {
            try ColorParityStore.verifyProfileFact(
                id: id, actual: try ColorParityComputation.profileFact(for: twin), dependsOnSystemProfileBytes: true)
            // Equal bytes compare equal, yet each source resolves to its own object with its own metadata.
            let standard = try #require(standards[id]).resolved(), embedded = try twin.resolved()
            #expect(standard == embedded && standard !== embedded)
            #expect(try twin.resolved() === embedded)
        }

        let actualErrors = try ColorParityComputation.captureBadInputErrors()
        for (id, actual) in actualErrors.sorted(by: { $0.key < $1.key }) {
            try ColorParityStore.verifyBadInputError(id: id, actual: actual)
        }
        // Verify unreadable file path throws ColorEngineError.unreadableFile
        do {
            _ = try ColorProfile.load(contentsOf: URL(fileURLWithPath: "/nonexistent/vecta-parity-missing.icc"), as: .cmyk)
            Issue.record("Missing profile file unexpectedly loaded")
        } catch ColorEngineError.unreadableFile {
            // Expected
        }
    }

    @Test(.enabled(
        if: ColorParityEnvironment.installedCMYK(digest: ColorParityStore.vendorDigest(id: "fogra39")) != nil,
        "Skipped: installed CMYK profile \(ColorParityStore.vendorName(id: "fogra39")) not present"
    ))
    func profileFactVendorFOGRA39() throws {
        let profile = try #require(ColorParityEnvironment.installedCMYK(digest: ColorParityStore.vendorDigest(id: "fogra39")))
        try ColorParityStore.verifyProfileFact(
            id: "fogra39",
            actual: try ColorParityComputation.profileFact(for: profile),
            dependsOnSystemProfileBytes: false
        )
    }

    @Test(.enabled(
        if: ColorParityEnvironment.installedCMYK(digest: ColorParityStore.vendorDigest(id: "gracol2006")) != nil,
        "Skipped: installed CMYK profile \(ColorParityStore.vendorName(id: "gracol2006")) not present"
    ))
    func profileFactVendorGRACoL2006() throws {
        let profile = try #require(ColorParityEnvironment.installedCMYK(digest: ColorParityStore.vendorDigest(id: "gracol2006")))
        try ColorParityStore.verifyProfileFact(
            id: "gracol2006",
            actual: try ColorParityComputation.profileFact(for: profile),
            dependsOnSystemProfileBytes: false
        )
    }

    @Test(.enabled(
        if: ColorParityEnvironment.installedCMYK(digest: ColorParityStore.vendorDigest(id: "swopv2")) != nil,
        "Skipped: installed CMYK profile \(ColorParityStore.vendorName(id: "swopv2")) not present"
    ))
    func profileFactVendorSWOPv2() throws {
        let profile = try #require(ColorParityEnvironment.installedCMYK(digest: ColorParityStore.vendorDigest(id: "swopv2")))
        try ColorParityStore.verifyProfileFact(
            id: "swopv2",
            actual: try ColorParityComputation.profileFact(for: profile),
            dependsOnSystemProfileBytes: false
        )
    }
}
