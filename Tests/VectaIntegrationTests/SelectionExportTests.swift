import AppKit
import Testing
import VectaCore
import VectaIO

@MainActor @Suite struct SelectionExportTests {
    /// Use the system readers so a matching mistake in Vecta's importer cannot hide an export bug.
    @Test(arguments: [DocumentFormat.svg, .png, .pdf])
    func appKitSeesSelectionClippingAndOpacity(format: DocumentFormat) throws {
        let canvas = CGRect(x: 0, y: 0, width: 100, height: 100)
        var doc = Document(size: canvas.size)
        let art = Node.path(.rect(canvas), appearance: Appearance(fill: .solid(.black)))
        let mask = Node.path(.rect(canvas.insetBy(dx: 25, dy: 25)))
        var group = Node.group([art, mask], isClipGroup: true)
        group.opacity = 0.25
        doc.layers[0].children = [group]
        let options = ExportOptions(scope: .selection([art.id]), precision: 0)
        let data = try #require(DocumentIO.data(for: doc, format: format, options: options).first)
        let image = try #require(NSImage(data: data))
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 100, pixelsHigh: 100, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ))
        let context = try #require(NSGraphicsContext(bitmapImageRep: rep))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        NSColor.white.setFill()
        canvas.fill()
        image.draw(in: canvas)
        let inner = try #require(rep.colorAt(x: 50, y: 50)?.usingColorSpace(.deviceRGB))
        let outer = try #require(rep.colorAt(x: 10, y: 10)?.usingColorSpace(.deviceRGB))
        #expect(abs(inner.redComponent - 0.75) < 0.05)
        #expect(outer.redComponent > 0.99)
    }
}
