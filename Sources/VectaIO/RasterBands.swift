import CoreGraphics
import Foundation
import VectaCore
import VectaRender

/// Presents a fixed RGB or CMYK pixel layout to ImageIO while retaining at most one rendered band.
final class RasterBands {
    private let document: Document
    private let options: ArtworkRenderOptions
    private let layout: RasterLayout
    private let width: Int
    private let height: Int
    private let rowBytes: Int
    private let rowsPerBand: Int
    private let lock = NSLock()
    private var band = Data()
    private var range = 0..<0
    private var failure: (any Error)?

    init(document: Document, options: ArtworkRenderOptions, layout: RasterLayout, width: Int, height: Int) {
        self.document = document
        self.options = options
        self.layout = layout
        self.width = width
        self.height = height
        rowBytes = width * layout.bytesPerPixel
        rowsPerBand = max(1, min(256, (4 * 1024 * 1024) / rowBytes))
    }

    func image() -> CGImage? {
        let owner = Unmanaged.passRetained(self)
        var callbacks = CGDataProviderDirectCallbacks(
            version: 0, getBytePointer: nil, releaseBytePointer: nil,
            getBytesAtPosition: { info, output, offset, count in
                guard let info else { return 0 }
                let bands = Unmanaged<RasterBands>.fromOpaque(info).takeUnretainedValue()
                return bands.lock.withLock { bands.read(output, at: offset, count: count) }
            },
            releaseInfo: { info in
                if let info { Unmanaged<RasterBands>.fromOpaque(info).release() }
            })
        guard let provider = CGDataProvider(directInfo: owner.toOpaque(), size: off_t(rowBytes * height), callbacks: &callbacks) else {
            owner.release()
            return nil
        }
        return layout.image(width: width, height: height, provider: provider)
    }

    func checkError() throws {
        try lock.withLock {
            if let failure { throw failure }
        }
    }

    private func read(_ output: UnsafeMutableRawPointer, at offset: off_t, count: Int) -> Int {
        guard failure == nil, offset >= 0, offset < rowBytes * height else { return 0 }
        let start = Int(offset)
        let end = start + min(count, rowBytes * height - start)
        var position = start
        do {
            while position < end {
                if !range.contains(position) { try renderBand(containing: position / rowBytes) }
                let copied = min(end, range.upperBound) - position
                band.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                    if let base = bytes.baseAddress {
                        output.advanced(by: position - start).copyMemory(
                            from: base.advanced(by: position - range.lowerBound), byteCount: copied)
                    }
                }
                position += copied
            }
        } catch {
            failure = error
        }
        return position - start
    }

    private func renderBand(containing row: Int) throws {
        let start = row / rowsPerBand * rowsPerBand
        let rows = min(rowsPerBand, height - start)
        band = try layout.renderBand(document, options: options, width: width, rows: rows, firstRow: start)
        range = (start * rowBytes)..<((start + rows) * rowBytes)
    }
}
