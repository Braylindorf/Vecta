import CoreGraphics
import Foundation
import Testing
import VectaCore
@testable import VectaIO

@Suite struct NativeRoundTripTests {
    @Test func documentSurvivesSaveAndOpen() throws {
        var doc = Document(size: CGSize(width: 640, height: 480))
        var star = Node.shape(.star(center: CGPoint(x: 100, y: 100), outerRadius: 50, innerRadius: 20, points: 5, rotation: 0))
        star.appearance.fill = Fill(.gradient(.blackToWhite(from: CGPoint(x: 50, y: 50), to: CGPoint(x: 150, y: 150))))
        let text = Node(content: .text(TextContent("Hello", at: CGPoint(x: 20, y: 300))), appearance: Appearance(fill: .solid(.black)))
        doc.layers[0].children = [star, .group([text], name: "Labels")]
        doc.guides = [Guide(axis: .vertical, position: 64)]
        let data = try DocumentIO.data(for: doc, format: .vecta)[0]
        let back = try DocumentIO.read(data, format: .vecta).document
        #expect(back.artboards == doc.artboards && back.guides == doc.guides)
        #expect(back.layers[0].children.count == 2)
        #expect(back.node(star.id)?.appearance == star.appearance)
        #expect(back.node(star.id)?.pathContent == star.pathContent)
        #expect(back.node(text.id)?.text == text.text)
    }

    @Test func fragmentRoundTrip() throws {
        var doc = Document(size: CGSize(width: 100, height: 100))
        let a = Node.path(.rect(CGRect(x: 0, y: 0, width: 10, height: 10)))
        doc.layers[0].children = [a]
        let fragment = try DocumentFragment(decoding: DocumentFragment(copying: [a.id], from: doc).encoded())
        #expect(fragment.nodes.count == 1 && fragment.nodes[0].pathContent == a.pathContent)
    }
}

@Suite struct NativeColorRoundTripTests {
    @Test func readingWithoutInksSkipsEngineConstruction() throws {
        // This profile makes any engine construction fail, even with a warm process-wide cache.
        var doc = Document(size: CGSize(width: 20, height: 20))
        doc.colorSettings.cmykProfile = ColorProfile(name: "Unavailable", iccData: Data([0]))
        let rgbOnly = try NativeCodec.write(doc, includePreview: false)
        #expect(try NativeCodec.read(rgbOnly).document.swatches == doc.swatches)
        doc.artboards[0].background = RGBAColor(inks: .gray(k: 0.4), preview: .black)
        // With inks and no usable profile the document still opens: inks and saved previews intact, one warning.
        let mixed = try NativeCodec.read(try NativeCodec.write(doc, includePreview: false))
        #expect(mixed.document.artboards[0].background == doc.artboards[0].background)
        #expect(mixed.warnings.count == 1)
    }

    @Test func inkValuesAndColorSettingsSurviveSaveAndOpen() throws {
        var doc = Document(size: CGSize(width: 200, height: 200))
        doc.colorSettings = ColorSettings(mode: .cmyk, cmykProfile: ColorProfile(name: "Press", iccData: try ColorProfile.genericCMYK.resolved().data),
                                          intent: .perceptual, blackPointCompensation: false)
        let engine = try doc.colorEngine()
        let richBlack = try engine.cmyk(cyan: 0.6, magenta: 0.4, yellow: 0.4, black: 1)
        let kOnly = try engine.grayInk(1)
        let spot = try engine.spot(name: "PANTONE 185 C", tint: 0.5, cyan: 0, magenta: 0.93, yellow: 0.79, black: 0)
        let solid = Node.path(.rect(CGRect(x: 0, y: 0, width: 50, height: 50)),
                              appearance: Appearance(fill: .solid(richBlack), stroke: Stroke(.solid(kOnly), width: 2)))
        let gradient = Node.path(.rect(CGRect(x: 60, y: 0, width: 50, height: 50)), appearance: Appearance(fill: .gradient(
            Gradient(stops: [GradientStop(offset: 0, color: spot), GradientStop(offset: 1, color: kOnly)], start: .zero, end: CGPoint(x: 50, y: 0)))))
        doc.layers[0].children = [solid, gradient]
        doc.swatches = [Swatch(name: "Spot", paint: .solid(spot))]
        let back = try DocumentIO.read(DocumentIO.data(for: doc, format: .vecta)[0], format: .vecta).document
        #expect(back.colorSettings == doc.colorSettings)
        #expect(back.node(solid.id)?.appearance == solid.appearance)
        #expect(back.node(solid.id)?.appearance.fill?.paint.solidColor?.inks == .cmyk(c: 0.6, m: 0.4, y: 0.4, k: 1))
        #expect(back.node(solid.id)?.appearance.stroke?.paint.solidColor?.inks == .gray(k: 1))
        #expect(back.node(gradient.id)?.appearance == gradient.appearance)
        #expect(back.swatches == doc.swatches)
    }

    @Test func fastJSONProvablyEqualsCodableAcrossExhaustiveModelCorpus() throws {
        // Verify every hand-encoded type's Mirror field check passes on the live model.
        #expect(NativeFastJSON.SchemaGuard.live.allFastPathsEnabled)

        let engine = try ColorEngine(settings: ColorSettings(mode: .cmyk))
        let cmykColor = try engine.cmyk(cyan: 0.65, magenta: 0.35, yellow: 0.15, black: 0.85, alpha: 0.9)
        let grayColor = try engine.grayInk(0.72, alpha: 0.8)
        let spotColor = try engine.spot(name: "PANTONE 286 C", tint: 0.6, cyan: 1, magenta: 0.72, yellow: 0, black: 0.06, alpha: 0.95)
        let rgbColor = RGBAColor(r: 0.125, g: 0.5, b: 0.875, a: 0.75)

        let customRGBProfile = ColorProfile(name: "Custom RGB", iccData: try ColorProfile.sRGB.resolved().data)
        let customCMYKProfile = ColorProfile(name: "Custom Press CMYK", iccData: try ColorProfile.genericCMYK.resolved().data)

        var doc = Document(
            artboards: [
                Artboard(name: "Main", frame: CGRect(x: 0, y: 0, width: 612, height: 792), background: nil),
                Artboard(name: "Tinted", frame: CGRect(x: 700, y: 0, width: 300, height: 400), background: cmykColor),
            ],
            layers: [],
            guides: [
                Guide(axis: .horizontal, position: 72.5),
                Guide(axis: .vertical, position: 144.25),
            ],
            swatches: [
                Swatch(name: "RGB", paint: .solid(rgbColor)),
                Swatch(name: "CMYK", paint: .solid(cmykColor)),
                Swatch(name: "Gray", paint: .solid(grayColor)),
                Swatch(name: "Spot", paint: .solid(spotColor)),
                Swatch(name: "Grad", paint: .gradient(Gradient(
                    kind: .radial,
                    stops: [
                        GradientStop(offset: 0, color: spotColor, midpoint: 0.25),
                        GradientStop(offset: 0.5, color: cmykColor, midpoint: 0.75),
                        GradientStop(offset: 1, color: grayColor, midpoint: 0.5),
                    ],
                    start: CGPoint(x: 50, y: 50),
                    end: CGPoint(x: 150, y: 80),
                    aspectRatio: 0.65
                ))),
            ],
            settings: DocumentSettings(units: .millimeters, gridSpacing: 28.346, gridSubdivisions: 4, scaleStrokes: true),
            assets: [:],
            colorSettings: ColorSettings(
                mode: .cmyk,
                rgbProfile: customRGBProfile,
                cmykProfile: customCMYKProfile,
                intent: .absoluteColorimetric,
                blackPointCompensation: false
            )
        )

        // Every LiveShape case
        let liveRect = Node.shape(
            .rectangle(frame: CGRect(x: 10, y: 20, width: 80, height: 50), cornerRadii: [2, 4, 6, 8], rotation: 0.35),
            appearance: Appearance(
                fills: [
                    Fill(.solid(rgbColor), opacity: 0.9, blendMode: .multiply, isVisible: true),
                    Fill(.solid(cmykColor), opacity: 0.5, blendMode: .screen, isVisible: false),
                ],
                strokes: [
                    Stroke(.solid(grayColor), width: 3.5, cap: .round, join: .bevel, miterLimit: 6.5,
                           dashes: [6, 3, 1.5, 3], dashPhase: 2.25, alignment: .inside,
                           widthProfile: [WidthStop(position: 0, left: 0.5, right: 1.0), WidthStop(position: 1, left: 1.5, right: 0.8)],
                           startArrow: .stealth, endArrow: .openTriangle, arrowScale: 1.4,
                           opacity: 0.85, blendMode: .overlay, isVisible: true),
                    Stroke(.solid(rgbColor), width: 1.25, cap: .square, join: .round, miterLimit: 12,
                           dashes: [2, 2], dashPhase: 0, alignment: .outside,
                           startArrow: .circle, endArrow: .square, arrowScale: 0.75,
                           opacity: 1, blendMode: .darken, isVisible: false),
                ],
                effects: [
                    .dropShadow(offset: CGPoint(x: 3, y: 4), blur: 5, color: cmykColor),
                    .innerShadow(offset: CGPoint(x: -2, y: 1), blur: 3, color: spotColor),
                    .outerGlow(blur: 8, color: rgbColor),
                    .gaussianBlur(radius: 2.5),
                    .feather(radius: 4.0),
                ]
            ),
            name: "LiveRect \"quotes\"\n\t\\slash"
        )
        let liveEllipse = Node.shape(
            .ellipse(frame: CGRect(x: 100, y: 20, width: 60, height: 40), rotation: -0.5),
            appearance: Appearance(
                fill: .gradient(Gradient(
                    kind: .linear,
                    stops: [
                        GradientStop(offset: 0, color: rgbColor, midpoint: 0.3),
                        GradientStop(offset: 1, color: spotColor, midpoint: 0.5),
                    ],
                    start: CGPoint(x: 100, y: 20),
                    end: CGPoint(x: 160, y: 60)
                )),
                stroke: Stroke(.solid(rgbColor), width: 2, cap: .butt, join: .miter, miterLimit: 4,
                               alignment: .center, startArrow: .bar, endArrow: .triangle, arrowScale: 1.2)
            ),
            name: "LiveEllipse"
        )
        let livePolygon = Node.shape(
            .polygon(center: CGPoint(x: 200, y: 50), radius: 30, sides: 7, rotation: 0.1),
            appearance: Appearance(fill: .solid(spotColor))
        )
        let liveStar = Node.shape(
            .star(center: CGPoint(x: 280, y: 50), outerRadius: 35, innerRadius: 14, points: 5, rotation: 0.2),
            appearance: Appearance(fill: .gradient(Gradient(
                kind: .radial,
                stops: [
                    GradientStop(offset: 0, color: cmykColor, midpoint: 0.7),
                    GradientStop(offset: 1, color: grayColor),
                ],
                start: CGPoint(x: 280, y: 50),
                end: CGPoint(x: 315, y: 50),
                aspectRatio: 0.55
            )))
        )
        let liveLine = Node.shape(
            .line(from: CGPoint(x: 10, y: 120), to: CGPoint(x: 200, y: 125)),
            appearance: Appearance(fill: nil, stroke: Stroke(.solid(.black), width: 1.5))
        )

        // Custom multi-subpath Bézier with smooth & corner anchors, evenOdd rule, hidden & locked flags
        var bezierPath = Node.path(
            VectorPath(subpaths: [
                Subpath(anchors: [
                    Anchor(point: CGPoint(x: 0, y: 0), handleIn: CGPoint(x: -10, y: 5), handleOut: CGPoint(x: 10, y: -5), kind: .smooth),
                    Anchor(point: CGPoint(x: 40, y: 20), handleIn: CGPoint(x: 30, y: 20), handleOut: CGPoint(x: 50, y: 20), kind: .corner),
                ], isClosed: true),
                Subpath(anchors: [Anchor(CGPoint(x: 5, y: 5)), Anchor(CGPoint(x: 15, y: 15))], isClosed: false),
            ]),
            appearance: Appearance(fill: .solid(rgbColor)),
            name: "Bezier",
            fillRule: .evenOdd
        )
        bezierPath.isVisible = false
        bezierPath.isLocked = true
        bezierPath.opacity = 0.42
        bezierPath.blendMode = .luminosity

        // Text: every TextFrame kind (.point, .area, .onPath) with rich runs and paragraph styles
        let pointText = Node(
            name: "PointText",
            content: .text(TextContent(
                runs: [
                    TextRun("Hello ", style: CharacterStyle(fontName: "HelveticaNeue-Bold", size: 18, tracking: 25, baselineShift: 2, fill: .solid(cmykColor), underline: true, strikethrough: false)),
                    TextRun("World", style: CharacterStyle(fontName: "HelveticaNeue-Italic", size: 14, tracking: -10, baselineShift: -1, fill: .solid(spotColor), underline: false, strikethrough: true)),
                ],
                paragraph: ParagraphStyle(alignment: .justified, leading: 22, spaceBefore: 4, spaceAfter: 6, firstLineIndent: 12),
                frame: .point,
                transform: CGAffineTransform(a: 1, b: 0.1, c: -0.1, d: 1, tx: 30, ty: 200)
            )),
            appearance: Appearance(fill: .solid(grayColor))
        )
        let areaText = Node(
            name: "AreaText",
            content: .text(TextContent(
                runs: [TextRun("Wrapped paragraph inside box")],
                paragraph: ParagraphStyle(alignment: .center, leading: nil),
                frame: .area(CGSize(width: 180, height: 90)),
                transform: CGAffineTransform(translationX: 250, y: 180)
            )),
            appearance: Appearance(fill: .solid(.black))
        )
        let curve = VectorPath(Subpath(anchors: [
            Anchor(point: CGPoint(x: 10, y: 300), handleIn: CGPoint(x: 10, y: 300), handleOut: CGPoint(x: 80, y: 240), kind: .corner),
            Anchor(point: CGPoint(x: 200, y: 300), handleIn: CGPoint(x: 130, y: 240), handleOut: CGPoint(x: 200, y: 300), kind: .corner),
        ], isClosed: false))
        let pathText = Node(
            name: "PathText",
            content: .text(TextContent(
                runs: [TextRun("Text along a curve", style: CharacterStyle(fontName: "HelveticaNeue", size: 16, fill: .solid(spotColor)))],
                paragraph: ParagraphStyle(alignment: .right),
                frame: .onPath(curve, offset: 24.5),
                transform: .identity
            )),
            appearance: Appearance(fill: .solid(cmykColor))
        )

        // Placed image with non-identity transform
        let png = IOTestHelpers.makeTestPNG(width: 6, height: 6)
        var imageNode = try DocumentIO.placeImage(png, at: CGPoint(x: 400, y: 20), in: &doc)
        imageNode.apply(CGAffineTransform(rotationAngle: 0.25))

        // Regular group and clip group
        let clipGroup = Node.group([livePolygon, liveStar], name: "ClipGroup", isClipGroup: true)
        var regularGroup = Node.group([liveLine, bezierPath, clipGroup], name: "Group", isClipGroup: false)
        regularGroup.opacity = 0.77
        regularGroup.blendMode = .hardLight

        doc.layers = [
            Layer(name: "Base Layer", children: [liveRect, liveEllipse, regularGroup], isVisible: true, isLocked: false, color: cmykColor, opacity: 0.95),
            Layer(name: "Type & Media", children: [pointText, areaText, pathText, imageNode], isVisible: false, isLocked: true, color: spotColor, opacity: 0.5),
        ]

        // Compare NativeFastJSON output against JSONEncoder output value-by-value through JSONDecoder.
        let (manifest, _) = NativeCodec.prepareManifest(for: doc)
        let fastBytes = try NativeFastJSON.encodeDocumentManifest(manifest)
        let codableBytes = try JSONEncoder().encode(manifest)

        let decodedFast = try NativeFastJSON.decodeDocumentManifest(fastBytes, threshold: 0)
        let decodedCodable = try JSONDecoder().decode(NativeCodec.ContainerManifest.self, from: codableBytes)

        #expect(decodedFast.artboards == decodedCodable.artboards)
        #expect(decodedFast.guides == decodedCodable.guides)
        #expect(decodedFast.swatches == decodedCodable.swatches)
        #expect(decodedFast.settings == decodedCodable.settings)
        #expect(decodedFast.colorSettings == decodedCodable.colorSettings)
        #expect(decodedFast.colorProfiles == decodedCodable.colorProfiles)
        #expect(decodedFast.layers.count == decodedCodable.layers.count)
        for (la, lb) in zip(decodedFast.layers, decodedCodable.layers) {
            #expect(la.id == lb.id)
            #expect(la.name == lb.name)
            #expect(la.isVisible == lb.isVisible)
            #expect(la.isLocked == lb.isLocked)
            #expect(la.color == lb.color)
            #expect(la.opacity == lb.opacity)
            #expect(la.children.count == lb.children.count)
            for (na, nb) in zip(la.children, lb.children) {
                #expect(IOTestHelpers.nodesMatch(na, nb))
            }
        }

        // Also verify full container round-trip (with binary ICC chunks) equals the original document.
        let containerData = try NativeCodec.write(doc, includePreview: false)
        let reopened = try NativeCodec.read(containerData).document
        #expect(IOTestHelpers.documentsMatch(reopened, try doc.refreshingColorPreviews()))

        // Verify fragment fast JSON matches Codable too.
        let frag = DocumentFragment(nodes: doc.layers.flatMap(\.children), assets: doc.assets)
        let fastFragBytes = try NativeFastJSON.encodeFragmentManifest(frag)
        let codableFragBytes = try JSONEncoder().encode(NativeCodec.ContainerFragmentManifest(nodes: frag.nodes))
        let decodedFastFrag = try JSONDecoder().decode(NativeCodec.ContainerFragmentManifest.self, from: fastFragBytes)
        let decodedCodableFrag = try JSONDecoder().decode(NativeCodec.ContainerFragmentManifest.self, from: codableFragBytes)
        #expect(decodedFastFrag.nodes.count == decodedCodableFrag.nodes.count)
        for (na, nb) in zip(decodedFastFrag.nodes, decodedCodableFrag.nodes) {
            #expect(IOTestHelpers.nodesMatch(na, nb))
        }

        // Verify per-type fallback: turning off any individual SchemaGuard flag (as if an unknown
        // field were added to that model type) falls back to Codable and decodes identically.
        let fallbackMutations: [(String, (inout NativeFastJSON.SchemaGuard) -> Void)] = [
            ("containerManifest", { $0.containerManifest = false }),
            ("layer", { $0.layer = false }),
            ("node", { $0.node = false }),
            ("pathContent", { $0.pathContent = false }),
            ("vectorPath", { $0.vectorPath = false }),
            ("subpath", { $0.subpath = false }),
            ("anchor", { $0.anchor = false }),
            ("groupContent", { $0.groupContent = false }),
            ("appearance", { $0.appearance = false }),
            ("fill", { $0.fill = false }),
            ("stroke", { $0.stroke = false }),
            ("rgbaColor", { $0.rgbaColor = false }),
        ]
        for (label, mutate) in fallbackMutations {
            var schema = NativeFastJSON.SchemaGuard.live
            mutate(&schema)
            let bytes = try NativeFastJSON.encodeDocumentManifest(manifest, schema: schema)
            let decoded = try JSONDecoder().decode(NativeCodec.ContainerManifest.self, from: bytes)
            #expect(decoded.layers.count == decodedCodable.layers.count, "Fallback mismatch for \(label)")
            for (la, lb) in zip(decoded.layers, decodedCodable.layers) {
                #expect(la.color == lb.color, "Layer colour mismatch for \(label)")
                for (na, nb) in zip(la.children, lb.children) {
                    #expect(IOTestHelpers.nodesMatch(na, nb), "Node mismatch for \(label)")
                }
            }
        }
    }

    @Test func customICCProfilesStoredAsDeduplicatedBinaryChunksAndLegacyInlineStillReadable() throws {
        // 1. Large custom ICC profiles are stored in ICCP binary chunks, NOT inline base64 in MNFT.
        var payloadA = Data(count: 512 * 1024)
        payloadA.withUnsafeMutableBytes { raw in
            let p = raw.bindMemory(to: UInt8.self)
            for i in 0..<p.count { p[i] = UInt8((i &* 31 &+ 17) & 0xFF) }
        }
        var payloadB = Data(count: 256 * 1024)
        payloadB.withUnsafeMutableBytes { raw in
            let p = raw.bindMemory(to: UInt8.self)
            for i in 0..<p.count { p[i] = UInt8((i &* 13 &+ 7) & 0xFF) }
        }

        var doc = Document(size: CGSize(width: 200, height: 200))
        doc.colorSettings = ColorSettings(
            mode: .cmyk,
            rgbProfile: ColorProfile(name: "Custom RGB Profile", iccData: payloadB),
            cmykProfile: ColorProfile(name: "Custom CMYK Press", iccData: payloadA),
            intent: .perceptual,
            blackPointCompensation: true
        )

        let saved = try NativeCodec.write(doc, includePreview: false)
        let parsed = try VectaContainer.parse(saved, expectedKind: .document)
        let manifestEntry = try #require(parsed.entries.first { $0.tag == .manifest })
        let profileEntries = parsed.entries.filter { $0.tag == .profile }

        #expect(profileEntries.count == 2)
        // Manifest JSON stays tiny because ICC bytes are in binary ICCP chunks, not base64 in JSON.
        #expect(manifestEntry.expandedLength < 16_384)
        let manifestJSON = try parsed.readPayload(manifestEntry)
        let manifestStr = String(decoding: manifestJSON, as: UTF8.self)
        #expect(!manifestStr.contains("\"iccData\""))

        let reopened = try NativeCodec.read(saved).document
        #expect(reopened.colorSettings == doc.colorSettings)
        #expect(reopened.colorSettings.rgbProfile.iccData == payloadB)
        #expect(reopened.colorSettings.cmykProfile.iccData == payloadA)

        // 2. Deduplication: identical ICC profile bytes emit only ONE ICCP chunk.
        var dedupDoc = Document(size: CGSize(width: 100, height: 100))
        dedupDoc.colorSettings = ColorSettings(
            mode: .cmyk,
            rgbProfile: ColorProfile(name: "Shared A", iccData: payloadA),
            cmykProfile: ColorProfile(name: "Shared B", iccData: payloadA)
        )
        let dedupSaved = try NativeCodec.write(dedupDoc, includePreview: false)
        let dedupParsed = try VectaContainer.parse(dedupSaved, expectedKind: .document)
        let dedupProfileEntries = dedupParsed.entries.filter { $0.tag == .profile }
        #expect(dedupProfileEntries.count == 1)

        let dedupReopened = try NativeCodec.read(dedupSaved).document
        #expect(dedupReopened.colorSettings == dedupDoc.colorSettings)
        #expect(dedupReopened.colorSettings.rgbProfile.iccData == payloadA)
        #expect(dedupReopened.colorSettings.cmykProfile.iccData == payloadA)

        // 3. Backwards compatibility: older container with inline base64 iccData in MNFT and no ICCP chunks still opens.
        let legacyInlineManifest = NativeCodec.ContainerManifest(
            artboards: doc.artboards,
            layers: doc.layers,
            guides: doc.guides,
            swatches: doc.swatches,
            settings: doc.settings,
            colorSettings: doc.colorSettings,
            colorProfiles: nil
        )
        let legacyManifestBytes = try JSONEncoder().encode(legacyInlineManifest)
        let legacyContainer = try VectaContainer.encode(
            kind: .document,
            chunks: [VectaContainer.WriteChunk(tag: .manifest, payload: legacyManifestBytes, preferredCodec: .lz4)]
        )
        let legacyReopened = try NativeCodec.read(legacyContainer).document
        #expect(legacyReopened.colorSettings == doc.colorSettings)
        #expect(legacyReopened.colorSettings.rgbProfile.iccData == payloadB)
        #expect(legacyReopened.colorSettings.cmykProfile.iccData == payloadA)
    }
}
