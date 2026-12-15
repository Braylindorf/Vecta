import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import VectaCore
@testable import VectaIO
import VectaRender

// MARK: - Shared test helpers (PNG synthesis + QuartzRenderer pixel comparison)

enum IOTestHelpers {
    /// Generates a deterministic uncompressed-style RGBA PNG in memory using Apple frameworks.
    static func makeTestPNG(width: Int = 8, height: Int = 8) -> Data {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setFillColor(CGColor(srgbRed: 0.2, green: 0.5, blue: 0.9, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(CGColor(srgbRed: 0.95, green: 0.25, blue: 0.2, alpha: 1))
        ctx.fill(CGRect(x: 1, y: 1, width: max(1, width / 2), height: max(1, height / 2)))
        let img = ctx.makeImage()!
        let mutable = NSMutableData()
        let dest = CGImageDestinationCreateWithData(mutable, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, img, nil)
        CGImageDestinationFinalize(dest)
        return mutable as Data
    }

    struct PixelDiff {
        var meanChannelDiff: Double
        var maxChannelDiff: Int
        var mismatchedPixelFraction: Double
    }

    /// Renders `a` and `b` via `QuartzRenderer.image(of:options:)` and compares RGBA pixels.
    static func compareRendered(_ a: Document, _ b: Document, region: CGRect, scale: Double = 1.0,
                                channelTolerance: Int = 4) -> PixelDiff {
        let opts = ArtworkRenderOptions(region: region, scale: scale, background: .white)
        let imgA = QuartzRenderer.image(of: a, options: opts)!
        let imgB = QuartzRenderer.image(of: b, options: opts)!
        let bytesA = rgbaBytes(of: imgA)
        let bytesB = rgbaBytes(of: imgB)
        precondition(bytesA.count == bytesB.count)
        let pixelCount = bytesA.count / 4
        var sumDiff = 0
        var maxDiff = 0
        var mismatchedPixels = 0
        for p in 0..<pixelCount {
            let base = p * 4
            var pixelMax = 0
            for c in 0..<4 {
                let d = abs(Int(bytesA[base + c]) - Int(bytesB[base + c]))
                sumDiff += d
                if d > maxDiff { maxDiff = d }
                if d > pixelMax { pixelMax = d }
            }
            if pixelMax > channelTolerance { mismatchedPixels += 1 }
        }
        return PixelDiff(
            meanChannelDiff: Double(sumDiff) / Double(max(bytesA.count, 1)),
            maxChannelDiff: maxDiff,
            mismatchedPixelFraction: Double(mismatchedPixels) / Double(max(pixelCount, 1))
        )
    }

    private static func rgbaBytes(of image: CGImage) -> [UInt8] {
        let w = image.width, h = image.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        bytes.withUnsafeMutableBytes { raw in
            let ctx = CGContext(
                data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return bytes
    }

    /// Deep structural equality for documents, comparing all persisted fields (ignoring runtime `Node.revision`).
    static func documentsMatch(_ a: Document, _ b: Document) -> Bool {
        guard a.artboards == b.artboards,
              a.guides == b.guides,
              a.swatches == b.swatches,
              a.settings == b.settings,
              a.colorSettings == b.colorSettings,
              a.layers.count == b.layers.count,
              a.assets.count == b.assets.count else { return false }
        for (id, assetA) in a.assets {
            guard let assetB = b.assets[id], assetA.data == assetB.data else { return false }
        }
        for (la, lb) in zip(a.layers, b.layers) {
            guard la.id == lb.id, la.name == lb.name, la.isVisible == lb.isVisible,
                  la.isLocked == lb.isLocked, la.color == lb.color, la.opacity == lb.opacity,
                  la.children.count == lb.children.count else { return false }
            for (na, nb) in zip(la.children, lb.children) {
                if !nodesMatch(na, nb) { return false }
            }
        }
        return true
    }

    static func nodesMatch(_ a: Node, _ b: Node) -> Bool {
        guard a.id == b.id, a.name == b.name, a.isVisible == b.isVisible, a.isLocked == b.isLocked,
              a.opacity == b.opacity, a.blendMode == b.blendMode, a.appearance == b.appearance else { return false }
        switch (a.content, b.content) {
        case (.path(let pa), .path(let pb)): return pa == pb
        case (.text(let ta), .text(let tb)): return ta == tb
        case (.image(let ia), .image(let ib)): return ia == ib
        case (.group(let ga), .group(let gb)):
            guard ga.isClipGroup == gb.isClipGroup, ga.children.count == gb.children.count else { return false }
            return zip(ga.children, gb.children).allSatisfy(nodesMatch)
        default: return false
        }
    }
}

// MARK: - Native .vecta container tests

@Suite struct NativeContainerTests {
    @Test func crc32MatchesIEEEStandardVector() {
        let vector = Data("123456789".utf8)
        #expect(VectaCRC32.checksum(vector) == 0xCBF4_3926)
        #expect(VectaCRC32.checksum(Data()) == 0)
    }

    @Test func binaryContainerStructureRawAssetsAndPreview() throws {
        var doc = Document(size: CGSize(width: 200, height: 150))
        let rect = Node.shape(
            .rectangle(frame: CGRect(x: 10, y: 10, width: 80, height: 60), cornerRadii: [8, 8, 8, 8], rotation: 0),
            appearance: Appearance(fill: .solid(RGBAColor(hex: 0x3366CC)), stroke: Stroke(.solid(.black), width: 2))
        )
        let pngBytes = IOTestHelpers.makeTestPNG(width: 16, height: 16)
        let imageNode = try DocumentIO.placeImage(pngBytes, at: CGPoint(x: 100, y: 20), in: &doc)
        doc.layers[0].children = [rect, imageNode]

        let saved = try DocumentIO.data(for: doc, format: .vecta)[0]
        #expect(VectaContainer.hasMagic(saved))

        // Verify chunk directory: MNFT (compressed), ASST (raw, exact bytes), PREV (raw PNG).
        let parsed = try VectaContainer.parse(saved, expectedKind: .document)
        #expect(parsed.majorVersion == 1)
        #expect(parsed.entries.contains { $0.tag == .manifest })
        let assetEntry = try #require(parsed.entries.first { $0.tag == .asset })
        #expect(assetEntry.codecByte == VectaContainer.Codec.raw.rawValue)
        #expect(assetEntry.storedLength == pngBytes.count)
        // Exact original PNG bytes appear verbatim in the file (never base64, never recompressed).
        let storedAssetSlice = saved[assetEntry.offset..<(assetEntry.offset + assetEntry.storedLength)]
        #expect(Data(storedAssetSlice) == pngBytes)

        // Optional PNG preview chunk is valid PNG data.
        let previewPNG = try #require(try NativeCodec.readPreviewPNG(from: saved))
        #expect(previewPNG.prefix(4) == Data([0x89, 0x50, 0x4E, 0x47]))
        let previewAsset = try #require(ImageAsset(data: previewPNG))
        #expect(previewAsset.pixelSize.width > 0 && previewAsset.pixelSize.height > 0)

        // Full round-trip + QuartzRenderer pixel-exact comparison.
        let reopened = try DocumentIO.read(saved, format: .vecta).document
        #expect(IOTestHelpers.documentsMatch(reopened, doc))
        #expect(reopened.assets.values.first?.data == pngBytes)

        let diff = IOTestHelpers.compareRendered(doc, reopened, region: doc.artboards[0].frame)
        #expect(diff.maxChannelDiff == 0)
        #expect(diff.mismatchedPixelFraction == 0)
    }

    @Test func nativePreviewCarriesWorkingSpacePixelsAndProfile() throws {
        var doc = Document(size: CGSize(width: 16, height: 16))
        doc.colorSettings.rgbProfile = .displayP3
        let color = RGBAColor(r: 0.02, g: 0.95, b: 0.15)
        doc.artboards[0].background = color
        let saved = try NativeCodec.write(doc, includePreview: true)
        let png = try #require(try NativeCodec.readPreviewPNG(from: saved))
        let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        #expect(properties?[kCGImagePropertyProfileName] as? String == "Display P3")
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let space = try #require(image.colorSpace)
        let pixel = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                           space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        pixel.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let samples = try #require(pixel.data).assumingMemoryBound(to: UInt8.self)
        #expect(zip(0..<4, [5, 242, 38, 255]).allSatisfy { abs(Int(samples[$0]) - $1) <= 1 })
    }

    @Test func readerSkipsUnknownChunksAndNewerMinorVersion() throws {
        var doc = Document(size: CGSize(width: 120, height: 80))
        doc.layers[0].children = [Node.shape(.ellipse(frame: CGRect(x: 10, y: 10, width: 50, height: 40), rotation: 0))]

        let manifestJSON = try JSONEncoder().encode(NativeCodec.ContainerManifest(
            artboards: doc.artboards, layers: doc.layers, guides: doc.guides,
            swatches: doc.swatches, settings: doc.settings
        ))

        // Build a v1.7 file containing an unknown `XXXX` chunk (and even patch its codec byte to an unknown codec 99).
        var data = try VectaContainer.encode(
            kind: .document,
            chunks: [
                VectaContainer.WriteChunk(tag: .manifest, payload: manifestJSON, preferredCodec: .lzfse),
                VectaContainer.WriteChunk(tag: VectaContainer.Tag("XXXX"), identifier: 42, payload: Data([1, 2, 3, 4, 5]), preferredCodec: .raw),
            ],
            majorVersion: 1,
            minorVersion: 7
        )
        // Patch unknown chunk's codec byte in directory to 99 (unknown codec) to prove unknown chunks are truly skipped.
        let dirOffset = data.count - 2 * VectaContainer.directoryEntrySize
        data[dirOffset + VectaContainer.directoryEntrySize + 4] = 99

        let result = try NativeCodec.read(data)
        #expect(result.document.artboards == doc.artboards)
        #expect(result.document.layers[0].children.count == 1)
    }

    @Test func rejectsNewerMajorVersion() throws {
        let data = try VectaContainer.encode(kind: .document, chunks: [], majorVersion: 2, minorVersion: 0)
        do {
            _ = try NativeCodec.read(data)
            Issue.record("Expected IOError.newerVersion")
        } catch let error as IOError {
            if case .newerVersion(let v) = error {
                #expect(v == 2)
            } else {
                Issue.record("Unexpected IOError: \(error)")
            }
        }
    }

    @Test func opensLegacyFoundationPlainJSONDocumentAndFragment() throws {
        var doc = Document(size: CGSize(width: 300, height: 200))
        let pngBytes = IOTestHelpers.makeTestPNG(width: 6, height: 6)
        let imgNode = try DocumentIO.placeImage(pngBytes, at: CGPoint(x: 5, y: 5), in: &doc)
        let box = Node.path(.rect(CGRect(x: 10, y: 10, width: 40, height: 40)))
        doc.layers[0].children = [box, imgNode]

        let stale = RGBAColor(inks: .gray(k: 0.25), preview: .black, a: 0.8)
        doc.swatches = [Swatch(name: "Stale", paint: .solid(stale))]
        let legacyDoc = NativeCodec.LegacyManifest(
            version: 1, artboards: doc.artboards, layers: doc.layers, guides: doc.guides,
            swatches: doc.swatches, settings: doc.settings,
            assets: doc.assets.values.map { NativeCodec.LegacyAssetRecord(id: $0.id, data: $0.data) }
        )
        let legacyData = try JSONEncoder().encode(legacyDoc)
        let opened = try DocumentIO.read(legacyData, format: .vecta).document
        #expect(IOTestHelpers.documentsMatch(opened, try doc.refreshingColorPreviews()))
        #expect(opened.swatches[0].paint.solidColor != stale)
        #expect(opened.assets.values.first?.data == pngBytes)

        // Legacy newer version still throws newerVersion
        var futureDoc = legacyDoc
        futureDoc.version = 3
        let futureData = try JSONEncoder().encode(futureDoc)
        #expect(throws: IOError.self) {
            _ = try NativeCodec.read(futureData)
        }

        // Legacy plain-JSON fragment
        let legacyFrag = NativeCodec.LegacyFragmentManifest(
            version: 1, nodes: [box, imgNode],
            assets: doc.assets.values.map { NativeCodec.LegacyAssetRecord(id: $0.id, data: $0.data) }
        )
        let legacyFragData = try JSONEncoder().encode(legacyFrag)
        let decodedFrag = try DocumentFragment(decoding: legacyFragData)
        #expect(decodedFrag.nodes.count == 2)
        #expect(decodedFrag.assets.count == 1)
    }

    @Test func clipboardFragmentUsesBinaryContainerWithRawAssets() throws {
        var doc = Document(size: CGSize(width: 100, height: 100))
        doc.colorSettings.rgbProfile = ColorProfile(name: "Embedded P3", iccData: try ColorProfile.displayP3.resolved().data)
        let pngBytes = IOTestHelpers.makeTestPNG(width: 4, height: 4)
        let imgNode = try DocumentIO.placeImage(pngBytes, at: .zero, in: &doc)
        doc.layers[0].children = [imgNode]

        let encoded = try DocumentFragment(copying: [imgNode.id], from: doc).encoded()
        #expect(VectaContainer.hasMagic(encoded))
        let parsed = try VectaContainer.parse(encoded, expectedKind: .fragment)
        #expect(parsed.entries.contains { $0.tag == .fragment })
        let profile = try #require(parsed.entries.first { $0.tag == .profile })
        #expect(try parsed.readPayload(profile) == doc.colorSettings.rgbProfile.iccData)
        #expect(parsed.entries.contains { $0.tag == .asset && $0.codecByte == VectaContainer.Codec.raw.rawValue })

        // Passing fragment data to document reader must fail cleanly.
        #expect(throws: IOError.self) {
            _ = try NativeCodec.read(encoded)
        }

        let decoded = try DocumentFragment(decoding: encoded)
        #expect(decoded.rgbProfile == doc.colorSettings.rgbProfile)
        #expect(decoded.nodes.count == 1)
        #expect(decoded.assets.values.first?.data == pngBytes)
    }

    @Test func olderFragmentsRemainUntaggedAndMissingProfilesAreRejected() throws {
        let untagged = try DocumentFragment(nodes: []).encoded()
        #expect(try DocumentFragment(decoding: untagged).rgbProfile == nil)
        var fragment = DocumentFragment(nodes: [])
        fragment.rgbProfile = ColorProfile(name: "Embedded P3", iccData: try ColorProfile.displayP3.resolved().data)
        var fallback = NativeFastJSON.SchemaGuard.live
        fallback.fragmentManifest = false
        for schema in [NativeFastJSON.SchemaGuard.live, fallback] {
            let json = try NativeFastJSON.encodeFragmentManifest(fragment, schema: schema)
            let manifest = try JSONDecoder().decode(NativeCodec.ContainerFragmentManifest.self, from: json)
            #expect(manifest.rgbProfile?.name == "Embedded P3" && manifest.rgbProfile?.iccData == nil)
            #expect(manifest.rgbProfileID != nil)
            let incomplete = try VectaContainer.encode(kind: .fragment, chunks: [
                .init(tag: .fragment, payload: json, preferredCodec: .raw)
            ])
            #expect(throws: IOError.self) { _ = try DocumentFragment(decoding: incomplete) }
        }
    }

    @Test func detectsCorruptionAndSurvivesHostileFuzzInput() throws {
        var doc = Document(size: CGSize(width: 100, height: 100))
        doc.layers[0].children = [
            Node.shape(.star(center: CGPoint(x: 50, y: 50), outerRadius: 40, innerRadius: 18, points: 5, rotation: 0)),
        ]
        let valid = try NativeCodec.write(doc, includePreview: true)

        // 1. Empty and every truncated prefix
        #expect(throws: IOError.self) { _ = try NativeCodec.read(Data()) }
        for cut in [1, 4, 8, 16, 28, 31, 32, 40, valid.count / 2, valid.count - 1] where cut < valid.count {
            #expect(throws: IOError.self) { _ = try NativeCodec.read(valid.prefix(cut)) }
        }

        // 2. Corrupted header byte -> header CRC failure
        var badHeader = valid
        badHeader[14] ^= 0xFF
        #expect(throws: IOError.self) { _ = try NativeCodec.read(badHeader) }

        // 3. Corrupted payload byte -> chunk CRC failure
        var badPayload = valid
        badPayload[35] ^= 0x55
        #expect(throws: IOError.self) { _ = try NativeCodec.read(badPayload) }

        // 4. Huge declared lengths (decompression bomb / overflow)
        var bomb = valid
        let dirStart = bomb.count - 2 * VectaContainer.directoryEntrySize // MNFT + PREV
        // Overwrite MNFT expandedLength (at dirStart + 32) with 0x7FFF_FFFF_FFFF_FFFF
        for k in 0..<8 { bomb[dirStart + 32 + k] = (k == 0) ? 0x7F : 0xFF }
        #expect(throws: IOError.self) { _ = try NativeCodec.read(bomb) }

        // 5. Huge declared directoryOffset & chunkCount with recomputed header CRC
        var fakeHeader = Data(VectaContainer.magic)
        fakeHeader.append(contentsOf: [0, 1, 0, 0, 0, 0, 0, 0]) // v1.0, kind=0, flags=0
        fakeHeader.append(contentsOf: [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]) // huge directoryOffset
        fakeHeader.append(contentsOf: [0xFF, 0xFF, 0xFF, 0xFF]) // huge chunkCount
        let crc = VectaCRC32.checksum(fakeHeader)
        Swift.withUnsafeBytes(of: crc.bigEndian) { fakeHeader.append(contentsOf: $0) }
        #expect(throws: IOError.self) { _ = try NativeCodec.read(fakeHeader) }

        // 6. Deterministic PRNG fuzzing (400 mutated inputs)
        var rng: UInt64 = 0xDEAD_BEEF_CAFE_1234
        func nextByte() -> UInt8 {
            rng = rng &* 6364136223846793005 &+ 1442695040888963407
            return UInt8(truncatingIfNeeded: rng >> 56)
        }
        func nextInt(_ upper: Int) -> Int {
            rng = rng &* 6364136223846793005 &+ 1442695040888963407
            return Int(rng % UInt64(max(upper, 1)))
        }

        for i in 0..<400 {
            var sample: Data
            if i % 3 == 0 {
                // Random garbage starting with VECTA magic
                let len = nextInt(256)
                sample = Data(VectaContainer.magic)
                for _ in 0..<len { sample.append(nextByte()) }
            } else {
                // Mutate valid file with random flips or truncation
                sample = valid
                let mutations = 1 + nextInt(8)
                for _ in 0..<mutations {
                    let pos = nextInt(sample.count)
                    sample[pos] ^= nextByte() | 1
                }
                if i % 5 == 0 && sample.count > 10 {
                    sample = sample.prefix(nextInt(sample.count))
                }
            }
            do {
                _ = try NativeCodec.read(sample)
            } catch is IOError {
                // Expected clean error
            } catch {
                Issue.record("Unexpected non-IOError thrown during fuzzing: \(error)")
            }
        }
    }

    @Test func supportsAllCompressionCodecs() throws {
        var doc = Document(size: CGSize(width: 200, height: 200))
        doc.layers[0].children = (0..<20).map { i in
            Node.shape(.rectangle(frame: CGRect(x: Double(i * 5), y: Double(i * 3), width: 20, height: 20),
                                  cornerRadii: [2, 2, 2, 2], rotation: 0))
        }
        let manifestJSON = try JSONEncoder().encode(NativeCodec.ContainerManifest(
            artboards: doc.artboards, layers: doc.layers, guides: doc.guides,
            swatches: doc.swatches, settings: doc.settings
        ))
        for codec in [VectaContainer.Codec.raw, .lzfse, .lz4, .zlib] {
            let encoded = try VectaContainer.encode(
                kind: .document,
                chunks: [VectaContainer.WriteChunk(tag: .manifest, payload: manifestJSON, preferredCodec: codec)]
            )
            let reopened = try NativeCodec.read(encoded).document
            #expect(IOTestHelpers.documentsMatch(reopened, doc))
        }
    }

    @Test func savePerformance100kNodesInRelease() throws {
        #if DEBUG
        let count = 2_000
        #else
        let count = 100_000
        #endif
        var doc = Document(size: CGSize(width: 1000, height: 1000))
        var nodes: [Node] = []
        nodes.reserveCapacity(count)
        let proto = VectorPath.rect(CGRect(x: 0, y: 0, width: 10, height: 10))
        let app = Appearance(fill: .solid(RGBAColor(hex: 0x336699)))
        for i in 0..<count {
            nodes.append(Node(
                id: NodeID(raw: UInt64(i + 1)),
                content: .path(PathContent(path: proto)),
                appearance: app
            ))
        }
        doc.layers[0].children = nodes

        let clock = ContinuousClock()
        let start = clock.now
        let data = try NativeCodec.write(doc)
        let elapsed = start.duration(to: clock.now)
        let ms = Double(elapsed.components.seconds) * 1000.0 + Double(elapsed.components.attoseconds) / 1e15
        print("VECTA_BENCHMARK: saved \(count) nodes in \(String(format: "%.1f", ms)) ms (\(data.count) bytes)")

        #if !DEBUG
        #expect(ms < 1000.0, "Saving 100k nodes took \(ms) ms (expected well under 1000 ms)")
        #endif

        let reopened = try NativeCodec.read(data).document
        #expect(reopened.layers[0].children.count == count)
    }

    @Test func fastJSONMatchesCodableAcrossAllNodeKindsAndEscapes() throws {
        var doc = Document(size: CGSize(width: 400, height: 300))
        let png = IOTestHelpers.makeTestPNG(width: 4, height: 4)
        let img = try DocumentIO.placeImage(png, at: CGPoint(x: 12.25, y: 34.75), in: &doc)
        var pathNode = Node.path(
            VectorPath(Subpath(anchors: [
                Anchor(point: CGPoint(x: 1.5, y: -2.25), handleIn: CGPoint(x: 0.5, y: -3.5), handleOut: CGPoint(x: 2.5, y: -1.0), kind: .smooth),
                Anchor(CGPoint(x: 50.125, y: 60.875)),
            ], isClosed: true)),
            appearance: Appearance(
                fills: [Fill(.solid(RGBAColor(r: 0.1, g: 0.2, b: 0.3, a: 0.4)), opacity: 0.85, blendMode: .multiply)],
                strokes: [Stroke(.solid(.black), width: 2.5, cap: .round, join: .bevel, miterLimit: 8, dashes: [4.5, 2], dashPhase: 1.25, alignment: .inside, startArrow: .stealth, endArrow: .circle, arrowScale: 1.5, opacity: 0.75, blendMode: .screen)],
                effects: []
            ),
            name: "Quote \"here\"\n\\backslash\tTab",
            fillRule: .evenOdd
        )
        pathNode.isLocked = true
        pathNode.isVisible = false
        pathNode.opacity = 0.6
        pathNode.blendMode = .overlay

        let liveStar = Node.shape(.star(center: CGPoint(x: 100, y: 100), outerRadius: 40, innerRadius: 15, points: 6, rotation: 0.25),
                                  appearance: Appearance(fills: [Fill(.gradient(.blackToWhite(from: .zero, to: CGPoint(x: 100, y: 100))))],
                                                         strokes: [],
                                                         effects: [.gaussianBlur(radius: 4)]))
        let text = Node(content: .text(TextContent("Hi", at: CGPoint(x: 5, y: 20))), appearance: Appearance(fill: .solid(.black)))
        let clipGroup = Node.group([pathNode, liveStar], name: "Clip", isClipGroup: true)
        doc.layers = [Layer(name: "Layer \"1\"", children: [clipGroup, text, img], isVisible: true, isLocked: true, opacity: 0.9)]

        let encoded = try NativeCodec.write(doc)
        let reopened = try NativeCodec.read(encoded).document
        #expect(IOTestHelpers.documentsMatch(reopened, doc))
    }
}
