import Foundation
import Testing
@testable import VectaCore

@Suite struct ColorPolicyTests {
    /// SHA-256 of each reference press profile. Vendor profiles are read from the local installation.
    private static let pressDigests = [
        "35f401731df11a4eba3502af632e51d68bc394bcb7d34632a331c1ba3f4a0bf6", // U.S. Web Coated (SWOP) v2
        "ec41aacd3d0a95e911097443c929848524c8fef645a0f6a18c26dc507576f265", // Coated FOGRA27 (ISO 12647-2:2004)
        "da2b9b593e27cba2563cbc8596071c5c8f2395d3dbb4434538bac2bc9d58ce77", // Coated FOGRA39 (ISO 12647-2:2004)
        "276d6f4fe127f0dc22d6527443e93ca8aec680ca36cbfe0c6d9367b13eff1cfe", // Coated GRACoL 2006 (ISO 12647-2:2004)
        "842bd0543ab1ddd8fe1dd154a3752b461a1589eb39b37a28dee764a319d7b333", // Japan Color 2001 Coated
        "108472bd69acdf4ccca0b84c5d8d6be916107e4c1d9ca57ed27dd6137e9aa7c1", // Japan Color 2001 Uncoated
        "3ad66070209c6721fab7f2506c27e21e24b091bdd491ee0e16ef75964ac26629", // Japan Color 2002 Newspaper
        "662a345063b2853a66ed12dc54215e513e8485cbf4cb7f673971c834979eb25f", // Japan Color 2003 Web Coated
        "5d3cfa03514978003cab345ba5fcabbf6bde5b60074e7e7548edb269bf339653", // Japan Web Coated (Ad)
        "85c54d80a1567ec3b0ae359607a403177753878dba5360442dabe40bb07995fe", // U.S. Sheetfed Coated v2
        "02c58a28b1b72f9ed75fe32fa3336293bfa05156a63943a6ab97321d75a726fb", // U.S. Sheetfed Uncoated v2
        "b1290f5b924dc1d585bdf7edb87a64add4e04fcc32dd092a8804c999d29fa660", // U.S. Web Uncoated v2
        "9af0eb039208b0ae700d3fccd64a657b174db5c617c09ee79ced7cfcb7d4c392", // Uncoated FOGRA29 (ISO 12647-2:2004)
        "acbe6a12aa3850cbfce4afae31c70c8f2edc97000c834d60c91f96b2c502da20", // US Newsprint (SNAP 2007)
        "817f6969bcd38a82f36dc8fe6ee797bec28bcd57c0d23c363bf56f4957cdac93", // Web Coated FOGRA28 (ISO 12647-2:2004)
        "917697ab06d975e8acd45778f54e203582c3f39ede4c6cf5506ca2c53ed0a63c", // Web Coated SWOP 2006 Grade 3 Paper
        "6c2c4a22e0ed102dce8e75105dd9d7d26193f9940ca86efacc57457f31cc0071", // Web Coated SWOP 2006 Grade 5 Paper
        "00b975a74fcb50a1d80d6187d2af692e9355ac45eb8a8948c0b6e17ff8db9407", // Euroscale Coated v2
        "990ff8ae33980a5d51846e17afef684946f659e2f834eb1b8eefa63ecb6ce316", // Euroscale Uncoated v2
        "73202ea802e57a63a0be05ed993fde8e4d51cc436120e6c47815ce785ff42916", // Japan Color 2011 Coated
    ]

    @Test func referencePressWhiteAndRoutes() throws {
        let installed = Self.pressDigests.compactMap { ColorParityEnvironment.installedCMYK(digest: $0) }
        for profile in [.genericCMYK] + installed {
            for intent in RenderingIntent.allCases {
                let engine = try ColorEngine(settings: ColorSettings(cmykProfile: profile, intent: intent))
                let routes = engine.routes
                #expect(routes.map(\.operation) == [.separation, .preview])
                #expect(routes.map(\.sourceName) == [engine.rgbProfile.name, engine.cmykProfile.name])
                #expect(routes.map(\.destinationName) == [engine.cmykProfile.name, engine.rgbProfile.name])
                #expect(routes.allSatisfy { $0.route == .owned(.prismV1) && $0.options.blackPoint == .iso18619 })
                #expect(routes[0].options.paperWhite == (intent == .absoluteColorimetric ? .profile : .zeroInk))
                #expect(routes[1].options.paperWhite == .profile)
                let white = try engine.separation(.white)
                if intent == .absoluteColorimetric {
                    // These absolute tables naturally return zero; every other reference stock adds ink.
                    let paperIsWhite = [
                        "85c54d80a1567ec3b0ae359607a403177753878dba5360442dabe40bb07995fe",
                        "917697ab06d975e8acd45778f54e203582c3f39ede4c6cf5506ca2c53ed0a63c",
                    ].contains(engine.cmykProfile.digest)
                    #expect((white.totalCoverage == 0) == paperIsWhite, "\(profile.name)")
                } else {
                    #expect(white.totalCoverage == 0, "\(profile.name), \(intent)")
                    #expect(try engine.preview(.gray(k: 0)) == .white)
                }
            }
        }
    }

    @Test func separationPaperPolicyCanHonorTheProfileInAllIntents() {
        for intent in RenderingIntent.allCases {
            #expect(ColorConversionPurpose.separationPaperWhite(for: intent, nonAbsolute: .profile) == .profile)
        }
    }

    @Test func systemRGBAndLabRoutes() throws {
        for (_, profile) in ColorParityPatches.rgbProfiles {
            let engine = try ColorEngine(settings: ColorSettings(rgbProfile: profile, blackPointCompensation: false))
            #expect(engine.routes.allSatisfy { $0.route == .owned(.prismV1) && $0.options.blackPoint == .off })
            for source in [engine.rgbProfile, engine.cmykProfile] {
                let conversion = try ColorConversion.make(from: source, to: ColorEngine.labProfile(), purpose: .lab,
                                                          intent: .absoluteColorimetric, blackPointCompensation: true)
                #expect(conversion.intent == .relativeColorimetric && conversion.options.blackPoint == .off)
                guard case .colorSyncFallback(let reason) = conversion.route else {
                    Issue.record("Expected a platform Lab endpoint"); continue
                }
                #expect(!reason.isEmpty)
            }
        }
    }

    @Test func convertedInkRetainsValuesNearTheEnds() throws {
        let engine = try ColorEngine(settings: ColorSettings())
        let nearWhite = RGBAColor(white: 0.9998)
        let inks = try engine.separation(nearWhite).process
        let raw = try engine.separationConversion.convert([Float](repeating: Float(nearWhite.r), count: 3))
        #expect(inks.c > 0 && inks.c < 0.0005 && inks.c == Double(raw[0]))
        if let press = ColorParityEnvironment.installedCMYK(digest: ColorParityStore.vendorDigest(id: "swopv2")) {
            let swop = try ColorEngine(settings: ColorSettings(cmykProfile: press))
            let rgb = RGBAColor(r: 0.5, g: 0.125, b: 0.375)
            let m = try swop.separation(rgb).process.m
            #expect(m > 0.9995 && m < 1)
            #expect(try m == Double(swop.separationConversion.convert([Float(0.5), 0.125, 0.375])[1]))
        }
        #expect(ColorEngine.unit(0.9998) == Double(Float(0.9998)))
        #expect(ColorEngine.unit(.nan) == 0 && ColorEngine.unit(.infinity) == 0)
    }
}
