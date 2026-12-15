// OWNER: lead (contract). The front door for every file format. Codecs live in files named by prefix
// (Native*, SVG*, PDF*, Raster*) and are reached only through here.
import Foundation
import UniformTypeIdentifiers
import VectaCore
import VectaRender

public enum DocumentFormat: String, Sendable, CaseIterable {
    case vecta, svg, pdf, ai, png, jpeg, tiff

    public var fileExtension: String {
        switch self {
        case .vecta: "vecta"
        case .svg: "svg"
        case .pdf: "pdf"
        case .ai: "ai"
        case .png: "png"
        case .jpeg: "jpg"
        case .tiff: "tiff"
        }
    }
    public var title: String {
        switch self {
        case .vecta: "Vecta Document"
        case .svg: "SVG"
        case .pdf: "PDF"
        case .ai: "Adobe Illustrator"
        case .png: "PNG"
        case .jpeg: "JPEG"
        case .tiff: "TIFF"
        }
    }
    public var contentType: UTType {
        switch self {
        case .vecta: UTType("com.bsuite.vecta.document") ?? UTType(filenameExtension: "vecta") ?? .data
        case .svg: .svg
        case .pdf: .pdf
        case .ai: UTType("com.adobe.illustrator.ai-image") ?? UTType(filenameExtension: "ai") ?? .pdf
        case .png: .png
        case .jpeg: .jpeg
        case .tiff: .tiff
        }
    }
    /// Formats File ▸ Open reads as editable documents.
    public static let openable: [DocumentFormat] = [.vecta, .svg, .pdf, .ai]
    /// Formats File ▸ Export writes.
    public static let exportable: [DocumentFormat] = [.svg, .pdf, .png, .jpeg, .tiff]
    /// Image formats File ▸ Place embeds.
    public static let placeable: [DocumentFormat] = [.png, .jpeg, .tiff]

    public init?(url: URL) {
        switch url.pathExtension.lowercased() {
        case "vecta": self = .vecta
        case "svg": self = .svg
        case "pdf": self = .pdf
        case "ai": self = .ai
        case "png": self = .png
        case "jpg", "jpeg": self = .jpeg
        case "tif", "tiff": self = .tiff
        default: return nil
        }
    }
}

public struct ImportResult: Sendable {
    public var document: Document
    /// Things the importer could not represent, in the user's terms ("3 objects use filters, which were ignored").
    public var warnings: [String]
    public init(document: Document, warnings: [String] = []) { self.document = document; self.warnings = warnings }
}

public struct ExportOptions: Sendable {
    public enum Scope: Sendable, Equatable {
        /// Each listed artboard (by index); PDF writes them as pages, other formats write one file each.
        case artboards([Int])
        /// The bounds of all artwork, ignoring artboards.
        case artwork
        /// Only the given nodes, cropped to their bounds.
        case selection(Set<NodeID>)
    }
    public var scope: Scope
    /// Raster formats: output pixels per document point (1 = 72 ppi, 2 = 144 ppi…).
    public var scale: Double
    /// Raster formats: painted behind the artwork. Nil = transparent (JPEG uses white).
    public var background: RGBAColor?
    /// JPEG quality, 0…1.
    public var quality: Double
    /// SVG and PDF: convert text to outlines so the file does not depend on installed fonts.
    public var outlineText: Bool
    /// SVG: decimal places for coordinates.
    public var precision: Int
    /// What happens to colours on the way out (PDF, TIFF, JPEG).
    public enum ColorConversion: String, Sendable, CaseIterable {
        /// Ink values stay ink values and RGB stays RGB, each tagged with the document's profile.
        case preserve
        /// Everything becomes CMYK in the document's CMYK profile (existing ink values untouched).
        case toCMYK
        /// Everything becomes RGB in the document's RGB profile.
        case toRGB
    }
    public var colorConversion: ColorConversion = .preserve
    /// Embed the ICC profiles the colours are defined in.
    public var embedProfiles = true
    /// PDF: declare the document's CMYK profile as the PDF/X output intent.
    public var includeOutputIntent = false
    /// TIFF: 8 or 16 bits per channel.
    public var bitsPerComponent = 8

    public init(scope: Scope = .artboards([0]), scale: Double = 1, background: RGBAColor? = nil, quality: Double = 0.9,
                outlineText: Bool = false, precision: Int = 3) {
        self.scope = scope; self.scale = scale; self.background = background; self.quality = quality
        self.outlineText = outlineText; self.precision = precision
    }
}

public enum IOError: Error, CustomStringConvertible {
    case unsupportedFormat(String)
    case unreadable(String)
    case newerVersion(Int)
    case writeFailed(String)
    public var description: String {
        switch self {
        case .unsupportedFormat(let what): "Vecta can't open \(what) files."
        case .unreadable(let why): "The file couldn't be read. \(why)"
        case .newerVersion(let v): "This document was saved by a newer version of Vecta (format \(v))."
        case .writeFailed(let why): "The file couldn't be written. \(why)"
        }
    }
}

public enum DocumentIO {
    /// Opens a file as an editable document. Throws `IOError` with a message fit for an alert.
    public static func read(from url: URL) throws -> ImportResult {
        guard let format = DocumentFormat(url: url) else { throw IOError.unsupportedFormat(url.pathExtension.uppercased()) }
        let data: Data
        do { data = try Data(contentsOf: url, options: .mappedIfSafe) } catch { throw IOError.unreadable(error.localizedDescription) }
        return try read(data, format: format, name: url.deletingPathExtension().lastPathComponent)
    }

    /// Decodes file bytes. `name` labels artboards and layers that have no name of their own.
    public static func read(_ data: Data, format: DocumentFormat, name: String = "Untitled") throws -> ImportResult {
        try CodecDispatch.read(data, format: format, name: name)
    }

    /// Encodes the document. For `.artboards` scopes with several artboards, formats that hold one image per
    /// file return one `Data` per artboard, in order; PDF and Vecta always return exactly one.
    public static func data(for document: Document, format: DocumentFormat, options: ExportOptions = ExportOptions()) throws -> [Data] {
        try CodecDispatch.write(document, format: format, options: options)
    }

    /// Saves a native document or a single-file export atomically: a failed write leaves any existing file intact.
    public static func write(_ document: Document, to url: URL, format: DocumentFormat, options: ExportOptions = ExportOptions()) throws {
        let parts = try data(for: document, format: format, options: options)
        guard let first = parts.first else { throw IOError.writeFailed("There was nothing to export.") }
        do { try first.write(to: url, options: .atomic) } catch { throw IOError.writeFailed(error.localizedDescription) }
    }

    /// Embeds an image file as an asset and returns a node showing it at its natural size (72 ppi unless the
    /// file says otherwise) with its top-left at `origin`.
    public static func placeImage(_ data: Data, at origin: CGPoint, in document: inout Document) throws -> Node {
        guard let asset = ImageAsset(data: data) else { throw IOError.unreadable("It isn't an image Vecta can decode.") }
        document.assets[asset.id] = asset
        return Node(content: .image(ImageContent(asset: asset.id, size: asset.pixelSize,
                                                 transform: CGAffineTransform(translationX: origin.x, y: origin.y))))
    }
}

// MARK: - Clipboard fragments

/// A piece of a document on the pasteboard: nodes plus the assets and swatches they need.
public struct DocumentFragment: Sendable {
    public var nodes: [Node]
    public var assets: [AssetID: ImageAsset]
    /// RGB working space of the copied values. Untagged fragments retain their component values.
    public var rgbProfile: ColorProfile?
    public init(nodes: [Node], assets: [AssetID: ImageAsset] = [:]) { self.nodes = nodes; self.assets = assets }

    /// The pasteboard type for Vecta's private fragment format.
    public static let pasteboardType = "com.bsuite.vecta.fragment"

    /// The fragment for copying `ids` out of `document` (top-level nodes only, back to front).
    public init(copying ids: some Sequence<NodeID>, from document: Document) {
        let nodes = document.topLevel(ids).compactMap { document.node($0) }
        var assets: [AssetID: ImageAsset] = [:]
        for node in nodes {
            node.forEachDescendant { n in if let image = n.image, let asset = document.assets[image.asset] { assets[asset.id] = asset } }
        }
        self.init(nodes: nodes, assets: assets)
        rgbProfile = document.colorSettings.rgbProfile
    }

    public func encoded() throws -> Data { try CodecDispatch.encodeFragment(self) }
    public init(decoding data: Data) throws { self = try CodecDispatch.decodeFragment(data) }
}
