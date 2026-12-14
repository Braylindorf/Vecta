import Foundation
import Testing
import VectaCore

@Suite struct ColorEngineTests {
    @Test func solidBlackInkPreviewsAsADarkNeutral() throws {
        let engine = try ColorFixtures.engine()
        let k = try engine.preview(.cmyk(c: 0, m: 0, y: 0, k: 1))
        #expect(max(k.r, k.g, k.b) < 0.15)
        #expect(abs(k.r - k.g) < 0.02 && abs(k.g - k.b) < 0.02)
        #expect(k.inks == nil && k.a == 1)
    }

    @Test func noInkPreviewsAsPaperWhite() throws {
        for bpc in [true, false] {
            let engine = try ColorFixtures.engine(ColorSettings(mode: .cmyk, blackPointCompensation: bpc))
            let paper = try engine.preview(.cmyk(c: 0, m: 0, y: 0, k: 0))
            #expect(min(paper.r, paper.g, paper.b) > 0.99, "paper with BPC \(bpc): \(paper)")
        }
    }

    @Test func whiteSeparatesToNoInkAndBlackStaysNeutral() throws {
        for bpc in [true, false] {
            let engine = try ColorFixtures.engine(ColorSettings(mode: .cmyk, blackPointCompensation: bpc))
            #expect(try engine.separation(.white) == .cmyk(c: 0, m: 0, y: 0, k: 0))
            let black = try engine.separation(.black).process
            #expect(black.k > 0.8 && black.c > 0.5, "rich black \(black)")
        }
    }

    @Test func blackPointCompensationDeepensThePreviewOfSolidBlack() throws {
        let on = try ColorFixtures.engine(ColorSettings(mode: .cmyk, blackPointCompensation: true))
        let off = try ColorFixtures.engine(ColorSettings(mode: .cmyk, blackPointCompensation: false))
        let rich = InkComponents.cmyk(c: 1, m: 1, y: 1, k: 1)
        #expect(try on.preview(rich).g < 0.01)
        #expect(on.previewConversion.sourceBlack > 0)
        #expect(try on.preview(.gray(k: 1)).g < off.preview(.gray(k: 1)).g)
    }

    /// Round trips measure the profile's own table accuracy. Apple's Generic CMYK has a coarse inverse
    /// (light cyan returns about 6 ΔE away); characterization profiles such as FOGRA39 return interior colours
    /// within about 1–2 ΔE.
    @Test func inGamutColoursRoundTripWithinTheProfilesAccuracy() throws {
        func roundTrip(_ engine: ColorEngine) throws -> [Double] {
            let colors = try ColorFixtures.inGamutColors(engine)
            let before = try engine.labs(colors), after = try engine.labs(try engine.proofs(colors))
            return zip(before, after).map { $0.distance(to: $1) }
        }
        let generic = try roundTrip(try ColorFixtures.engine())
        print("Generic CMYK in-gamut round trip ΔE*ab:", generic)
        #expect(generic.sorted()[generic.count / 2] < 1.7)
        #expect(generic.allSatisfy { $0 < 7 })
        if let press = ColorFixtures.installedPress {
            let engine = try ColorEngine(settings: ColorSettings(mode: .cmyk, cmykProfile: try press.load()))
            let distances = try roundTrip(engine)
            print("\(press.name) in-gamut round trip ΔE*ab:", distances)
            #expect(distances.allSatisfy { $0 < 2.5 })
            let colors = try ColorFixtures.inGamutColors(engine)
            #expect(try engine.gamutDistances(colors).allSatisfy { $0 < ColorEngine.defaultGamutTolerance })
            #expect(try !engine.isOutOfGamut(RGBAColor(white: 0.5)) && !engine.isOutOfGamut(.white) && !engine.isOutOfGamut(.black))
        }
    }

    @Test func srgbPrimariesSeparateAndOutOfGamutOnesAreFlagged() throws {
        let engine = try ColorFixtures.engine()
        let primaries = [RGBAColor(r: 1, g: 0, b: 0), RGBAColor(r: 0, g: 1, b: 0), RGBAColor(r: 0, g: 0, b: 1)]
        let inks = try engine.separations(primaries).map(\.process)
        #expect(inks[0].m > 0.8 && inks[0].y > 0.8 && inks[0].c < 0.1)
        #expect(inks[1].c > 0.3 && inks[1].y > 0.5 && inks[1].m < 0.1)
        #expect(inks[2].c > 0.8 && inks[2].m > 0.5 && inks[2].y < 0.1)
        let distances = try engine.gamutDistances(primaries)
        print("sRGB primaries' gamut distance against Generic CMYK:", distances)
        #expect(try engine.isOutOfGamut(primaries[1]))
        #expect(try engine.isOutOfGamut(primaries[2]))
        #expect(distances.allSatisfy { $0 > ColorEngine.defaultGamutTolerance })
        // A colour defined in inks is in gamut by definition.
        #expect(try engine.gamutDistance(engine.cmyk(cyan: 1, magenta: 0, yellow: 0, black: 0)) == 0)
    }

    @Test func labValuesMatchKnownReferences() throws {
        let engine = try ColorFixtures.engine()
        let labs = try engine.labs([.white, .black, RGBAColor(r: 1, g: 0, b: 0), RGBAColor(white: 0.5)])
        #expect(abs(labs[0].l - 100) < 0.5 && abs(labs[0].a) < 0.5 && abs(labs[0].b) < 0.5)
        #expect(labs[1].l < 0.5)
        // sRGB red in D50 Lab is about (54.3, 80.8, 69.9).
        #expect(abs(labs[2].l - 54.3) < 1 && abs(labs[2].a - 80.8) < 1.5 && abs(labs[2].b - 69.9) < 1.5)
        #expect(abs(labs[3].a) < 0.5 && abs(labs[3].b) < 0.5)
        let paper = try engine.lab(engine.cmyk(cyan: 0, magenta: 0, yellow: 0, black: 0))
        #expect(paper.l > 98)
    }

    @Test func inkConstructorsProduceInksWithFreshPreviews() throws {
        let engine = try ColorFixtures.engine()
        let c = try engine.cmyk(cyan: 0.2, magenta: 0.4, yellow: 0.6, black: 0.8, alpha: 0.5)
        #expect(c.inks == .cmyk(c: 0.2, m: 0.4, y: 0.6, k: 0.8))
        #expect(c.a == 0.5)
        let preview = try engine.preview(.cmyk(c: 0.2, m: 0.4, y: 0.6, k: 0.8))
        #expect(c.r == preview.r && c.g == preview.g && c.b == preview.b)
        // Out-of-range input is clamped, never stored.
        #expect(try engine.cmyk(cyan: 1.5, magenta: -1, yellow: 0, black: 0).inks == .cmyk(c: 1, m: 0, y: 0, k: 0))
        // Gray is black ink only.
        let gray = try engine.grayInk(0.6)
        #expect(gray.inks == .gray(k: 0.6))
        let k = try engine.preview(.cmyk(c: 0, m: 0, y: 0, k: 0.6))
        #expect(gray.r == k.r && gray.g == k.g && gray.b == k.b)
        // A stale preview is refreshed without touching the inks.
        var stale = c
        stale.r = 1
        #expect(try engine.refreshed(stale) == c)
        #expect(try engine.refreshed(RGBAColor(hex: 0x336699)) == RGBAColor(hex: 0x336699))
    }

    @Test func spotTintsPreviewThroughTheirProcessRecipe() throws {
        let engine = try ColorFixtures.engine()
        let full = try engine.spot(name: "PANTONE 185 C", cyan: 0, magenta: 0.91, yellow: 0.76, black: 0)
        let recipe = try engine.preview(.cmyk(c: 0, m: 0.91, y: 0.76, k: 0))
        #expect(full.r == recipe.r && full.g == recipe.g && full.b == recipe.b)
        let half = try #require(try engine.spot(full, tint: 0.5))
        #expect(half.inks == .spot(name: "PANTONE 185 C", tint: 0.5, c: 0, m: 0.91, y: 0.76, k: 0))
        let halfRecipe = try engine.preview(.cmyk(c: 0, m: 0.455, y: 0.38, k: 0))
        #expect(abs(half.r - halfRecipe.r) < 1e-6 && abs(half.g - halfRecipe.g) < 1e-6 && abs(half.b - halfRecipe.b) < 1e-6)
        #expect(half.g > full.g && half.b > full.b)
        let none = try #require(try engine.spot(full, tint: 0))
        #expect(min(none.r, none.g, none.b) > 0.99)
        #expect(try engine.spot(.white, tint: 0.5) == nil)
        #expect(abs((half.inks?.totalCoverage ?? 0) - 0.835) < 1e-12)
    }

    @Test func totalInkCoverageSumsTheProcessInks() throws {
        #expect(abs(InkComponents.cmyk(c: 0.5, m: 0.4, y: 0.3, k: 1).totalCoverage - 2.2) < 1e-12)
        #expect(InkComponents.gray(k: 0.7).totalCoverage == 0.7)
        #expect(InkComponents.cmyk(c: 0, m: 0, y: 0, k: 1).isBlackOnly)
        #expect(!InkComponents.cmyk(c: 0.01, m: 0, y: 0, k: 1).isBlackOnly)
        #expect(RGBAColor.white.totalInkCoverage == nil)
        let rich = try ColorFixtures.engine().separation(.black)
        #expect(rich.totalCoverage > 2.5 && rich.totalCoverage <= 4)
    }

    @Test func batchesMatchSingleConversions() throws {
        let engine = try ColorFixtures.engine()
        let colors = (0..<50).map { (i: Int) -> RGBAColor in
            let red = Double(i % 7) / 6
            let green = Double(i % 5) / 4
            let blue = Double(i % 3) / 2
            return RGBAColor(r: red, g: green, b: blue)
        }
        let batch = try engine.separated(colors)
        for (color, separated) in zip(colors, batch) { #expect(try engine.separated(color) == separated) }
        let inks = batch.compactMap(\.inks)
        let previews = try engine.previews(inks)
        for (ink, preview) in zip(inks, previews) { #expect(try engine.preview(ink) == preview) }
        #expect(try engine.previews([]).isEmpty && engine.separations([]).isEmpty)
    }

    @Test func intentAndBlackPointSettingsSelectTheirConversions() throws {
        let relative = try ColorFixtures.engine()
        let perceptual = try ColorFixtures.engine(ColorSettings(mode: .cmyk, intent: .perceptual))
        let absolute = try ColorFixtures.engine(ColorSettings(mode: .cmyk, intent: .absoluteColorimetric))
        #expect(relative.separationConversion.intent == .relativeColorimetric)
        #expect(perceptual.separationConversion.intent == .perceptual)
        #expect(perceptual.previewIntent == .relativeColorimetric)
        #expect(absolute.previewIntent == .absoluteColorimetric)
        #expect(absolute.separationConversion.blackPointCompensation == true)
        // Absolute colorimetric simulates the paper: paper is no longer exactly the RGB white.
        let paperAbs = try absolute.preview(.cmyk(c: 0, m: 0, y: 0, k: 0))
        let paperRel = try relative.preview(.cmyk(c: 0, m: 0, y: 0, k: 0))
        #expect(paperAbs != paperRel)
        if let press = ColorFixtures.installedPress {
            let cmyk = try press.load()
            let a = try ColorEngine(settings: ColorSettings(mode: .cmyk, cmykProfile: cmyk, intent: .relativeColorimetric))
            let b = try ColorEngine(settings: ColorSettings(mode: .cmyk, cmykProfile: cmyk, intent: .perceptual))
            let saturated = RGBAColor(r: 0.1, g: 0.9, b: 0.2)
            #expect(try a.separation(saturated) != b.separation(saturated), "\(press.name) has distinct intent tables")
        }
    }

    @Test func conversionsAreCachedPerProfilePairIntentAndBlackPoint() throws {
        _ = try ColorFixtures.engine()
        let a = try ColorFixtures.engine(), b = try ColorFixtures.engine()
        #expect(a.separationConversion === b.separationConversion)
        #expect(a.previewConversion === b.previewConversion)
        let srgb = try ColorProfile.sRGB.resolved(), cmyk = try ColorProfile.genericCMYK.resolved()
        let x = try ColorConversion.make(from: srgb, to: cmyk, intent: .saturation, blackPointCompensation: false)
        let y = try ColorConversion.make(from: srgb, to: cmyk, intent: .saturation, blackPointCompensation: false)
        #expect(x === y)
        #expect(x !== a.separationConversion)
        // Identity is the proof of reuse. The process-wide build counter is not asserted here: other suites
        // build conversions concurrently.
    }

    @Test func documentColourFollowsTheDocumentMode() throws {
        let cmyk = try ColorFixtures.engine()
        let rgb = try ColorFixtures.engine(ColorSettings(mode: .rgb))
        let picked = RGBAColor(hex: 0x3366CC)
        #expect(try cmyk.documentColor(picked).inks != nil)
        #expect(try rgb.documentColor(picked) == picked)
    }

    @Test func concurrentUseMatchesSerialResults() async throws {
        let colors = (0..<20_000).map { (i: Int) -> RGBAColor in
            let red = Double(i % 101) / 100
            let green = Double(i % 37) / 36
            let blue = Double(i % 13) / 12
            return RGBAColor(r: red, g: green, b: blue)
        }
        let serial = try ColorFixtures.engine().separated(colors)
        let settings: [ColorSettings] = [ColorFixtures.generic, ColorSettings(mode: .cmyk, intent: .perceptual),
                                         ColorSettings(mode: .cmyk, blackPointCompensation: false)]
        let results = try await withThrowingTaskGroup(of: (Int, [RGBAColor]).self) { group in
            for task in 0..<16 {
                group.addTask {
                    // Every task builds its own engine; some race to build conversions for other settings.
                    _ = try ColorEngine(settings: settings[task % settings.count]).separated(Array(colors.prefix(500)))
                    return (task, try ColorFixtures.engine().separated(colors))
                }
            }
            var out: [[RGBAColor]] = []
            for try await (_, result) in group { out.append(result) }
            return out
        }
        #expect(results.count == 16)
        #expect(results.allSatisfy { $0 == serial })
    }
}
