import Foundation
import Testing
import VectaCore

@Suite struct ColorDocumentTests {
    struct Sample {
        var document: Document
        var rgbPath: NodeID, inkPath: NodeID, plainPath: NodeID, text: NodeID, group: NodeID, child: NodeID, inkGroup: NodeID
    }

    /// RGB colours in every kind of colour site, plus nodes that hold only ink colours or no colour at all.
    func sample() throws -> Sample {
        let engine = try ColorFixtures.engine()
        let blackInk = try engine.cmyk(cyan: 0, magenta: 0, yellow: 0, black: 1)
        var doc = Document(size: CGSize(width: 200, height: 200))
        let rect = VectorPath.rect(CGRect(x: 0, y: 0, width: 10, height: 10))
        let gradient = Gradient(stops: [GradientStop(offset: 0, color: RGBAColor(hex: 0x3366CC)),
                                        GradientStop(offset: 1, color: blackInk)], start: .zero, end: CGPoint(x: 10, y: 0))
        let rgbPath = Node.path(rect, appearance: Appearance(fills: [Fill(.solid(RGBAColor(hex: 0xCC3333)))],
                                                             strokes: [Stroke(.gradient(gradient), width: 2)],
                                                             effects: [.dropShadow(offset: CGPoint(x: 2, y: 2), blur: 4, color: RGBAColor(white: 0, a: 0.5))]))
        let inkPath = Node.path(rect, appearance: Appearance(fill: .solid(blackInk)))
        let plainPath = Node.path(rect, appearance: Appearance())
        var text = Node(content: .text(TextContent("Hello", at: .zero)), appearance: Appearance(fill: .solid(blackInk)))
        text.text?.runs.append(TextRun(" world", style: CharacterStyle(fill: .solid(RGBAColor(hex: 0x22AA55)))))
        let child = Node.path(rect, appearance: Appearance(fill: .solid(RGBAColor(hex: 0x8844AA))))
        let group = Node.group([child, plainPath.withNewIDs()])
        let inkGroup = Node.group([inkPath.withNewIDs()])
        doc.layers[0].children = [rgbPath, inkPath, plainPath, text, group, inkGroup]
        doc.artboards[0].background = RGBAColor(hex: 0xF5F0E6)
        return Sample(document: doc, rgbPath: rgbPath.id, inkPath: inkPath.id, plainPath: plainPath.id, text: text.id,
                      group: group.id, child: child.id, inkGroup: inkGroup.id)
    }

    func colors(_ doc: Document) -> [RGBAColor] {
        var out: [RGBAColor] = []
        doc.forEachColor { out.append($0) }
        return out
    }

    func revisions(_ doc: Document) -> [NodeID: UInt64] {
        var out: [NodeID: UInt64] = [:]
        doc.forEachNode { node, _ in out[node.id] = node.revision }
        return out
    }

    @Test func visitsEveryColourSite() throws {
        let s = try sample()
        // fill, 2 gradient stops, shadow, ink fill, text fill + run fill, child fill, ink group child, 18 swatches, artboard.
        #expect(colors(s.document).count == 1 + 2 + 1 + 1 + 2 + 1 + 1 + Document.defaultSwatches.count + 1)
    }

    @Test func convertingToCMYKSeparatesRGBAndTouchesOnlyChangedNodes() throws {
        let s = try sample()
        let before = revisions(s.document)
        let cmyk = try s.document.convertedToCMYK()
        #expect(cmyk.colorSettings.mode == .cmyk)
        #expect(colors(cmyk).allSatisfy { $0.inks != nil })
        // Existing inks are untouched: 100% K stays 0/0/0/100.
        #expect(cmyk.node(s.inkPath)?.appearance.fill?.paint.solidColor?.inks == .cmyk(c: 0, m: 0, y: 0, k: 1))
        let stroke = try #require(cmyk.node(s.rgbPath)?.appearance.stroke?.paint.gradient)
        #expect(stroke.stops[1].color.inks == .cmyk(c: 0, m: 0, y: 0, k: 1))
        // Previews show the separation.
        let engine = try ColorEngine(settings: cmyk.colorSettings)
        let fill = try #require(cmyk.node(s.rgbPath)?.appearance.fill?.paint.solidColor)
        #expect(try engine.refreshed(fill) == fill)
        if case .dropShadow(_, _, let shadow) = cmyk.node(s.rgbPath)?.appearance.effects.first { #expect(shadow.inks != nil && shadow.a == 0.5) }
        #expect(cmyk.node(s.text)?.text?.runs[1].style.fill?.solidColor?.inks != nil)
        #expect(cmyk.artboards[0].background?.inks != nil)
        #expect(cmyk.swatches.allSatisfy { $0.paint.solidColor?.inks != nil })

        let after = revisions(cmyk)
        for id in [s.rgbPath, s.text, s.group, s.child] { #expect(after[id] != before[id]) }
        for id in [s.inkPath, s.plainPath, s.inkGroup] { #expect(after[id] == before[id]) }
        // The original is untouched.
        #expect(s.document.node(s.rgbPath)?.appearance.fill?.paint.solidColor == RGBAColor(hex: 0xCC3333))

        // Converting again changes nothing.
        let again = try cmyk.convertedToCMYK()
        #expect(revisions(again) == after)
    }

    @Test func convertingToRGBDropsInksAndKeepsPreviews() throws {
        let s = try sample()
        let cmyk = try s.document.convertedToCMYK()
        let rgb = cmyk.convertedToRGB()
        #expect(rgb.colorSettings.mode == .rgb)
        let a = colors(cmyk), b = colors(rgb)
        #expect(b.allSatisfy { $0.inks == nil })
        #expect(zip(a, b).allSatisfy { $0.r == $1.r && $0.g == $1.g && $0.b == $1.b && $0.a == $1.a })
        // An RGB-only document converts to RGB without touching a node.
        let plain = Document(size: CGSize(width: 10, height: 10))
        #expect(revisions(plain.convertedToRGB()) == revisions(plain))
    }

    @Test func roundTripThroughCMYKStaysCloseForInGamutColours() throws {
        let engine = try ColorFixtures.engine()
        var doc = Document(size: CGSize(width: 10, height: 10))
        let inGamut = try ColorFixtures.inGamutColors(engine)
        doc.swatches = inGamut.map { Swatch(name: "c", paint: .solid($0)) }
        let back = try doc.convertedToCMYK().convertedToRGB()
        let before = try engine.labs(inGamut), after = try engine.labs(back.swatches.compactMap(\.paint.solidColor))
        let distances = zip(before, after).map { $0.distance(to: $1) }
        #expect(distances.allSatisfy { $0 < 7 })
        #expect(distances.sorted()[distances.count / 2] < 1.7)
    }

    @Test func assigningAProfileRefreshesInkPreviewsOnly() throws {
        let s = try sample()
        let cmyk = try s.document.convertedToCMYK()
        var settings = cmyk.colorSettings
        settings.rgbProfile = .displayP3
        let assigned = try cmyk.assigningColorSettings(settings)
        #expect(assigned.colorSettings.rgbProfile == .displayP3)
        let a = colors(cmyk), b = colors(assigned)
        #expect(zip(a, b).allSatisfy { $0.inks == $1.inks })
        #expect(zip(a, b).contains { $0.r != $1.r })
        let p3 = try ColorEngine(settings: settings)
        #expect(try b.allSatisfy { try p3.refreshed($0) == $0 })
        // Refreshing again is a no-op.
        #expect(revisions(try assigned.refreshingColorPreviews()) == revisions(assigned))
        // RGB colours keep their numbers when a profile is assigned.
        var rgbSettings = s.document.colorSettings
        rgbSettings.rgbProfile = .displayP3
        let rgbAssigned = try s.document.assigningColorSettings(rgbSettings)
        #expect(rgbAssigned.node(s.rgbPath)?.appearance.fill?.paint.solidColor == RGBAColor(hex: 0xCC3333))
    }

    @Test func convertingBetweenCMYKProfilesCanPreserveNumbers() throws {
        let engine = try ColorFixtures.engine()
        var doc = Document(size: CGSize(width: 10, height: 10))
        doc.colorSettings.mode = .cmyk
        let k = try engine.cmyk(cyan: 0, magenta: 0, yellow: 0, black: 1)
        let gray = try engine.grayInk(0.4)
        let cyan = try engine.cmyk(cyan: 0.6, magenta: 0, yellow: 0, black: 0)
        let mixed = try engine.cmyk(cyan: 0.3, magenta: 0.5, yellow: 0.2, black: 0.1)
        let spot = try engine.spot(name: "Spot", tint: 0.5, cyan: 0, magenta: 0, yellow: 0, black: 0.8)
        let paper = try engine.cmyk(cyan: 0, magenta: 0, yellow: 0, black: 0)
        let rgb = RGBAColor(hex: 0x123456)
        doc.swatches = [k, gray, cyan, mixed, spot, paper, rgb].map { Swatch(name: "s", paint: .solid($0)) }
        let target = try ColorFixtures.genericCMYKCopy()

        func inks(_ d: Document) -> [InkComponents?] { d.swatches.map { $0.paint.solidColor?.inks } }

        let plain = try doc.convertedToCMYKProfile(target)
        #expect(plain.colorSettings.cmykProfile == target)
        let p = inks(plain)
        #expect(p[0] != k.inks, "without preservation black is re-separated: \(String(describing: p[0]))")
        if case .cmyk(let c, let m, let y, _)? = p[0] { #expect(c + m + y > 0) }
        #expect(p[5] == .cmyk(c: 0, m: 0, y: 0, k: 0))
        if case .spot(let name, let tint, _, _, _, _)? = p[4] { #expect(name == "Spot" && tint == 0.5) } else { Issue.record("spot lost") }
        #expect(plain.swatches[6].paint.solidColor == rgb)

        let blackKept = inks(try doc.convertedToCMYKProfile(target, preserving: .blackOnly))
        #expect(blackKept[0] == k.inks && blackKept[1] == gray.inks)
        #expect(blackKept[4] == spot.inks, "a black-only spot recipe is kept")
        #expect(blackKept[3] != mixed.inks)

        let numbers = inks(try doc.convertedToCMYKProfile(target, preserving: .numbers))
        #expect(numbers[0] == k.inks && numbers[2] == cyan.inks)
        let primariesOnly = inks(try doc.convertedToCMYKProfile(target, preserving: .purePrimaries))
        #expect(primariesOnly[0] == k.inks && primariesOnly[2] == cyan.inks)

        // Previews follow the new profile; converting to the same profile keeps every number.
        let newEngine = try ColorEngine(settings: plain.colorSettings)
        #expect(try plain.swatches.compactMap(\.paint.solidColor).allSatisfy { try newEngine.refreshed($0) == $0 })
        #expect(inks(try doc.convertedToCMYKProfile(.genericCMYK)) == inks(doc))

        if let press = ColorFixtures.installedPress {
            let converted = try doc.convertedToCMYKProfile(try press.load(), preserving: .blackOnly)
            #expect(inks(converted)[0] == k.inks)
            #expect(inks(converted)[3] != mixed.inks)
        }
    }

    @Test func convertingBetweenRGBProfilesKeepsAppearance() throws {
        var doc = Document(size: CGSize(width: 10, height: 10))
        let red = RGBAColor(r: 1, g: 0, b: 0)
        doc.swatches = [Swatch(name: "Red", paint: .solid(red))]
        let p3 = try doc.convertedToRGBProfile(.displayP3)
        let converted = try #require(p3.swatches[0].paint.solidColor)
        #expect(converted.r < 0.95 && converted.g > 0.1)
        let srgbLab = try ColorEngine(settings: doc.colorSettings).lab(red)
        let p3Lab = try ColorEngine(settings: p3.colorSettings).lab(converted)
        #expect(srgbLab.distance(to: p3Lab) < 1)
    }

    @Test func mappingColoursRewritesOnlyWhatChanges() throws {
        let s = try sample()
        let before = revisions(s.document)
        let unchanged = s.document.mappingColors { $0 }
        #expect(revisions(unchanged) == before)
        let target = RGBAColor(hex: 0x8844AA)
        let mapped = s.document.mappingColors { $0 == target ? .white : $0 }
        let after = revisions(mapped)
        #expect(after[s.child] != before[s.child] && after[s.group] != before[s.group])
        #expect(after.filter { ![s.child, s.group].contains($0.key) }.allSatisfy { before[$0.key] == $0.value })
        #expect(mapped.node(s.child)?.appearance.fill?.paint.solidColor == .white)
    }
}
