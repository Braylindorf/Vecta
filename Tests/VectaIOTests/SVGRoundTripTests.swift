import CoreGraphics
import Foundation
import Testing
import VectaCore
@testable import VectaIO
import VectaRender

@Suite struct SVGRoundTripTests {
    @Test func exportRegionsPrecisionHiddenNodesAndPrimitives() throws {
        var doc = Document(artboards: [
            Artboard(name: "Board 1", frame: CGRect(x: 0, y: 0, width: 200, height: 150)),
            Artboard(name: "Board 2", frame: CGRect(x: 300, y: 0, width: 100, height: 100)),
        ])

        let rect = Node.shape(
            .rectangle(frame: CGRect(x: 10.500, y: 20.000, width: 50.1234, height: 30), cornerRadii: [5, 5, 5, 5], rotation: 0),
            appearance: Appearance(fill: .solid(RGBAColor(hex: 0x2244AA)), stroke: nil),
            name: "Card"
        )
        let circle = Node.shape(.ellipse(frame: CGRect(x: 80, y: 20, width: 40, height: 40), rotation: 0))
        let line = Node.shape(.line(from: CGPoint(x: 10, y: 100), to: CGPoint(x: 180, y: 100)),
                              appearance: Appearance(fill: nil, stroke: Stroke(.solid(.black), width: 2, cap: .round, dashes: [6, 3], dashPhase: 1)))
        var hiddenNode = Node.shape(.rectangle(frame: CGRect(x: 0, y: 0, width: 5, height: 5), cornerRadii: [0, 0, 0, 0], rotation: 0), name: "SecretHidden")
        hiddenNode.isVisible = false

        var hiddenLayer = Layer(name: "Hidden Layer", children: [Node.path(.rect(CGRect(x: 0, y: 0, width: 10, height: 10)), name: "InvisibleObj")], isVisible: false)
        hiddenLayer.isVisible = false

        doc.layers = [Layer(name: "Main", children: [rect, circle, line, hiddenNode]), hiddenLayer]

        let opts = ExportOptions(scope: .artboards([0, 1]), precision: 2)
        let files = try DocumentIO.data(for: doc, format: .svg, options: opts)
        #expect(files.count == 2)

        let svg0 = String(decoding: files[0], as: UTF8.self)
        #expect(svg0.contains(#"viewBox="0 0 200 150""#))
        #expect(svg0.contains(#"<rect x="10.5" y="20" width="50.12" height="30" rx="5""#)) // no trailing zeros!
        #expect(svg0.contains(#"<circle cx="100" cy="40" r="20""#))
        #expect(svg0.contains(#"<line x1="10" y1="100" x2="180" y2="100""#))
        #expect(svg0.contains(#"stroke-dasharray="6 3""#))
        #expect(svg0.contains(#"stroke-dashoffset="1""#))
        #expect(!svg0.contains("SecretHidden"))
        #expect(!svg0.contains("Hidden Layer"))
        #expect(!svg0.contains("InvisibleObj"))

        let svg1 = String(decoding: files[1], as: UTF8.self)
        #expect(svg1.contains(#"viewBox="300 0 100 100""#))

        // Selection and artwork scopes
        let selFiles = try DocumentIO.data(for: doc, format: .svg, options: ExportOptions(scope: .selection([rect.id])))
        #expect(selFiles.count == 1)
        let selSVG = String(decoding: selFiles[0], as: UTF8.self)
        #expect(selSVG.contains("Card"))
        #expect(!selSVG.contains("<circle"))

        let artFiles = try DocumentIO.data(for: doc, format: .svg, options: ExportOptions(scope: .artwork))
        #expect(artFiles.count == 1)
    }

    @Test func exportTextAsElementsAndAsOutlines() throws {
        var doc = Document(size: CGSize(width: 240, height: 80))
        let text = Node(
            content: .text(TextContent("Vecta", style: CharacterStyle(fontName: "HelveticaNeue-Bold", size: 28), at: CGPoint(x: 20, y: 50))),
            appearance: Appearance(fill: .solid(RGBAColor(hex: 0x112233)))
        )
        doc.layers[0].children = [text]

        let asTextData = try DocumentIO.data(for: doc, format: .svg, options: ExportOptions(outlineText: false))[0]
        let asText = String(decoding: asTextData, as: UTF8.self)
        #expect(asText.contains("<text "))
        #expect(asText.contains(">Vecta</text>"))

        let asOutlineData = try DocumentIO.data(for: doc, format: .svg, options: ExportOptions(outlineText: true))[0]
        let asOutline = String(decoding: asOutlineData, as: UTF8.self)
        #expect(!asOutline.contains("<text"))
        #expect(asOutline.contains("<path d="))

        // Outlined text round-trips pixel-identically!
        let reimportedOutlines = try DocumentIO.read(asOutlineData, format: .svg).document
        let diff = IOTestHelpers.compareRendered(doc, reimportedOutlines, region: doc.artboards[0].frame, scale: 1)
        #expect(diff.meanChannelDiff < 1.5)
        #expect(diff.mismatchedPixelFraction < 0.01)
    }

    @Test func exportInsideOutsideStrokesArrowheadsAndBlendModes() throws {
        var doc = Document(size: CGSize(width: 240, height: 140))

        let insideBox = Node.shape(
            .rectangle(frame: CGRect(x: 15, y: 15, width: 60, height: 50), cornerRadii: [0, 0, 0, 0], rotation: 0),
            appearance: Appearance(fill: .solid(RGBAColor(hex: 0xFFEEAA)),
                                   stroke: Stroke(.solid(RGBAColor(hex: 0xCC2222)), width: 6, alignment: .inside))
        )
        let outsideBox = Node.shape(
            .rectangle(frame: CGRect(x: 100, y: 15, width: 60, height: 50), cornerRadii: [0, 0, 0, 0], rotation: 0),
            appearance: Appearance(fill: .solid(RGBAColor(hex: 0xAAEEFF)),
                                   stroke: Stroke(.solid(RGBAColor(hex: 0x2244CC)), width: 6, alignment: .outside))
        )
        let arrowLine = Node.shape(
            .line(from: CGPoint(x: 20, y: 105), to: CGPoint(x: 200, y: 105)),
            appearance: Appearance(fill: nil,
                                   stroke: Stroke(.solid(.black), width: 3, cap: .round, startArrow: .circle, endArrow: .triangle))
        )
        let variableWidthLine = Node.path(
            .line(from: CGPoint(x: 20, y: 125), to: CGPoint(x: 200, y: 125)),
            appearance: Appearance(
                fill: nil,
                stroke: Stroke(.solid(RGBAColor(hex: 0x117733)), width: 4,
                               widthProfile: [WidthStop(position: 0, left: 0.5, right: 0.5), WidthStop(position: 1, left: 1.5, right: 1.5)])
            )
        )
        var blended = Node.shape(
            .ellipse(frame: CGRect(x: 165, y: 20, width: 55, height: 55), rotation: 0),
            appearance: Appearance(fill: .solid(RGBAColor(hex: 0xFF6600)))
        )
        blended.opacity = 0.65
        blended.blendMode = .multiply

        doc.layers[0].children = [insideBox, outsideBox, arrowLine, variableWidthLine, blended]

        let svgData = try DocumentIO.data(for: doc, format: .svg)[0]
        let svgStr = String(decoding: svgData, as: UTF8.self)
        #expect(svgStr.contains("mix-blend-mode:multiply"))
        // Variable-width stroke converted to filled outline path (fill="#117733", no stroke="#117733")
        #expect(svgStr.contains(##"fill="#117733""##))
        #expect(!svgStr.contains(##"stroke="#117733""##))

        let roundTripped = try DocumentIO.read(svgData, format: .svg).document
        let diff = IOTestHelpers.compareRendered(doc, roundTripped, region: doc.artboards[0].frame, scale: 1)
        #expect(diff.meanChannelDiff < 2.0)
        #expect(diff.mismatchedPixelFraction < 0.02)
    }

    @Test func fullDocumentSVGRoundTripModelAndPixelAgreement() throws {
        var doc = Document(size: CGSize(width: 260, height: 200))

        // Layer 1: Gradients (linear + elliptical radial), rounded rect, star, clip group
        let gradRect = Node.shape(
            .rectangle(frame: CGRect(x: 12, y: 12, width: 100, height: 70), cornerRadii: [10, 10, 10, 10], rotation: 0),
            appearance: Appearance(
                fill: .gradient(Gradient(
                    kind: .linear,
                    stops: [
                        GradientStop(offset: 0, color: RGBAColor(hex: 0x2E86DE)),
                        GradientStop(offset: 1, color: RGBAColor(hex: 0x10AC84)),
                    ],
                    start: CGPoint(x: 12, y: 12),
                    end: CGPoint(x: 112, y: 82)
                )),
                stroke: Stroke(.solid(RGBAColor(hex: 0x222222)), width: 2)
            ),
            name: "HeroCard"
        )

        let radialOval = Node.shape(
            .ellipse(frame: CGRect(x: 130, y: 15, width: 110, height: 65), rotation: 0),
            appearance: Appearance(
                fill: .gradient(Gradient(
                    kind: .radial,
                    stops: [
                        GradientStop(offset: 0, color: RGBAColor(hex: 0xFFF200)),
                        GradientStop(offset: 1, color: RGBAColor(hex: 0xFF3838)),
                    ],
                    start: CGPoint(x: 185, y: 47.5),
                    end: CGPoint(x: 240, y: 47.5),
                    aspectRatio: 0.6
                ))
            )
        )

        let star = Node.shape(
            .star(center: CGPoint(x: 60, y: 145), outerRadius: 38, innerRadius: 16, points: 5, rotation: 0),
            appearance: Appearance(fill: .solid(RGBAColor(hex: 0x8E44AD)), stroke: Stroke(.solid(.black), width: 1.5, join: .round))
        )

        // Clip group: big teal rect clipped by a circle
        let clippedContent = Node.path(.rect(CGRect(x: 115, y: 100, width: 70, height: 70)),
                                       appearance: Appearance(fill: .solid(RGBAColor(hex: 0x16A085))))
        let clipCircle = Node.shape(.ellipse(frame: CGRect(x: 125, y: 110, width: 50, height: 50), rotation: 0),
                                    appearance: Appearance())
        let clipGroup = Node.group([clippedContent, clipCircle], name: "BadgeClip", isClipGroup: true)

        // Embedded PNG image
        let pngBytes = IOTestHelpers.makeTestPNG(width: 12, height: 12)
        let imgNode = try DocumentIO.placeImage(pngBytes, at: CGPoint(x: 205, y: 115), in: &doc)

        // Layer 2: Drop-shadowed shape + text
        var shadowed = Node.shape(
            .rectangle(frame: CGRect(x: 200, y: 145, width: 42, height: 32), cornerRadii: [4, 4, 4, 4], rotation: 0),
            appearance: Appearance(fills: [Fill(.solid(RGBAColor(hex: 0xE67E22)))],
                                   strokes: [],
                                   effects: [.dropShadow(offset: CGPoint(x: 3, y: 4), blur: 3, color: RGBAColor(white: 0, a: 0.4))])
        )
        shadowed.opacity = 0.9

        doc.layers = [
            Layer(name: "Artwork", children: [gradRect, radialOval, star, clipGroup, imgNode]),
            Layer(name: "Overlay", children: [shadowed]),
        ]

        // Export to SVG and import back
        let svgData = try DocumentIO.data(for: doc, format: .svg)[0]
        let importedResult = try DocumentIO.read(svgData, format: .svg, name: "RoundTrip")
        #expect(importedResult.warnings.isEmpty)
        let back = importedResult.document

        // Model assertions
        #expect(back.artboards[0].frame == doc.artboards[0].frame)
        #expect(back.layers.count == 2)
        #expect(back.layers[0].name == "Artwork")
        #expect(back.layers[1].name == "Overlay")
        #expect(back.layers[0].children.count == 5)
        // LiveShape survived round trip!
        if case .rectangle(_, let radii, _) = back.layers[0].children[0].pathContent?.liveShape {
            #expect(abs(radii[0] - 10) < 1e-3)
        } else { Issue.record("Expected rounded rect LiveShape to survive SVG round-trip") }
        if case .star(_, _, _, let pts, _) = back.layers[0].children[2].pathContent?.liveShape {
            #expect(pts == 5)
        } else { Issue.record("Expected star LiveShape to survive SVG round-trip") }
        #expect(back.layers[0].children[3].group?.isClipGroup == true)
        #expect(back.assets.values.first?.data == pngBytes)
        #expect(back.layers[1].children[0].appearance.effects.count == 1)

        // Pixel-by-pixel QuartzRenderer comparison
        let diff = IOTestHelpers.compareRendered(doc, back, region: doc.artboards[0].frame, scale: 1.0)
        #expect(diff.meanChannelDiff < 1.5)
        #expect(diff.mismatchedPixelFraction < 0.01)
    }

    // MARK: - Item 3: Exact text whitespace & line-break round-trip

    @Test func textWhitespaceRunsLeadingTrailingConsecutiveSpacesAndLineBreaksRoundTrip() throws {
        var doc = Document(size: CGSize(width: 400, height: 300))

        // 1. Two differently coloured runs with boundary space: "SVG " + "round trip"
        let twoRuns = Node(
            name: "TwoRuns",
            content: .text(TextContent(
                runs: [
                    TextRun("SVG ", style: CharacterStyle(size: 20, fill: .solid(RGBAColor(hex: 0xCC2222)))),
                    TextRun("round trip", style: CharacterStyle(size: 20, fill: .solid(RGBAColor(hex: 0x2244CC)))),
                ],
                transform: CGAffineTransform(translationX: 10, y: 30)
            )),
            appearance: Appearance(fill: .solid(.black))
        )

        // 2. Leading, trailing, and consecutive spaces in single run
        let spacedSingle = Node(
            name: "SpacedSingle",
            content: .text(TextContent("  hello   world  ", style: CharacterStyle(size: 16), at: CGPoint(x: 10, y: 70))),
            appearance: Appearance(fill: .solid(.black))
        )

        // 3. Consecutive spaces across differently coloured runs ("A  " + "  B")
        let doubleGapRuns = Node(
            name: "DoubleGap",
            content: .text(TextContent(
                runs: [
                    TextRun("A  ", style: CharacterStyle(size: 16, fill: .solid(RGBAColor(hex: 0x118822)))),
                    TextRun("  B", style: CharacterStyle(size: 16, fill: .solid(RGBAColor(hex: 0x882211)))),
                ],
                transform: CGAffineTransform(translationX: 10, y: 110)
            )),
            appearance: Appearance(fill: .solid(.black))
        )

        // 4. Multi-line text with leading/trailing spaces, consecutive spaces, blank line, and trailing newline
        let multiLine = Node(
            name: "MultiLine",
            content: .text(TextContent(
                runs: [
                    TextRun("Line 1\n  indented   line  \n\nLast\n", style: CharacterStyle(size: 14)),
                ],
                paragraph: ParagraphStyle(leading: 20),
                transform: CGAffineTransform(translationX: 10, y: 150)
            )),
            appearance: Appearance(fill: .solid(.black))
        )

        // 5. Leading newline
        let leadingNewline = Node(
            name: "LeadingNL",
            content: .text(TextContent(
                runs: [TextRun("\nAfter blank", style: CharacterStyle(size: 14))],
                paragraph: ParagraphStyle(leading: 18),
                transform: CGAffineTransform(translationX: 200, y: 30)
            )),
            appearance: Appearance(fill: .solid(.black))
        )

        doc.layers[0].children = [twoRuns, spacedSingle, doubleGapRuns, multiLine, leadingNewline]

        let svgData = try DocumentIO.data(for: doc, format: .svg)[0]
        let back = try DocumentIO.read(svgData, format: .svg).document
        let nodes = back.layers[0].children
        #expect(nodes.count == 5)

        let backTwo = try #require(nodes[0].text)
        #expect(backTwo.string == "SVG round trip")
        #expect(backTwo.runs.count == 2)
        #expect(backTwo.runs[0].text == "SVG ")
        #expect(backTwo.runs[1].text == "round trip")
        #expect(backTwo.runs[0].style.fill?.solidColor == RGBAColor(hex: 0xCC2222))
        #expect(backTwo.runs[1].style.fill?.solidColor == RGBAColor(hex: 0x2244CC))

        #expect(nodes[1].text?.string == "  hello   world  ")
        #expect(nodes[2].text?.string == "A    B")
        #expect(nodes[3].text?.string == "Line 1\n  indented   line  \n\nLast\n")
        #expect(nodes[4].text?.string == "\nAfter blank")
    }

    // MARK: - Item 4: Ink values and colour mode round-trip through SVG

    @Test func svgChecksTheWorkingProfileAndSkipsIdenticalSRGB() throws {
        var doc = Document(size: CGSize(width: 20, height: 20))
        doc.layers[0].children = [.path(.rect(CGRect(x: 0, y: 0, width: 10, height: 10)),
                                        appearance: Appearance(fill: .solid(RGBAColor(hex: 0x3761AD))))]
        let srgb = try DocumentIO.data(for: doc, format: .svg)
        doc.colorSettings.rgbProfile = ColorProfile(name: "Embedded sRGB", iccData: try ColorProfile.sRGB.resolved().data)
        #expect(try DocumentIO.data(for: doc, format: .svg) == srgb)
        doc.colorSettings.rgbProfile = ColorProfile(name: "Broken", iccData: Data([0]))
        #expect(throws: ColorEngineError.self) { try DocumentIO.data(for: doc, format: .svg) }
    }

    @Test func inkValuesAndDocumentColorModeRoundTripThroughSVG() throws {
        var doc = Document(size: CGSize(width: 240, height: 160))
        doc.colorSettings = ColorSettings(mode: .cmyk, intent: .perceptual, blackPointCompensation: false)
        let engine = try ColorEngine(settings: doc.colorSettings)

        let richBlack = try engine.cmyk(cyan: 0.6, magenta: 0.4, yellow: 0.4, black: 1)
        let kOnly = try engine.grayInk(0.85)
        let spotRed = try engine.spot(name: "PANTONE 185 C", tint: 0.65, cyan: 0, magenta: 0.93, yellow: 0.79, black: 0)
        let shadowInk = try engine.cmyk(cyan: 0, magenta: 0, yellow: 0, black: 0.7, alpha: 0.5)

        let solidBox = Node.shape(
            .rectangle(frame: CGRect(x: 10, y: 10, width: 60, height: 50), cornerRadii: [0, 0, 0, 0], rotation: 0),
            appearance: Appearance(
                fills: [Fill(.solid(richBlack))],
                strokes: [Stroke(.solid(kOnly), width: 3)],
                effects: [.dropShadow(offset: CGPoint(x: 2, y: 3), blur: 2, color: shadowInk)]
            )
        )
        let spotGrad = Node.shape(
            .rectangle(frame: CGRect(x: 90, y: 10, width: 80, height: 50), cornerRadii: [0, 0, 0, 0], rotation: 0),
            appearance: Appearance(fill: .gradient(Gradient(
                kind: .linear,
                stops: [
                    GradientStop(offset: 0, color: spotRed),
                    GradientStop(offset: 1, color: kOnly),
                ],
                start: CGPoint(x: 90, y: 10),
                end: CGPoint(x: 170, y: 10)
            )))
        )
        let spotText = Node(
            content: .text(TextContent(
                runs: [
                    TextRun("Ink ", style: CharacterStyle(size: 18, fill: .solid(spotRed))),
                    TextRun("black", style: CharacterStyle(size: 18, fill: .solid(kOnly))),
                ],
                transform: CGAffineTransform(translationX: 10, y: 110)
            )),
            appearance: Appearance(fill: .solid(richBlack))
        )

        doc.layers[0].children = [solidBox, spotGrad, spotText]

        let svgData = try DocumentIO.data(for: doc, format: .svg)[0]
        let svgStr = String(decoding: svgData, as: UTF8.self)
        // Standard sRGB preview hex is written alongside Vecta ink attributes.
        #expect(svgStr.contains(#"data-vecta-color-mode="cmyk""#))
        #expect(svgStr.contains("data-vecta-fill-ink=\"cmyk("))
        #expect(svgStr.contains("data-vecta-stroke-ink=\"gray("))
        #expect(svgStr.contains("data-vecta-stop-ink=\"spot('PANTONE 185 C'"))
        #expect(svgStr.contains("fill=\"\(richBlack.hexString)\""))

        let back = try DocumentIO.read(svgData, format: .svg).document
        #expect(back.colorSettings.mode == .cmyk)
        #expect(back.colorSettings.intent == .perceptual)
        #expect(back.colorSettings.blackPointCompensation == false)

        let backBox = back.layers[0].children[0]
        let backFill = try #require(backBox.appearance.fill?.paint.solidColor)
        let backStroke = try #require(backBox.appearance.stroke?.paint.solidColor)
        #expect(backFill.inks == .cmyk(c: 0.6, m: 0.4, y: 0.4, k: 1))
        #expect(backStroke.inks == .gray(k: 0.85))
        // Previews were computed by ColorEngine for the document's ColorSettings.
        #expect(abs(backFill.r - richBlack.r) < 1e-6 && abs(backFill.g - richBlack.g) < 1e-6 && abs(backFill.b - richBlack.b) < 1e-6)
        #expect(abs(backStroke.r - kOnly.r) < 1e-6 && abs(backStroke.g - kOnly.g) < 1e-6 && abs(backStroke.b - kOnly.b) < 1e-6)

        if case .dropShadow(_, _, let dsColor) = backBox.appearance.effects.first {
            #expect(dsColor.inks == .cmyk(c: 0, m: 0, y: 0, k: 0.7))
            #expect(abs(dsColor.a - 0.5) < 1e-3)
        } else {
            Issue.record("Expected dropShadow effect with inks")
        }

        let backGrad = try #require(back.layers[0].children[1].appearance.fill?.paint.gradient)
        #expect(backGrad.stops[0].color.inks == .spot(name: "PANTONE 185 C", tint: 0.65, c: 0, m: 0.93, y: 0.79, k: 0))
        #expect(backGrad.stops[1].color.inks == .gray(k: 0.85))

        let backText = try #require(back.layers[0].children[2].text)
        #expect(backText.string == "Ink black")
        #expect(backText.runs[0].style.fill?.solidColor?.inks == .spot(name: "PANTONE 185 C", tint: 0.65, c: 0, m: 0.93, y: 0.79, k: 0))
        #expect(backText.runs[1].style.fill?.solidColor?.inks == .gray(k: 0.85))
    }

    // MARK: - Item 6: 50,000-element SVG import + native .vecta save & reopen benchmark

    @Test func largeSVGImportAndNativeSaveReopenBenchmark() throws {
        #if DEBUG
        let count = 2_000
        #else
        let count = 50_000
        #endif

        var svg = String()
        svg.reserveCapacity(count * 80 + 512)
        svg += "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"2000\" height=\"2000\" viewBox=\"0 0 2000 2000\">\n"
        svg += "<style>.s0{fill:#336699}.s1{fill:#cc4422}.s2{fill:#228855}</style>\n"
        for i in 0..<count {
            let x = (i % 250) * 8
            let y = (i / 250) * 10
            let cls = i % 3
            if i.isMultiple(of: 2) {
                svg += "<rect x=\"\(x)\" y=\"\(y)\" width=\"6\" height=\"8\" class=\"s\(cls)\"/>\n"
            } else {
                svg += "<path d=\"M\(x) \(y) L\(x + 6) \(y) L\(x + 3) \(y + 8) Z\" class=\"s\(cls)\"/>\n"
            }
        }
        svg += "</svg>\n"
        let svgData = Data(svg.utf8)

        let clock = ContinuousClock()

        let t0 = clock.now
        let imported = try DocumentIO.read(svgData, format: .svg, name: "Bench50k")
        let importDur = t0.duration(to: clock.now)

        let doc = imported.document
        #expect(doc.layers.first?.children.count == count)

        let t1 = clock.now
        let vectaData = try DocumentIO.data(for: doc, format: .vecta)[0]
        let saveDur = t1.duration(to: clock.now)

        let t2 = clock.now
        let reopened = try DocumentIO.read(vectaData, format: .vecta).document
        let reopenDur = t2.duration(to: clock.now)

        #expect(reopened.layers.first?.children.count == count)

        func toMs(_ d: Duration) -> Double {
            Double(d.components.seconds) * 1000.0 + Double(d.components.attoseconds) / 1e15
        }
        print("VECTA_50K_BENCHMARK: elements=\(count) svgBytes=\(svgData.count) vectaBytes=\(vectaData.count) importMs=\(String(format: "%.1f", toMs(importDur))) saveMs=\(String(format: "%.1f", toMs(saveDur))) reopenMs=\(String(format: "%.1f", toMs(reopenDur)))")
    }
}
