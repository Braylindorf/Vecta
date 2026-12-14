import CoreGraphics
import Foundation
import Metal
import Testing
import VectaCore
@testable import VectaRender

@Suite(.enabled(if: MetalTestSupport.context != nil, "needs a Metal device"))
@MainActor
struct MetalCanvasTests {
    typealias S = MetalTestSupport

    @Test func everyShaderAndPipelineCompiles() throws {
        let context = try #require(S.context)
        try context.prepareAllPipelines()
    }

    /// Renders until progressive anti-aliasing converges and no background build is outstanding. Returns the
    /// last image.
    func converged(_ renderer: CanvasRenderer, _ frame: CanvasFrame) async throws -> CGImage {
        var image: CGImage?
        for _ in 0..<400 {
            let (img, _) = try renderer.renderOffscreen(frame)
            if let img { image = img }
            if !renderer.needsAnotherFrame && !renderer.isBuildingInBackground { break }
            // Background builds report back on the main queue.
            if renderer.isBuildingInBackground { try await Task.sleep(for: .milliseconds(5)) }
        }
        return try #require(image)
    }

    func sampleDocument() -> Document {
        var doc = Document(size: CGSize(width: 300, height: 200))
        doc.artboards.append(Artboard(name: "Second", frame: CGRect(x: 340, y: 0, width: 120, height: 120), background: RGBAColor(hex: 0xFFF4E0)))
        doc.guides = [Guide(axis: .vertical, position: 150), Guide(axis: .horizontal, position: 100)]
        let gradient = Gradient(kind: .radial, stops: [GradientStop(offset: 0, color: .white), GradientStop(offset: 1, color: RGBAColor(hex: 0x2F63C7))],
                                start: CGPoint(x: 80, y: 80), end: CGPoint(x: 140, y: 80))
        var grouped = Node.group([
            .path(.rect(CGRect(x: 160, y: 40, width: 90, height: 90)), appearance: Appearance(fill: .solid(RGBAColor(hex: 0xE5342B)))),
            .path(.ellipse(in: CGRect(x: 190, y: 70, width: 90, height: 90)), appearance: Appearance(fill: .solid(RGBAColor(hex: 0x2FA84F)))),
        ])
        grouped.opacity = 0.7
        doc.layers[0].children = [
            .path(.ellipse(in: CGRect(x: 20, y: 20, width: 120, height: 120)), appearance: Appearance(fills: [Fill(.gradient(gradient))], strokes: [Stroke(.solid(.black), width: 3)])),
            grouped,
            .path(.star(center: CGPoint(x: 400, y: 60), outerRadius: 50, innerRadius: 22, points: 5), appearance: .standard),
        ]
        return doc
    }

    func frame(_ doc: Document, size: CGSize = CGSize(width: 520, height: 300), scale: Double = 2, overlay: [OverlayItem] = [],
               live: [NodeID: CGAffineTransform] = [:], zoom: Double = 1, center: CGPoint = CGPoint(x: 240, y: 110)) -> CanvasFrame {
        CanvasFrame(document: doc, viewport: Viewport(zoom: zoom, center: center), viewSize: size, backingScale: scale,
                    liveTransforms: live, overlay: overlay)
    }

    func quartzCanvas(_ frame: CanvasFrame) -> CGImage {
        let w = Int(frame.viewSize.width * frame.backingScale), h = Int(frame.viewSize.height * frame.backingScale)
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: frame.backingScale, y: -frame.backingScale)
        QuartzCanvas.draw(frame, in: ctx)
        return ctx.makeImage()!
    }

    @Test func canvasArtworkMatchesQuartzCanvas() async throws {
        let renderer = try CanvasRenderer()
        var f = frame(sampleDocument())
        f.showsGuides = false
        f.showsArtboardLabels = false
        let metal = try await converged(renderer, f)
        let quartz = quartzCanvas(f)
        S.dump("canvas", ["metal": metal, "quartz": quartz])
        let d = S.diff(metal, quartz)
        print("parity canvas: \(d)")
        // Artboard edges are snapped to whole device pixels on the GPU; everything else matches closely.
        #expect(d.flatMax <= 2, "\(d)")
        #expect(d.mean <= 0.6, "\(d)")
        #expect(d.badEdgeShare <= 0.01, "\(d)")
    }

    @Test func chromeAndOverlayDrawAtConstantScreenSize() async throws {
        let renderer = try CanvasRenderer()
        let doc = sampleDocument()
        let overlay: [OverlayItem] = [
            .rect(CGRect(x: 160, y: 40, width: 90, height: 90), .selection),
            .handles([CGPoint(x: 160, y: 40), CGPoint(x: 250, y: 130)], .bounds, color: nil),
            .handles([CGPoint(x: 80, y: 20)], .anchorSelected, color: nil),
            .handles([CGPoint(x: 140, y: 80)], .pivot, color: nil),
            .line(from: CGPoint(x: 20, y: 160), to: CGPoint(x: 140, y: 160), .smartGuide),
            .path(.ellipse(in: CGRect(x: 20, y: 20, width: 120, height: 120)), OverlayStyle(.preview, isDashed: true)),
            .rect(CGRect(x: 300, y: 150, width: 60, height: 40), .marquee),
            .label("W: 90 pt", at: CGPoint(x: 250, y: 130)),
        ]
        // Guides are compared separately: the GPU snaps them to whole device pixels, CoreGraphics straddles two.
        var f = frame(doc, overlay: overlay)
        f.showsGuides = false
        let metal = try await converged(renderer, f)
        let quartz = quartzCanvas(f)
        S.dump("chrome", ["metal": metal, "quartz": quartz])
        let toDevice = f.viewport.transform(viewSize: f.viewSize).concatenating(CGAffineTransform(scaleX: 2, y: 2))
        // Handles are drawn in the GPU's own style (signed-distance shapes); everything else must match the
        // CoreGraphics canvas as closely as the artwork does. Compare with the handles masked out, then check
        // the handles by their pixels.
        let handlePoints = overlay.flatMap { item -> [CGPoint] in
            if case .handles(let points, _, _) = item { return points.map { $0.applying(toDevice) } }
            return []
        }
        let d = S.diff(Self.masking(metal, with: quartz, around: handlePoints, radius: 14), quartz)
        print("parity chrome (handles masked): \(d)")
        #expect(d.flatMax <= 2, "\(d)")
        #expect(d.mean <= 0.3, "\(d)")
        // Label text and dash phases differ by a pixel along their edges.
        #expect(d.badEdgeShare <= 0.004, "\(d)")
        // A vertical guide is one crisp column per view point, in the guide colour, wherever it falls.
        f.showsGuides = true
        let guided = try await converged(try CanvasRenderer(), f)
        let guideX = CGPoint(x: 150, y: 0).applying(toDevice).x
        let guideBytes = [f.appearance.guide.r, f.appearance.guide.g, f.appearance.guide.b].map { Int(($0 * 255).rounded()) } + [255]
        let column = (Int(guideX) - 3...Int(guideX) + 3).filter { S.pixel(guided, $0, 20) == guideBytes }
        #expect(column.count == 2 && column[1] == column[0] + 1, "guide columns \(column)")
        #expect(S.pixel(guided, column[0] - 1, 20) == S.pixel(metal, column[0] - 1, 20), "nothing bleeds beside the guide")
        // Selected anchor: solid accent; pivot: white ring with an accent dot.
        let accentBytes = [Int((f.appearance.accent.r * 255).rounded()), Int((f.appearance.accent.g * 255).rounded()),
                           Int((f.appearance.accent.b * 255).rounded()), 255]
        let anchor = CGPoint(x: 80, y: 20).applying(toDevice), pivot = CGPoint(x: 140, y: 80).applying(toDevice)
        #expect(S.pixel(metal, Int(anchor.x), Int(anchor.y)) == accentBytes)
        #expect(S.pixel(metal, Int(pivot.x), Int(pivot.y)) == accentBytes)
        #expect(S.pixel(metal, Int(pivot.x) + 5, Int(pivot.y)) == [255, 255, 255, 255])
        // The selection rectangle's top edge is a crisp line in the accent colour, 2 device pixels thick.
        let top = CGPoint(x: 200, y: 40).applying(toDevice)
        let accent = f.appearance.accent
        let expected = [Int((accent.r * 255).rounded()), Int((accent.g * 255).rounded()), Int((accent.b * 255).rounded()), 255]
        let row = Int(top.y.rounded())
        #expect(S.pixel(metal, Int(top.x), row - 1) == expected)
        #expect(S.pixel(metal, Int(top.x), row) == expected)
        // A bounds handle has a white centre at the corner.
        let corner = CGPoint(x: 160, y: 40).applying(toDevice)
        #expect(S.pixel(metal, Int(corner.x) + 2, Int(corner.y) + 2) == [255, 255, 255, 255])

        // Grid lines are one crisp device pixel wide (QuartzCanvas smears them over two at 2×).
        var grid = frame(doc)
        grid.showsGrid = true
        grid.showsGuides = false
        let gridded = try await converged(try CanvasRenderer(), grid)
        let plain = try await converged(try CanvasRenderer(), frame(doc))
        let y = Int(CGPoint(x: 0, y: 9).applying(toDevice).y)   // inside the artboard, away from art
        var changed: [Int] = []
        for x in 120..<200 where S.pixel(gridded, x, y) != S.pixel(plain, x, y) { changed.append(x) }
        #expect(!changed.isEmpty)
        for (a, b) in zip(changed, changed.dropFirst()) { #expect(b - a > 1, "grid columns \(changed)") }
    }

    /// `image` with the square neighbourhoods of `points` (device pixels) replaced by `reference`'s pixels.
    static func masking(_ image: CGImage, with reference: CGImage, around points: [CGPoint], radius: Int) -> CGImage {
        var a = S.rgba(image)
        let r = S.rgba(reference)
        let w = image.width, h = image.height
        for p in points {
            let cx = Int(p.x), cy = Int(p.y)
            for y in max(0, cy - radius)..<min(h, cy + radius) {
                for x in max(0, cx - radius)..<min(w, cx + radius) {
                    let o = (y * w + x) * 4
                    for c in 0..<4 { a[o + c] = r[o + c] }
                }
            }
        }
        let ctx = CGContext(data: &a, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return ctx.makeImage()!
    }

    @Test func refinesThenGoesIdle() throws {
        let renderer = try CanvasRenderer()
        let f = frame(sampleDocument())
        let (_, first) = try renderer.renderOffscreen(f)
        #expect(first.drawCalls > 0)
        #expect(renderer.needsAnotherFrame)
        var frames = 1
        while renderer.needsAnotherFrame && frames < 40 {
            _ = try renderer.renderOffscreen(f)
            frames += 1
        }
        #expect(frames == CanvasRenderer.refinementFrames)
        #expect(!renderer.needsAnotherFrame)
        // A converged, unchanged frame draws nothing.
        let (image, idle) = try renderer.renderOffscreen(f)
        #expect(image == nil)
        #expect(idle.drawCalls == 0)
        // Changing only the overlay redraws chrome over the cached artwork: no artwork draws.
        var hover = f
        hover.overlay = [.rect(CGRect(x: 20, y: 20, width: 50, height: 50), .selection)]
        let (_, chromeOnly) = try renderer.renderOffscreen(hover)
        #expect(chromeOnly.drawCalls > 0, "\(chromeOnly)")
        // Only the copy of the artwork and the chrome draw; the stats still report what is on screen.
        #expect(chromeOnly.drawCalls < first.drawCalls, "the artwork is not redrawn: \(chromeOnly) vs \(first)")
        #expect(chromeOnly.visibleNodes == 4, "\(chromeOnly)")
        #expect(!renderer.needsAnotherFrame)
    }

    @Test func liveTransformsMatchBakedGeometry() async throws {
        let original = sampleDocument()
        var doc = original
        let moved = doc.layers[0].children[1].id
        let t = CGAffineTransform(translationX: -120, y: 30).rotated(by: 0.3)
        let live = frame(doc, live: [moved: t])
        doc.updateNode(moved) { $0.apply(t) }
        let baked = frame(doc)
        let renderer = try CanvasRenderer()
        let a = try await converged(renderer, live)
        let builds = renderer.sceneCounts?.chunks
        let b = try await converged(try CanvasRenderer(), baked)
        S.dump("live", ["live": a, "baked": b])
        let d = S.diff(a, b)
        print("live vs baked: \(d)")
        #expect(d.flatMax <= 1, "\(d)")
        #expect(d.mean <= 0.2, "\(d)")
        // Moving further reuses the scene: same chunks, only transforms change.
        let scene = renderer.sceneIdentity
        let (_, stats) = try renderer.renderOffscreen(frame(original, live: [moved: t.translatedBy(x: 5, y: 5)]))
        #expect(stats.drawCalls > 0)
        #expect(renderer.sceneIdentity == scene, "no rebuild while dragging")
        #expect(renderer.sceneCounts?.chunks == builds)
    }

    @Test func deepZoomFarFromOriginStaysPrecise() async throws {
        // A 1 pt square 200 000 pt from the origin at 64000 %.
        let origin = CGPoint(x: 200_000.25, y: -150_000.5)
        var doc = Document(size: CGSize(width: 100, height: 100))
        doc.layers[0].children = [.path(.rect(CGRect(origin: origin, size: CGSize(width: 1, height: 1))),
                                        appearance: Appearance(fill: .solid(.black)))]
        let renderer = try CanvasRenderer()
        let f = CanvasFrame(document: doc, viewport: Viewport(zoom: 640, center: CGPoint(x: origin.x + 0.5, y: origin.y + 0.5)),
                            viewSize: CGSize(width: 800, height: 800), backingScale: 1)
        let image = try await converged(renderer, f)
        // The square spans view 80…720 on both axes (640 px). Check just inside and just outside every edge.
        for (x, y, inside) in [(81, 400, true), (78, 400, false), (718, 400, true), (722, 400, false),
                               (400, 81, true), (400, 78, false), (400, 718, true), (400, 722, false)] {
            let p = S.pixel(image, x, y)
            // Outside is the pasteboard (no artboard there).
            #expect(p[0] == (inside ? 0 : 42), "(\(x), \(y)) = \(p)")
        }
    }

    @Test func cullsOffscreenObjectsAndSkipsHidden() async throws {
        var doc = Document(size: CGSize(width: 1000, height: 1000))
        var nodes: [Node] = []
        for i in 0..<400 {
            let x = Double(i % 20) * 50, y = Double(i / 20) * 50
            nodes.append(.path(.rect(CGRect(x: x, y: y, width: 40, height: 40)), appearance: Appearance(fill: .solid(.black))))
        }
        doc.layers[0].children = nodes
        let renderer = try CanvasRenderer()
        let all = try renderer.renderOffscreen(CanvasFrame(document: doc, viewport: .fit(doc.artboardBounds, in: CGSize(width: 400, height: 400)),
                                                           viewSize: CGSize(width: 400, height: 400), backingScale: 1)).stats
        #expect(all.visibleNodes == 400)
        // Zoomed into one corner, only nearby chunks draw.
        let zoomed = CanvasFrame(document: doc, viewport: Viewport(zoom: 8, center: CGPoint(x: 20, y: 20)),
                                 viewSize: CGSize(width: 400, height: 400), backingScale: 1)
        let corner = try await converged(renderer, zoomed)
        #expect(S.pixel(corner, 200, 200) == [0, 0, 0, 255])
        var hidden = zoomed
        hidden.hiddenNodes = [nodes[0].id]
        let image = try await converged(try CanvasRenderer(), hidden)
        #expect(S.pixel(image, 200, 200) != [0, 0, 0, 255])
    }

    @Test func outlineModeAndIsolationDimming() async throws {
        let doc = sampleDocument()
        var f = frame(doc)
        f.outlineMode = true
        f.appearance.isDark = false
        let renderer = try CanvasRenderer()
        let outline = try await converged(renderer, f)
        let quartz = quartzCanvas(f)
        S.dump("outline", ["metal": outline, "quartz": quartz])
        let d = S.diff(outline, quartz)
        print("parity outline: \(d)")
        #expect(d.mean <= 1.5, "\(d)")
        // The inside of the filled ellipse shows the artboard, not paint.
        let toDevice = f.viewport.transform(viewSize: f.viewSize).concatenating(CGAffineTransform(scaleX: 2, y: 2))
        let inside = CGPoint(x: 80, y: 80).applying(toDevice)
        #expect(S.pixel(outline, Int(inside.x), Int(inside.y)) == [255, 255, 255, 255])

        var isolated = frame(doc)
        isolated.isolatedGroup = doc.layers[0].children[1].id
        let dimmed = try await converged(try CanvasRenderer(), isolated)
        let normal = try await converged(try CanvasRenderer(), frame(doc))
        let dimPixel = S.pixel(dimmed, Int(inside.x), Int(inside.y)), normalPixel = S.pixel(normal, Int(inside.x), Int(inside.y))
        #expect(dimPixel[0] > normalPixel[0], "outside the isolated group is dimmed: \(dimPixel) vs \(normalPixel)")
        let groupPoint = CGPoint(x: 200, y: 60).applying(toDevice)
        #expect(S.pixel(dimmed, Int(groupPoint.x), Int(groupPoint.y)) == S.pixel(normal, Int(groupPoint.x), Int(groupPoint.y)))
    }

    @Test func zoomIntoAnotherBucketRefinesInTheBackground() async throws {
        let renderer = try CanvasRenderer()
        let doc = sampleDocument()
        _ = try await converged(renderer, frame(doc))
        let before = renderer.sceneCounts
        var zoomed = frame(doc, zoom: 16, center: CGPoint(x: 80, y: 80))
        zoomed.showsGuides = false
        let (_, first) = try renderer.renderOffscreen(zoomed)
        #expect(first.drawCalls > 0, "the old geometry draws at once")
        #expect(renderer.isBuildingInBackground)
        _ = try await converged(renderer, zoomed)
        #expect(!renderer.isBuildingInBackground)
        #expect(renderer.sceneCounts?.points ?? 0 > before?.points ?? 0, "finer geometry for the new bucket")
    }

    @Test func effectsInnerShadowBlurAndFeather() throws {
        func render(_ effect: Effect) throws -> CGImage {
            var node = Node.path(.rect(CGRect(x: 30, y: 30, width: 60, height: 60)), appearance: Appearance(fill: .solid(RGBAColor(r: 0.2, g: 0.4, b: 0.9))))
            node.appearance.effects = [effect]
            return try ArtworkRasterizer.image(of: S.document([node], size: CGSize(width: 120, height: 120)),
                                               options: ArtworkRenderOptions(region: CGRect(x: 0, y: 0, width: 120, height: 120), background: .white))
        }
        let plain = try ArtworkRasterizer.image(of: S.document([.path(.rect(CGRect(x: 30, y: 30, width: 60, height: 60)),
                                                                     appearance: Appearance(fill: .solid(RGBAColor(r: 0.2, g: 0.4, b: 0.9))))],
                                                               size: CGSize(width: 120, height: 120)),
                                                options: ArtworkRenderOptions(region: CGRect(x: 0, y: 0, width: 120, height: 120), background: .white))
        let inner = try render(.innerShadow(offset: CGPoint(x: 4, y: 4), blur: 6, color: RGBAColor(white: 0, a: 0.8)))
        // Darker just inside the top-left edge, unchanged in the middle and outside.
        #expect(S.pixel(inner, 33, 33)[2] < S.pixel(plain, 33, 33)[2] - 40)
        #expect(abs(S.pixel(inner, 75, 75)[2] - S.pixel(plain, 75, 75)[2]) <= 2)
        #expect(S.pixel(inner, 20, 20) == [255, 255, 255, 255])

        let blurred = try render(.gaussianBlur(radius: 8))
        #expect(S.pixel(blurred, 26, 60)[0] < 250, "paint spreads outside the shape")
        #expect(S.pixel(blurred, 33, 60)[0] > S.pixel(plain, 33, 60)[0] + 20, "and fades inside its edge")
        #expect(abs(S.pixel(blurred, 60, 60)[2] - S.pixel(plain, 60, 60)[2]) <= 2, "the middle keeps its colour")

        let feathered = try render(.feather(radius: 10))
        #expect(S.pixel(feathered, 26, 60) == [255, 255, 255, 255], "feather never grows the shape")
        #expect(S.pixel(feathered, 30, 60)[0] > 235, "the edge fades to nothing")
        #expect(S.pixel(feathered, 35, 60)[0] > S.pixel(plain, 35, 60)[0] + 30, "and recovers further in")
        #expect(abs(S.pixel(feathered, 60, 60)[2] - S.pixel(plain, 60, 60)[2]) <= 2)
    }

    @Test func largeExportIsTiled() throws {
        var doc = Document(size: CGSize(width: 1500, height: 1200))
        doc.layers[0].children = [.path(.ellipse(in: CGRect(x: 0, y: 0, width: 1500, height: 1200)),
                                        appearance: Appearance(fill: .solid(RGBAColor(r: 1, g: 0, b: 0))))]
        let options = ArtworkRenderOptions(region: doc.artboardBounds, scale: 2, background: .white)
        let image = try OffscreenRenderer.image(of: doc, options: options, context: try #require(S.context), samples: 2)
        #expect(image.width == 3000 && image.height == 2400)
        // Pixels from four different tiles.
        for (x, y) in [(1500, 1200), (2100, 1200), (1500, 2100), (2950, 150)] {
            let expected = x == 2950 ? [255, 255, 255, 255] : [255, 0, 0, 255]
            #expect(S.pixel(image, x, y) == expected, "(\(x), \(y))")
        }
    }
}
