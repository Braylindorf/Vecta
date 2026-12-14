import Testing
import VectaCore
@testable import VectaRender

@Suite struct QuartzRendererTests {
    func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> [UInt8] {
        let data = image.dataProvider!.data! as Data
        let offset = y * image.bytesPerRow + x * 4
        return Array(data[offset..<(offset + 4)])
    }

    @Test func fillsStrokesAndGroupOpacity() throws {
        var doc = Document(size: CGSize(width: 100, height: 100))
        let red = Node.path(.rect(CGRect(x: 10, y: 10, width: 40, height: 40)), appearance: Appearance(fill: .solid(RGBAColor(r: 1, g: 0, b: 0))))
        var group = Node.group([Node.path(.rect(CGRect(x: 60, y: 60, width: 30, height: 30)), appearance: Appearance(fill: .solid(.black)))])
        group.opacity = 0.5
        doc.layers[0].children = [red, group]
        let image = try ArtworkRasterizer.image(of: doc, options: ArtworkRenderOptions(region: CGRect(x: 0, y: 0, width: 100, height: 100), background: .white))
        #expect(image.width == 100 && image.height == 100)
        #expect(pixel(image, 30, 30) == [255, 0, 0, 255])
        #expect(pixel(image, 5, 5) == [255, 255, 255, 255])
        let gray = pixel(image, 75, 75)
        #expect(abs(Int(gray[0]) - 128) <= 2)
    }

    @Test func canvasFrameDrawsWithoutCrashing() {
        var doc = Document(size: CGSize(width: 200, height: 100))
        doc.layers[0].children = [Node.shape(.ellipse(frame: CGRect(x: 20, y: 20, width: 60, height: 60), rotation: 0))]
        let frame = CanvasFrame(document: doc, viewport: .fit(doc.artboardBounds, in: CGSize(width: 400, height: 300)),
                                viewSize: CGSize(width: 400, height: 300), backingScale: 1,
                                overlay: [.rect(CGRect(x: 20, y: 20, width: 60, height: 60), .selection),
                                          .handles([CGPoint(x: 20, y: 20)], .bounds, color: nil), .label("60 pt", at: CGPoint(x: 50, y: 50))],
                                showsGrid: true)
        let context = CGContext(data: nil, width: 400, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.translateBy(x: 0, y: 300); context.scaleBy(x: 1, y: -1)
        QuartzCanvas.draw(frame, in: context)
        #expect(context.makeImage() != nil)
    }
}

extension QuartzRendererTests {
    private func render(_ nodes: [Node], layerOpacity: Double = 1, background: RGBAColor? = .white,
                        only: Set<NodeID>? = nil) throws -> CGImage {
        let region = CGRect(x: 0, y: 0, width: 96, height: 72)
        let doc = Document(artboards: [Artboard(name: "Test", frame: region)],
                           layers: [Layer(name: "Test", children: nodes, opacity: layerOpacity)])
        return try #require(QuartzRenderer.image(of: doc, options: ArtworkRenderOptions(region: region,
                                                                                        background: background, only: only)))
    }

    @Test func appearanceCompositesAtEachLevel() throws {
        let red = RGBAColor(hex: 0xFF0000)
        let blue = RGBAColor(hex: 0x0000FF)
        let background = Node.path(.rect(CGRect(x: 0, y: 0, width: 90, height: 60)), appearance: Appearance(fill: .solid(red)))
        let painted = Node.path(.rect(CGRect(x: 10, y: 10, width: 20, height: 20)),
                                appearance: Appearance(fills: [Fill(.solid(.white)), Fill(.solid(blue), opacity: 0.5, blendMode: .multiply)]))
        let support = Node.path(.rect(CGRect(x: 45, y: 10, width: 20, height: 20)), appearance: Appearance(fill: .solid(.black)))
        var group = Node.group([support, support.applying(CGAffineTransform(translationX: 10, y: 0))])
        group.opacity = 0.5
        let image = try render([background, painted, group], layerOpacity: 0.5)
        #expect(abs(Int(pixel(image, 15, 15)[0]) - 191) <= 2)
        #expect(pixel(image, 15, 15)[2] == 255)
        #expect(pixel(image, 48, 15) == pixel(image, 59, 15))
        #expect(abs(Int(pixel(image, 59, 15)[0]) - 191) <= 2)
        var multiply = painted
        multiply.blendMode = .multiply
        let multiplied = try render([background, multiply])
        #expect(abs(Int(pixel(multiplied, 15, 15)[0]) - 128) <= 2)
        #expect(pixel(multiplied, 15, 15)[2] == 0)
    }

    @Test func strokesHonorAlignmentDashesProfilesAndArrowheads() throws {
        let rect = VectorPath.rect(CGRect(x: 12, y: 12, width: 24, height: 20))
        let blue = Paint.solid(RGBAColor(hex: 0x0000FF))
        let red = Paint.solid(RGBAColor(hex: 0xFF0000))
        let aligned = Node.path(rect, appearance: Appearance(strokes: [
            Stroke(blue, width: 4, alignment: .outside),
            Stroke(red, width: 4, alignment: .inside, opacity: 0.5),
        ]))
        let line = VectorPath.polygon([CGPoint(x: 48, y: 22), CGPoint(x: 78, y: 22)], closed: false)
        let dashed = Node.path(line, appearance: Appearance(strokes: [Stroke(blue, width: 2, dashes: [4, 4], endArrow: .triangle)]))
        let profile = Stroke(red, width: 6, widthProfile: [
            WidthStop(position: 0, left: 0.25, right: 0.25), WidthStop(position: 1, left: 2, right: 2),
        ])
        let profilePath = line.applying(CGAffineTransform(translationX: 0, y: 26))
        let profiled = Node.path(profilePath, appearance: Appearance(strokes: [profile]))
        let reference = try render([.path(profilePath.stroked(profile.geometry), appearance: Appearance(fill: red))])
        let image = try render([aligned, dashed, profiled])
        #expect(pixel(image, 10, 20) == [0, 0, 255, 255])
        #expect(pixel(image, 14, 20)[0] == 255 && pixel(image, 14, 20)[1] < 140)
        #expect(pixel(image, 20, 20) == [255, 255, 255, 255])
        #expect(pixel(image, 50, 21)[0] < 25)
        #expect(pixel(image, 54, 21)[0] > 245)
        #expect(pixel(image, 75, 23)[0] < 25)
        // The profile tapers from a quarter width at the start to double width at the end.
        #expect(pixel(image, 74, 47) == [255, 0, 0, 255])
        #expect(pixel(image, 74, 43) == [255, 0, 0, 255])
        #expect(pixel(image, 51, 44) == [255, 255, 255, 255])
        for y in 40..<55 {
            #expect(pixel(image, 51, y) == pixel(reference, 51, y))
            #expect(pixel(image, 74, y) == pixel(reference, 74, y))
        }
    }

    @Test func gradientsHonorMidpointsAndEllipticalRadius() throws {
        let stops = [GradientStop(offset: 0, color: .black, midpoint: 0.25), GradientStop(offset: 1, color: .white)]
        let gradient = Gradient(stops: stops, start: CGPoint(x: 8, y: 0), end: CGPoint(x: 48, y: 0))
        let linear = Node.path(.rect(CGRect(x: 8, y: 8, width: 40, height: 12)), appearance: Appearance(fill: .gradient(gradient)))
        let radial = Gradient(kind: .radial, stops: stops, start: CGPoint(x: 60, y: 45), end: CGPoint(x: 80, y: 45), aspectRatio: 0.5)
        let ellipse = Node.path(.rect(CGRect(x: 36, y: 24, width: 50, height: 45)), appearance: Appearance(fill: .gradient(radial)))
        let image = try render([linear, ellipse])
        #expect(abs(Int(pixel(image, 17, 12)[0]) - 128) < 12)
        #expect(abs(Int(pixel(image, 71, 45)[0]) - Int(pixel(image, 60, 50)[0])) < 12)
        #expect(pixel(image, 60, 57)[0] > 250)
    }

    @Test func selectionRetainsCompoundAndNestedClipping() throws {
        let art = Node.path(.rect(CGRect(x: 0, y: 0, width: 80, height: 70)), appearance: Appearance(fill: .solid(.black)))
        let compound = VectorPath.rect(CGRect(x: 10, y: 10, width: 40, height: 40)) +
            VectorPath.rect(CGRect(x: 18, y: 18, width: 16, height: 16))
        let inner = Node.group([art, Node.path(compound, fillRule: .evenOdd)], isClipGroup: true)
        var outer = Node.group([inner, Node.path(.rect(CGRect(x: 12, y: 0, width: 30, height: 72)))], isClipGroup: true)
        outer.opacity = 0.5
        let image = try render([outer], only: [art.id])
        #expect(pixel(image, 9, 15) == [255, 255, 255, 255])
        #expect(abs(Int(pixel(image, 15, 15)[0]) - 128) <= 2)
        #expect(pixel(image, 25, 25) == [255, 255, 255, 255])
        #expect(pixel(image, 43, 22) == [255, 255, 255, 255])
    }

    @Test func effectsChangeTheExpectedEdges() throws {
        let red = RGBAColor(hex: 0xFF0000)
        func box(_ x: Double, _ y: Double, _ effect: Effect) -> Node {
            Node.path(.rect(CGRect(x: x, y: y, width: 14, height: 12)),
                      appearance: Appearance(fills: [Fill(.solid(.black))], effects: [effect]))
        }
        let image = try render([
            box(7, 7, .dropShadow(offset: CGPoint(x: 5, y: 8), blur: 0, color: red)),
            box(35, 7, .innerShadow(offset: CGPoint(x: 4, y: 3), blur: 0, color: red)),
            box(66, 7, .outerGlow(blur: 2, color: red)),
            box(12, 36, .gaussianBlur(radius: 2)),
            box(43, 36, .feather(radius: 2)),
        ], background: nil)
        #expect(pixel(image, 20, 23) == [255, 0, 0, 255])
        #expect(pixel(image, 20, 4)[3] == 0)
        #expect(pixel(image, 36, 9)[0] > 245)
        #expect(pixel(image, 45, 15) == [0, 0, 0, 255])
        #expect(pixel(image, 65, 13)[0] > 40)
        #expect(pixel(image, 11, 42)[3] > 35)
        #expect(pixel(image, 43, 42)[3] < 210)
        #expect(pixel(image, 42, 42)[3] == 0)
        #expect(pixel(image, 50, 42)[3] > 240)
    }

    @Test func canvasUsesLiveTransformsHiddenNodesAndIsolation() throws {
        let selection = RGBAColor(hex: 0xFF0000)
        let black = Appearance(fill: .solid(.black))
        let moved = Node.path(.rect(CGRect(x: 10, y: 10, width: 12, height: 12)), appearance: black)
        let dim = Node.path(.rect(CGRect(x: 46, y: 10, width: 12, height: 12)), appearance: black)
        let hidden = Node.path(.rect(CGRect(x: 64, y: 10, width: 12, height: 12)), appearance: black)
        let group = Node.group([moved, hidden])
        let viewSize = CGSize(width: 96, height: 72)
        var document = Document(size: viewSize)
        document.layers[0].children = [dim, group]
        let viewport = Viewport(zoom: 1, center: CGPoint(x: 48, y: 36))
        let frame = CanvasFrame(document: document, viewport: viewport, viewSize: viewSize, backingScale: 1,
                                liveTransforms: [group.id: CGAffineTransform(translationX: 10, y: 0)],
                                hiddenNodes: [hidden.id], overlay: [.handles([CGPoint(x: 20, y: 40)], .pivot, color: selection)],
                                showsArtboardLabels: false, isolatedGroup: group.id)
        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let bitmap = try #require(CGContext(data: nil, width: 96, height: 72, bitsPerComponent: 8, bytesPerRow: 0,
                                            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        bitmap.translateBy(x: 0, y: 72)
        bitmap.scaleBy(x: 1, y: -1)
        QuartzCanvas.draw(frame, in: bitmap)
        let image = try #require(bitmap.makeImage())
        #expect(pixel(image, 14, 16)[0] == 255)
        #expect(pixel(image, 25, 16)[0] == 0)
        #expect(abs(Int(pixel(image, 50, 16)[0]) - 191) <= 2)
        #expect(pixel(image, 80, 16)[0] == 255)
        #expect(pixel(image, 24, 40)[1] < 180)
    }
    @Test func textUsesLayoutBaselinesAndCanClipArtwork() throws {
        let red = Paint.solid(RGBAColor(hex: 0xFF0000))
        let text = TextContent(runs: [
            TextRun("H", style: CharacterStyle(fontName: "Helvetica-Bold", size: 26, fill: red)),
            TextRun("H", style: CharacterStyle(fontName: "Helvetica-Bold", size: 26, baselineShift: 4)),
        ], transform: CGAffineTransform(translationX: 10, y: 33))
        let painted = Node(content: .text(text), appearance: Appearance(fill: .solid(.black)))
        let art = Node.path(.rect(CGRect(x: 0, y: 0, width: 96, height: 72)), appearance: Appearance(fill: .solid(.black)))
        let clipped = Node.group([art, painted], isClipGroup: true)
        let direct = try render([painted])
        let mask = try render([clipped], background: nil)
        let layout = TextLayout.cached(for: text)
        for (index, outline) in layout.runOutlines.enumerated() {
            let path = outline.cgPath
            let covered = (0..<40).flatMap { y in (0..<60).map { ($0, y) } }.filter { x, y in
                let interior = CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)
                return path.contains(interior) && [-1.0, 1.0].allSatisfy { dx in
                    [-1.0, 1.0].allSatisfy { dy in
                        path.contains(CGPoint(x: interior.x + dx, y: interior.y + dy))
                    }
                }
            }
            #expect(!covered.isEmpty)
            for (x, y) in covered {
                #expect(pixel(mask, x, y) == [0, 0, 0, 255])
                #expect(pixel(direct, x, y) == (index == 0 ? [255, 0, 0, 255] : [0, 0, 0, 255]))
            }
        }
        #expect(pixel(mask, 0, 0)[3] == 0)
    }

}
