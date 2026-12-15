/// The native `.vecta` single-file container format (v1.0).
///
/// ## Container layout (all multi-byte integers are big-endian)
///
/// ```
/// ┌─────────────────────────────────────────────────────────────┐
/// │ Header (32 bytes)                                           │
/// │   0..7   Magic: "VECTA\r\n\x1A" (56 45 43 54 41 0D 0A 1A)   │
/// │   8..9   UInt16 majorVersion (currently 1)                  │
/// │  10..11  UInt16 minorVersion (currently 0)                  │
/// │  12..13  UInt16 kind (0 = document, 1 = clipboard fragment) │
/// │  14..15  UInt16 flags (reserved, 0)                         │
/// │  16..23  UInt64 directoryOffset (byte offset from 0)        │
/// │  24..27  UInt32 chunkCount                                  │
/// │  28..31  UInt32 headerCRC32 (IEEE 802.3 over bytes 0..27)   │
/// ├─────────────────────────────────────────────────────────────┤
/// │ Chunk Payloads (bytes 32 ..< directoryOffset)               │
/// │   Contiguous raw or compressed chunk bytes.                 │
/// ├─────────────────────────────────────────────────────────────┤
/// │ Chunk Directory (directoryOffset ..< EOF, 48 bytes / entry) │
/// │   0..3   4-byte ASCII tag:                                  │
/// │            MNFT  Document manifest JSON (LZ4-compressed)    │
/// │            FRGM  Fragment manifest JSON (LZ4-compressed)    │
/// │            ASST  Raw embedded image bytes (never re-encoded)│
/// │            ICCP  Embedded ICC colour profile bytes (deduped)│
/// │            PREV  Optional PNG preview for Quick Look (raw)  │
/// │   4      UInt8  codec (0 = raw, 1 = LZFSE, 2 = LZ4, 3 = ZLIB│
/// │   5      UInt8  flags (reserved, 0)                         │
/// │   6..7   UInt16 reserved (0)                                │
/// │   8..15  UInt64 identifier (AssetID.raw for ASST, profile   │
/// │                 content ID for ICCP, else 0)                │
/// │  16..23  UInt64 offset (byte offset in file, >= 32)         │
/// │  24..31  UInt64 storedLength                                │
/// │  32..39  UInt64 expandedLength                              │
/// │  40..43  UInt32 storedCRC32 (CRC32 of on-disk bytes)        │
/// │  44..47  UInt32 expandedCRC32 (CRC32 of uncompressed bytes) │
/// └─────────────────────────────────────────────────────────────┘
/// ```
///
/// ## Versioning and compatibility
/// - Readers reject `majorVersion > 1` with `IOError.newerVersion`.
/// - Within the same major version, unknown chunk tags are bounds-checked and skipped so newer minor
///   revisions can add optional chunks without breaking older readers.
/// - Legacy plain-JSON `.vecta` files and fragments (from the foundation format) are detected by their
///   leading `{` and decoded seamlessly.
/// - Older v1 containers that embedded custom ICC profiles as inline base64 inside `colorSettings`
///   remain readable; new saves store custom profile bytes in deduplicated `ICCP` chunks referenced by ID.
/// - Every `ImageAsset` is stored verbatim as an uncompressed `ASST` chunk (no base64, no recompression).
/// - A PNG preview chunk (`PREV`) is rendered via `QuartzRenderer.image` for documents up to
///   `previewNodeLimit` nodes and at most 16 nested groups so Quick Look can display thumbnails while very large saves stay fast.
import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers
import VectaCore
import VectaRender

enum NativeCodec {
    static let currentVersion = Int(VectaContainer.currentMajorVersion)
    /// Maximum node count for automatic Quick Look preview generation during save.
    static let previewNodeLimit = 10_000
    /// Maximum side length in pixels of the embedded PNG preview.
    static let previewMaxSide = 512.0

    // MARK: - Container manifests (no inline asset or profile bytes)

    /// References to deduplicated `ICCP` chunks holding custom ICC profile bytes.
    struct ProfileReferences: Codable, Equatable, Sendable {
        var rgb: UInt64?
        var cmyk: UInt64?
    }

    struct ContainerManifest: Codable {
        var artboards: [Artboard]
        var layers: [Layer]
        var guides: [Guide]
        var swatches: [Swatch]
        var settings: DocumentSettings
        /// Absent in documents written before colour settings existed; those are sRGB.
        var colorSettings: ColorSettings?
        /// Absent in documents without custom ICC profiles or in older files that stored inline base64.
        var colorProfiles: ProfileReferences?
    }

    struct ContainerFragmentManifest: Codable {
        static let embeddedRGB: UInt64 = 1
        var nodes: [Node]
        var rgbProfile: ColorProfile?
        var rgbProfileID: UInt64?
    }

    // A fragment needs only the RGB source space. Ink recipes use the receiving document's press condition.
    static func fragmentManifest(_ fragment: DocumentFragment) -> ContainerFragmentManifest {
        var manifest = ContainerFragmentManifest(nodes: fragment.nodes, rgbProfile: fragment.rgbProfile)
        if manifest.rgbProfile?.iccData != nil {
            manifest.rgbProfile?.iccData = nil
            manifest.rgbProfileID = ContainerFragmentManifest.embeddedRGB
        }
        return manifest
    }

    // MARK: - Legacy plain-JSON manifests (foundation format)

    struct LegacyManifest: Codable {
        var version: Int
        var artboards: [Artboard]
        var layers: [Layer]
        var guides: [Guide]
        var swatches: [Swatch]
        var settings: DocumentSettings
        var assets: [LegacyAssetRecord]
    }

    struct LegacyAssetRecord: Codable {
        var id: AssetID
        var data: Data
    }

    struct LegacyFragmentManifest: Codable {
        var version: Int
        var nodes: [Node]
        var assets: [LegacyAssetRecord]
    }

    // MARK: - Public codec surface (contract)

    /// Extracts custom ICC profile bytes into deduplicated binary chunks and returns the
    /// manifest with profile chunk references instead of inline base64.
    static func prepareManifest(for document: Document) -> (manifest: ContainerManifest, profiles: [(id: UInt64, data: Data)]) {
        var profilesByData: [Data: UInt64] = [:]
        var dataByID: [UInt64: Data] = [:]

        func register(_ data: Data) -> UInt64 {
            if let existing = profilesByData[data] { return existing }
            let digest = SHA256.hash(data: data)
            var id: UInt64 = 0
            for byte in digest.prefix(8) {
                id = (id << 8) | UInt64(byte)
            }
            if id == 0 { id = 1 }
            while let other = dataByID[id], other != data {
                id &+= 1
                if id == 0 { id = 1 }
            }
            profilesByData[data] = id
            dataByID[id] = data
            return id
        }

        var manifestColorSettings = document.colorSettings
        var rgbID: UInt64?
        var cmykID: UInt64?

        if let data = manifestColorSettings.rgbProfile.iccData {
            rgbID = register(data)
            manifestColorSettings.rgbProfile.iccData = nil
        }
        if let data = manifestColorSettings.cmykProfile.iccData {
            cmykID = register(data)
            manifestColorSettings.cmykProfile.iccData = nil
        }

        let refs: ProfileReferences? = (rgbID != nil || cmykID != nil)
            ? ProfileReferences(rgb: rgbID, cmyk: cmykID)
            : nil

        let manifest = ContainerManifest(
            artboards: document.artboards,
            layers: document.layers,
            guides: document.guides,
            swatches: document.swatches,
            settings: document.settings,
            colorSettings: manifestColorSettings,
            colorProfiles: refs
        )
        let sortedProfiles = dataByID.keys.sorted().map { (id: $0, data: dataByID[$0]!) }
        return (manifest, sortedProfiles)
    }

    static func write(_ document: Document) throws -> Data {
        try write(document, includePreview: nil)
    }

    static func write(_ document: Document, includePreview: Bool?) throws -> Data {
        let (manifest, profileChunks) = prepareManifest(for: document)
        let manifestJSON: Data
        do {
            manifestJSON = try NativeFastJSON.encodeDocumentManifest(manifest)
        } catch let error as IOError {
            throw error
        } catch {
            throw IOError.writeFailed("Could not encode document manifest: \(error.localizedDescription)")
        }

        var chunks: [VectaContainer.WriteChunk] = [
            VectaContainer.WriteChunk(tag: .manifest, payload: manifestJSON, preferredCodec: .lz4),
        ]

        // Store custom ICC colour profiles as deduplicated binary chunks (never inline base64 in JSON).
        for profile in profileChunks {
            chunks.append(VectaContainer.WriteChunk(
                tag: .profile,
                identifier: profile.id,
                payload: profile.data,
                preferredCodec: .lz4
            ))
        }

        // Store assets as raw binary chunks in deterministic ID order (never base64, never recompressed).
        for asset in document.assets.values.sorted(by: { $0.id.raw < $1.id.raw }) {
            chunks.append(VectaContainer.WriteChunk(
                tag: .asset,
                identifier: asset.id.raw,
                payload: asset.data,
                preferredCodec: .raw
            ))
        }

        // Optional PNG preview for Quick Look.
        if includePreview != false, canRenderPreview(document, limit: includePreview == true ? .max : previewNodeLimit),
           let png = renderPreviewPNG(for: document) {
            chunks.append(VectaContainer.WriteChunk(tag: .preview, payload: png, preferredCodec: .raw))
        }

        return try VectaContainer.encode(kind: .document, chunks: chunks)
    }

    static func read(_ data: Data) throws -> ImportResult {
        var result: ImportResult
        if VectaContainer.hasMagic(data) {
            result = try readContainer(data)
        } else if looksLikeJSONObject(data) {
            result = try readLegacyJSON(data)
        } else {
            throw IOError.unreadable("It isn't a valid Vecta document.")
        }
        // Stored ink previews are a cache. A document whose profiles no longer resolve still opens, with its
        // ink values intact and the previews it was saved with.
        do {
            try result.document.refreshColorPreviews()
        } catch {
            result.warnings.append("Ink colours keep their saved previews because the document's colour profiles could not be used: \(error.localizedDescription)")
        }
        return result
    }

    static func writeFragment(_ fragment: DocumentFragment) throws -> Data {
        let manifestJSON: Data
        do {
            manifestJSON = try NativeFastJSON.encodeFragmentManifest(fragment)
        } catch let error as IOError {
            throw error
        } catch {
            throw IOError.writeFailed("Could not encode clipboard artwork: \(error.localizedDescription)")
        }

        var chunks: [VectaContainer.WriteChunk] = [
            VectaContainer.WriteChunk(tag: .fragment, payload: manifestJSON, preferredCodec: .lz4),
        ]
        if let bytes = fragment.rgbProfile?.iccData {
            chunks.append(.init(tag: .profile, identifier: ContainerFragmentManifest.embeddedRGB,
                                payload: bytes, preferredCodec: .lz4))
        }
        for asset in fragment.assets.values.sorted(by: { $0.id.raw < $1.id.raw }) {
            chunks.append(VectaContainer.WriteChunk(
                tag: .asset,
                identifier: asset.id.raw,
                payload: asset.data,
                preferredCodec: .raw
            ))
        }
        return try VectaContainer.encode(kind: .fragment, chunks: chunks)
    }

    static func readFragment(_ data: Data) throws -> DocumentFragment {
        if VectaContainer.hasMagic(data) {
            return try readContainerFragment(data)
        }
        if looksLikeJSONObject(data) {
            return try readLegacyJSONFragment(data)
        }
        throw IOError.unreadable("The clipboard doesn't hold Vecta artwork.")
    }

    /// Extracts the embedded PNG preview chunk, if present, without decoding the document manifest.
    static func readPreviewPNG(from data: Data) throws -> Data? {
        guard VectaContainer.hasMagic(data) else { return nil }
        let parsed = try VectaContainer.parse(data, expectedKind: .document)
        guard let entry = parsed.entries.first(where: { $0.tag == .preview }) else { return nil }
        return try parsed.readPayload(entry)
    }

    // MARK: - Binary container reading

    private static func readContainer(_ data: Data) throws -> ImportResult {
        let parsed = try VectaContainer.parse(data, expectedKind: .document)
        var manifestData: Data?
        var assets: [AssetID: ImageAsset] = [:]
        var profiles: [UInt64: Data] = [:]

        for entry in parsed.entries {
            switch entry.tag {
            case .manifest:
                guard manifestData == nil else {
                    throw IOError.unreadable("The Vecta document contains duplicate manifest chunks.")
                }
                manifestData = try parsed.readPayload(entry)
            case .profile:
                profiles[entry.identifier] = try parsed.readPayload(entry)
            case .asset:
                let bytes = try parsed.readPayload(entry)
                let id = AssetID(raw: entry.identifier)
                guard let asset = ImageAsset(id: id, data: bytes) else {
                    throw IOError.unreadable("Embedded image asset \(id) is corrupted or unreadable.")
                }
                assets[id] = asset
            case .preview:
                // Preview is optional and not required for editing.
                continue
            default:
                // Forward compatibility: unknown chunks are bounds-checked by VectaContainer.parse and skipped.
                continue
            }
        }

        guard let manifestData else {
            throw IOError.unreadable("The Vecta document is missing its manifest chunk.")
        }

        let manifest: ContainerManifest
        do {
            manifest = try NativeFastJSON.decodeDocumentManifest(manifestData)
        } catch let error as IOError {
            throw error
        } catch {
            throw IOError.unreadable("The Vecta document manifest is corrupted.")
        }

        var colorSettings = manifest.colorSettings ?? ColorSettings()
        if let refs = manifest.colorProfiles {
            if let rgbID = refs.rgb {
                guard let bytes = profiles[rgbID] else {
                    throw IOError.unreadable("The Vecta document is missing its embedded RGB colour profile.")
                }
                colorSettings.rgbProfile.iccData = bytes
            }
            if let cmykID = refs.cmyk {
                guard let bytes = profiles[cmykID] else {
                    throw IOError.unreadable("The Vecta document is missing its embedded CMYK colour profile.")
                }
                colorSettings.cmykProfile.iccData = bytes
            }
        }

        return ImportResult(document: Document(
            artboards: manifest.artboards,
            layers: manifest.layers,
            guides: manifest.guides,
            swatches: manifest.swatches,
            settings: manifest.settings,
            assets: assets,
            colorSettings: colorSettings
        ))
    }

    private static func readContainerFragment(_ data: Data) throws -> DocumentFragment {
        let parsed = try VectaContainer.parse(data, expectedKind: .fragment)
        var manifestData: Data?
        var assets: [AssetID: ImageAsset] = [:]

        for entry in parsed.entries {
            switch entry.tag {
            case .fragment:
                guard manifestData == nil else {
                    throw IOError.unreadable("The clipboard fragment contains duplicate manifest chunks.")
                }
                manifestData = try parsed.readPayload(entry)
            case .asset:
                let bytes = try parsed.readPayload(entry)
                let id = AssetID(raw: entry.identifier)
                guard let asset = ImageAsset(id: id, data: bytes) else {
                    throw IOError.unreadable("Embedded clipboard image asset \(id) is corrupted.")
                }
                assets[id] = asset
            default:
                continue
            }
        }

        guard let manifestData else {
            throw IOError.unreadable("The clipboard fragment is missing its manifest chunk.")
        }

        let manifest: ContainerFragmentManifest
        do {
            manifest = try NativeHierarchy.decode(manifestData) {
                try JSONDecoder().decode(ContainerFragmentManifest.self, from: $0)
            } restore: { try $1.attach(to: &$0.nodes) }
        } catch let error as IOError {
            throw error
        } catch {
            throw IOError.unreadable("The clipboard doesn't hold valid Vecta artwork.")
        }

        var fragment = DocumentFragment(nodes: manifest.nodes, assets: assets)
        fragment.rgbProfile = manifest.rgbProfile
        if let id = manifest.rgbProfileID {
            guard fragment.rgbProfile != nil,
                  let entry = parsed.entries.first(where: { $0.tag == .profile && $0.identifier == id }) else {
                throw IOError.unreadable("The clipboard is missing its embedded RGB colour profile.")
            }
            fragment.rgbProfile?.iccData = try parsed.readPayload(entry)
        }
        return fragment
    }

    // MARK: - Legacy plain-JSON reading

    private static func looksLikeJSONObject(_ data: Data) -> Bool {
        for byte in data {
            if byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D { continue }
            return byte == 0x7B // '{'
        }
        return false
    }

    private static func readLegacyJSON(_ data: Data) throws -> ImportResult {
        let manifest: LegacyManifest
        do {
            manifest = try NativeHierarchy.decode(data) {
                try JSONDecoder().decode(LegacyManifest.self, from: $0)
            } restore: { try $1.attach(to: &$0.layers) }
        } catch let error as IOError {
            throw error
        } catch {
            throw IOError.unreadable("It isn't a valid Vecta document.")
        }
        guard manifest.version <= currentVersion else { throw IOError.newerVersion(manifest.version) }
        guard manifest.version >= 1 else { throw IOError.unreadable("Invalid Vecta format version \(manifest.version).") }
        var assets: [AssetID: ImageAsset] = [:]
        for record in manifest.assets {
            if let asset = ImageAsset(id: record.id, data: record.data) { assets[asset.id] = asset }
        }
        return ImportResult(document: Document(
            artboards: manifest.artboards,
            layers: manifest.layers,
            guides: manifest.guides,
            swatches: manifest.swatches,
            settings: manifest.settings,
            assets: assets
        ))
    }

    private static func readLegacyJSONFragment(_ data: Data) throws -> DocumentFragment {
        let manifest: LegacyFragmentManifest
        do {
            manifest = try NativeHierarchy.decode(data) {
                try JSONDecoder().decode(LegacyFragmentManifest.self, from: $0)
            } restore: { try $1.attach(to: &$0.nodes) }
        } catch let error as IOError {
            throw error
        } catch {
            throw IOError.unreadable("The clipboard doesn't hold Vecta artwork.")
        }
        guard manifest.version <= currentVersion else { throw IOError.newerVersion(manifest.version) }
        var assets: [AssetID: ImageAsset] = [:]
        for record in manifest.assets {
            if let asset = ImageAsset(id: record.id, data: record.data) { assets[asset.id] = asset }
        }
        return DocumentFragment(nodes: manifest.nodes, assets: assets)
    }

    // MARK: - Preview rendering

    // Quartz draws groups recursively on the save worker. The optional thumbnail must never risk a save.
    private static func canRenderPreview(_ document: Document, limit: Int) -> Bool {
        var count = 0
        func visit(_ nodes: [Node], depth: Int = 0) -> Bool {
            guard depth <= 16 else { return false }
            for node in nodes {
                count += 1
                if count > limit { return false }
                if case .group(let g) = node.content, !visit(g.children, depth: depth + 1) { return false }
            }
            return true
        }
        for layer in document.layers {
            if !visit(layer.children) { return false }
        }
        return true
    }

    private static func renderPreviewPNG(for document: Document) -> Data? {
        let region: CGRect
        let background: RGBAColor?
        if let board = document.artboards.first, board.frame.width > 0, board.frame.height > 0 {
            region = board.frame
            background = board.background ?? .white
        } else {
            let bounds = document.artworkBounds
            guard !bounds.isNull, bounds.width > 0, bounds.height > 0 else { return nil }
            region = bounds
            background = .white
        }

        let longest = max(region.width, region.height)
        guard longest > 0 else { return nil }
        let scale = min(2.0, previewMaxSide / Double(longest))
        let options = ArtworkRenderOptions(region: region, scale: scale, background: background)
        guard let image = QuartzRenderer.image(of: document, options: options) else { return nil }

        let mutable = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(mutable, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return mutable as Data
    }
}
