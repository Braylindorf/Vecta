import CoreGraphics
import Foundation
import Testing
import VectaCore
@testable import VectaRender

@Suite struct QuartzCanvasTests {
    @Test func guidesAndGridAlignToDevicePixels() throws {
        let size = CGSize(width: 64, height: 64)
        var doc = Document(size: size)
        doc.settings.gridSpacing = 16
        doc.settings.gridSubdivisions = 1
        doc.guides = [Guide(axis: .vertical, position: 25), Guide(axis: .horizontal, position: 38)]
        let appearance = CanvasAppearance(artboardBorder: .clear, guide: RGBAColor(hex: 0xFF0000), grid: .black)
        let image = try render(CanvasFrame(document: doc, viewport: Viewport(center: CGPoint(x: 32, y: 32)),
                                           viewSize: size, backingScale: 2, appearance: appearance,
                                           showsGrid: true, showsArtboardLabels: false))
        #expect(pixel(image, 31, 40) == [255, 255, 255, 255])
        #expect(pixel(image, 32, 40) == [0, 0, 0, 255])
        #expect(pixel(image, 33, 40) == [255, 255, 255, 255])
        #expect(pixel(image, 48, 40) == [255, 255, 255, 255])
        #expect(pixel(image, 49, 40) == [255, 0, 0, 255])
        #expect(pixel(image, 50, 40) == [255, 0, 0, 255])
        #expect(pixel(image, 51, 40) == [255, 255, 255, 255])
        #expect(pixel(image, 20, 75) == [255, 0, 0, 255])
    }

    @Test func canvasChromeDrawsTheArtboardLabelAndOverlayVocabulary() throws {
        let size = CGSize(width: 120, height: 80)
        let board = Artboard(name: "Board", frame: CGRect(x: 8, y: 20, width: 104, height: 54),
                             background: RGBAColor(hex: 0xEEEEEE))
        let doc = Document(artboards: [board])
        let red = RGBAColor(hex: 0xFF0000)
        let handles: [OverlayHandle] = [.anchor, .anchorSelected, .control, .bounds, .pivot, .widget, .gradientStop]
        var overlay = handles.enumerated().map { index, kind in
            OverlayItem.handles([CGPoint(x: 18 + 14 * index, y: 33)], kind, color: red)
        }
        let lineStyle = OverlayStyle(.selection, width: 2)
        overlay.append(contentsOf: [
            .path(.polygon([CGPoint(x: 16, y: 49), CGPoint(x: 31, y: 49)], closed: false), lineStyle),
            .line(from: CGPoint(x: 41, y: 49), to: CGPoint(x: 54, y: 49), lineStyle),
            .rect(CGRect(x: 65, y: 46, width: 14, height: 12), .marquee),
            .label("Label", at: CGPoint(x: 77, y: 46)),
        ])
        let appearance = CanvasAppearance(pasteboard: .white, artboardBorder: .black, artboardLabel: .black,
                                          accent: red, smartGuide: red)
        let image = try render(CanvasFrame(document: doc, viewport: Viewport(center: CGPoint(x: 60, y: 40)),
                                           viewSize: size, backingScale: 1, overlay: overlay, appearance: appearance))
        #expect(pixel(image, 1, 30) == [255, 255, 255, 255])
        #expect(pixel(image, 7, 26) == [0, 0, 0, 255])
        #expect(pixel(image, 10, 62) == [238, 238, 238, 255])
        #expect(pixel(image, 18, 33) == [255, 255, 255, 255])
        #expect(pixel(image, 32, 33) == [255, 0, 0, 255])
        #expect(pixel(image, 46, 33) == [255, 0, 0, 255])
        #expect(pixel(image, 60, 33) == [255, 255, 255, 255])
        #expect(pixel(image, 74, 33)[1] < 100)
        #expect(pixel(image, 88, 33) == [255, 0, 0, 255])
        #expect(pixel(image, 102, 33) == [255, 0, 0, 255])
        #expect(pixel(image, 24, 49) == [255, 0, 0, 255])
        #expect(pixel(image, 48, 49) == [255, 0, 0, 255])
        #expect(pixel(image, 70, 50)[1] < 238)
        #expect((6..<16).contains { y in (9..<32).contains { pixel(image, $0, y)[0] < 80 } })
        #expect((58..<69).contains { y in (87..<112).contains { pixel(image, $0, y)[1] < 120 } })
    }

    private func render(_ frame: CanvasFrame) throws -> CGImage {
        let width = Int(frame.viewSize.width * frame.backingScale), height = Int(frame.viewSize.height * frame.backingScale)
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.translateBy(x: 0, y: Double(height))
        context.scaleBy(x: frame.backingScale, y: -frame.backingScale)
        QuartzCanvas.draw(frame, in: context)
        return try #require(context.makeImage())
    }

    private func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> [UInt8] {
        guard let bytes = image.dataProvider?.data, let data = CFDataGetBytePtr(bytes) else { return [] }
        let offset = y * image.bytesPerRow + x * 4
        return Array(UnsafeBufferPointer(start: data + offset, count: 4))
    }
}
