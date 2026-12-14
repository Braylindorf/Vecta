// Routes DocumentIO calls to the codec for each format.
import Foundation
import VectaCore
import VectaRender

enum CodecDispatch {
    static func read(_ data: Data, format: DocumentFormat, name: String) throws -> ImportResult {
        switch format {
        case .vecta: return try NativeCodec.read(data)
        case .svg: return try SVGCodec.read(data, name: name)
        case .pdf, .ai: return try PDFCodec.read(data, name: name)
        case .png, .jpeg, .tiff: return try RasterCodec.read(data, name: name)
        }
    }

    static func write(_ document: Document, format: DocumentFormat, options: ExportOptions) throws -> [Data] {
        switch format {
        case .vecta: return [try NativeCodec.write(document)]
        case .svg: return try SVGCodec.write(document, options: options)
        case .pdf: return [try PDFCodec.write(document, options: options)]
        case .ai: throw IOError.unsupportedFormat("Adobe Illustrator (for writing)")
        case .png, .jpeg, .tiff: return try RasterCodec.write(document, format: format, options: options)
        }
    }

    static func encodeFragment(_ fragment: DocumentFragment) throws -> Data { try NativeCodec.writeFragment(fragment) }
    static func decodeFragment(_ data: Data) throws -> DocumentFragment { try NativeCodec.readFragment(data) }

    /// The document-space rectangles an export covers, one per output image or page.
    static func regions(for document: Document, scope: ExportOptions.Scope) -> [CGRect] {
        switch scope {
        case .artboards(let indices):
            return indices.filter { document.artboards.indices.contains($0) }.map { document.artboards[$0].frame }
        case .artwork:
            let bounds = document.artworkBounds
            return bounds.isNull ? [] : [bounds.integral]
        case .selection(let ids):
            let bounds = document.visualBounds(of: ids)
            return bounds.isNull ? [] : [bounds.integral]
        }
    }
}
