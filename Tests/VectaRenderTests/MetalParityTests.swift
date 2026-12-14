import CoreGraphics
import Foundation
import Testing
import VectaCore
@testable import VectaRender

/// Renders a corpus through the Metal pipeline (`ArtworkRasterizer`) and through `QuartzRenderer` and checks
/// they agree: flat interiors within 2 levels, a small mean error, and edges within anti-aliasing tolerance.
@Suite(.enabled(if: MetalTestSupport.context != nil, "needs a Metal device"))
struct MetalParityTests {
    typealias S = MetalTestSupport

    func expectClose(_ d: S.Diff, flat: Int = 2, mean: Double = 1.0, edges: Double = 0.01, _ name: String) {
        print("parity \(name): \(d)")
        #expect(d.flatMax <= flat, "\(name): \(d)")
        #expect(d.mean <= mean, "\(name): \(d)")
        #expect(d.badEdgeShare <= edges, "\(name): \(d)")
    }

    static let red = RGBAColor(r: 0.9, g: 0.1, b: 0.15)
    static let blue = RGBAColor(r: 0.1, g: 0.3, b: 0.85)
    static let green = RGBAColor(r: 0.2, g: 0.7, b: 0.3, a: 0.8)

    @Test func fillRulesHolesAndSelfIntersection() throws {
        let star = VectorPath.polygon((0..<5).map { i in
            let a = Double(i) * 4 * .pi / 5 - .pi / 2
            return CGPoint(x: 60 + 45 * cos(a), y: 60 + 45 * sin(a))
        })
        let ring = VectorPath.ellipse(in: CGRect(x: 110, y: 15, width: 80, height: 80))
            + VectorPath.ellipse(in: CGRect(x: 130, y: 35, width: 40, height: 40))
        let reversedHole = VectorPath.rect(CGRect(x: 20, y: 120, width: 70, height: 70))
            + VectorPath.rect(CGRect(x: 40, y: 140, width: 30, height: 30)).reversed()
        let nodes: [Node] = [
            .path(star, appearance: Appearance(fill: .solid(Self.red)), fillRule: .evenOdd),
            .path(star.applying(CGAffineTransform(translationX: 0, y: 0)), appearance: Appearance(fill: .solid(Self.blue.withAlpha(0.5))), fillRule: .nonZero),
            .path(ring, appearance: Appearance(fill: .solid(Self.green)), fillRule: .evenOdd),
            .path(ring, appearance: Appearance(fill: .solid(Self.blue)), fillRule: .nonZero),
            .path(reversedHole, appearance: Appearance(fill: .solid(.black)), fillRule: .nonZero),
            .path(VectorPath.ellipse(in: CGRect(x: 110, y: 110, width: 80, height: 80)), appearance: Appearance(fill: .solid(Self.red))),
        ]
        let d = try S.compare("fills", S.document(nodes), region: CGRect(x: 0, y: 0, width: 200, height: 200), scale: 1.5)
        expectClose(d, "fills")
    }

    @Test func strokesCapsJoinsDashesAlignment() throws {
        var nodes: [Node] = []
        let zig = VectorPath.polygon([CGPoint(x: 0, y: 20), CGPoint(x: 20, y: 0), CGPoint(x: 40, y: 20), CGPoint(x: 60, y: 0)], closed: false)
        for (i, cap) in LineCap.allCases.enumerated() {
            for (j, join) in LineJoin.allCases.enumerated() {
                let stroke = Stroke(.solid(Self.blue), width: 6, cap: cap, join: join)
                nodes.append(.path(zig.applying(CGAffineTransform(translationX: 15 + Double(j) * 80, y: 15 + Double(i) * 40)),
                                   appearance: Appearance(fill: nil, stroke: stroke)))
            }
        }
        let dashed = Stroke(.solid(.black), width: 3, cap: .round, dashes: [8, 5], dashPhase: 2)
        nodes.append(.path(.ellipse(in: CGRect(x: 15, y: 135, width: 60, height: 50)), appearance: Appearance(fill: nil, stroke: dashed)))
        for (k, alignment) in StrokeAlignment.allCases.enumerated() {
            let stroke = Stroke(.solid(Self.red.withAlpha(0.7)), width: 8, join: .round, alignment: alignment)
            nodes.append(.path(.rect(CGRect(x: 95 + Double(k) * 50, y: 140, width: 35, height: 35)),
                               appearance: Appearance(fill: .solid(Self.green), stroke: stroke)))
        }
        let arrows = Stroke(.solid(.black), width: 2, startArrow: .circle, endArrow: .triangle)
        nodes.append(.path(.line(from: CGPoint(x: 250, y: 30), to: CGPoint(x: 290, y: 110)), appearance: Appearance(fill: nil, stroke: arrows)))
        let d = try S.compare("strokes", S.document(nodes, size: CGSize(width: 300, height: 200)),
                              region: CGRect(x: 0, y: 0, width: 300, height: 200), scale: 2)
        expectClose(d, "strokes")
    }

    @Test func gradients() throws {
        let stops = [GradientStop(offset: 0, color: Self.red, midpoint: 0.3), GradientStop(offset: 0.6, color: Self.blue.withAlpha(0.6)),
                     GradientStop(offset: 1, color: .white)]
        let linear = Gradient(kind: .linear, stops: stops, start: CGPoint(x: 10, y: 10), end: CGPoint(x: 90, y: 60))
        let radial = Gradient(kind: .radial, stops: stops, start: CGPoint(x: 150, y: 50), end: CGPoint(x: 190, y: 70), aspectRatio: 0.5)
        let circle = Gradient(kind: .radial, stops: [GradientStop(offset: 0, color: .white), GradientStop(offset: 1, color: .black)],
                              start: CGPoint(x: 50, y: 150), end: CGPoint(x: 90, y: 150))
        let strokeGradient = Gradient.blackToWhite(from: CGPoint(x: 110, y: 110), to: CGPoint(x: 190, y: 190))
        let nodes: [Node] = [
            .path(.rect(CGRect(x: 5, y: 5, width: 90, height: 90)), appearance: Appearance(fills: [Fill(.gradient(linear))])),
            .path(.ellipse(in: CGRect(x: 105, y: 5, width: 90, height: 90)), appearance: Appearance(fills: [Fill(.gradient(radial), opacity: 0.8)])),
            .path(.rect(CGRect(x: 5, y: 105, width: 90, height: 90)), appearance: Appearance(fills: [Fill(.gradient(circle))])),
            .path(.ellipse(in: CGRect(x: 115, y: 115, width: 70, height: 70)),
                  appearance: Appearance(fill: nil, stroke: Stroke(.gradient(strokeGradient), width: 10))),
        ]
        let d = try S.compare("gradients", S.document(nodes), region: CGRect(x: 0, y: 0, width: 200, height: 200), scale: 1.5)
        expectClose(d, flat: 3, "gradients")
    }

    @Test func nestedGroupOpacityAndLayerOpacity() throws {
        var inner = Node.group([
            .path(.rect(CGRect(x: 30, y: 30, width: 80, height: 80)), appearance: Appearance(fill: .solid(Self.red))),
            .path(.rect(CGRect(x: 70, y: 70, width: 80, height: 80)), appearance: Appearance(fill: .solid(Self.blue))),
        ])
        inner.opacity = 0.6
        var outer = Node.group([inner, .path(.ellipse(in: CGRect(x: 90, y: 20, width: 90, height: 60)), appearance: Appearance(fill: .solid(Self.green)))])
        outer.opacity = 0.7
        var doc = S.document([outer])
        doc.layers.append(Layer(name: "Top", children: [.path(.rect(CGRect(x: 10, y: 120, width: 120, height: 60)),
                                                                 appearance: Appearance(fill: .solid(.black)))], opacity: 0.4))
        let d = try S.compare("opacity", doc, region: CGRect(x: 0, y: 0, width: 200, height: 200))
        expectClose(d, "opacity")
    }

    @Test(arguments: BlendMode.allCases)
    func blendModes(_ mode: BlendMode) throws {
        let backdrop = Gradient(kind: .linear, stops: [GradientStop(offset: 0, color: RGBAColor(r: 0.1, g: 0.6, b: 0.9)),
                                                       GradientStop(offset: 1, color: RGBAColor(r: 0.95, g: 0.8, b: 0.2))],
                                start: CGPoint(x: 0, y: 0), end: CGPoint(x: 100, y: 0))
        var top = Node.path(.ellipse(in: CGRect(x: 20, y: 10, width: 60, height: 60)),
                            appearance: Appearance(fill: .solid(RGBAColor(r: 0.8, g: 0.25, b: 0.4, a: 0.85))))
        top.blendMode = mode
        // The same mode on a fill (programmable blending in place) and on a node (isolated layer).
        let fillBlend = Node.path(.rect(CGRect(x: 15, y: 70, width: 70, height: 25)),
                                  appearance: Appearance(fills: [Fill(.solid(RGBAColor(r: 0.3, g: 0.9, b: 0.5)), opacity: 0.9, blendMode: mode)]))
        let nodes: [Node] = [.path(.rect(CGRect(x: 0, y: 0, width: 100, height: 100)), appearance: Appearance(fills: [Fill(.gradient(backdrop))])),
                             top, fillBlend]
        let d = try S.compare("blend-\(mode)", S.document(nodes, size: CGSize(width: 100, height: 100)),
                              region: CGRect(x: 0, y: 0, width: 100, height: 100))
        expectClose(d, flat: 3, "blend \(mode)")
    }

    @Test func clipGroupsNestedTextAndCompound() throws {
        let content = (0..<6).map { i in
            Node.path(.rect(CGRect(x: Double(i) * 30, y: 0, width: 30, height: 200)),
                      appearance: Appearance(fill: .solid(i % 2 == 0 ? Self.red : Self.blue)))
        }
        let innerClip = Node.group(content + [.path(.ellipse(in: CGRect(x: 20, y: 20, width: 120, height: 120)))], isClipGroup: true)
        let outerClip = Node.group([innerClip, .path(.rect(CGRect(x: 60, y: 0, width: 140, height: 90)))], isClipGroup: true)
        let compound = VectorPath.rect(CGRect(x: 110, y: 110, width: 80, height: 80)) + VectorPath.rect(CGRect(x: 130, y: 130, width: 40, height: 40))
        let compoundClip = Node.group(content.map { $0.applying(CGAffineTransform(translationX: 0, y: 0)) }
                                      + [.path(compound, appearance: Appearance(), fillRule: .evenOdd)], isClipGroup: true)
        let text = Node(content: .text(TextContent("Clip", style: CharacterStyle(fontName: "Helvetica-Bold", size: 48),
                                                   at: CGPoint(x: 5, y: 190))))
        let textClip = Node.group([.path(.rect(CGRect(x: 0, y: 140, width: 110, height: 60)), appearance: Appearance(fill: .solid(Self.green))), text],
                                  isClipGroup: true)
        let d = try S.compare("clips", S.document([outerClip, compoundClip, textClip]), region: CGRect(x: 0, y: 0, width: 200, height: 200), scale: 1.5)
        expectClose(d, "clips")
    }

    @Test func textWithRunFills() throws {
        var content = TextContent(runs: [TextRun("Vecta ", style: CharacterStyle(fontName: "Helvetica", size: 36)),
                                         TextRun("Metal", style: CharacterStyle(fontName: "Helvetica-Bold", size: 36, fill: .solid(Self.red)))])
        content.transform = CGAffineTransform(translationX: 10, y: 60)
        var node = Node(content: .text(content), appearance: Appearance(fill: .solid(.black), stroke: Stroke(.solid(Self.blue), width: 0.75)))
        node.name = "text"
        let plain = Node(content: .text(TextContent("Hamburgefonstiv", style: CharacterStyle(size: 18), at: CGPoint(x: 10, y: 110))),
                         appearance: Appearance(fill: .solid(.black)))
        let d = try S.compare("text", S.document([node, plain], size: CGSize(width: 260, height: 130)),
                              region: CGRect(x: 0, y: 0, width: 260, height: 130), scale: 2)
        expectClose(d, mean: 1.5, edges: 0.02, "text")
    }

    @Test func embeddedImage() throws {
        let asset = try #require(ImageAsset(data: S.quadrantPNG()))
        var doc = S.document([
            Node(content: .image(ImageContent(asset: asset.id, size: CGSize(width: 64, height: 64),
                                              transform: CGAffineTransform(translationX: 20, y: 20)))),
            Node(content: .image(ImageContent(asset: asset.id, size: CGSize(width: 32, height: 32),
                                              transform: CGAffineTransform(translationX: 120, y: 30))), opacity: 0.5),
        ])
        doc.assets[asset.id] = asset
        let d = try S.compare("image", doc, region: CGRect(x: 0, y: 0, width: 200, height: 120))
        // Interpolation between quadrants differs slightly between CoreGraphics and the GPU sampler.
        expectClose(d, flat: 2, mean: 1.5, edges: 0.03, "image")
        let metal = try ArtworkRasterizer.image(of: doc, options: ArtworkRenderOptions(region: CGRect(x: 0, y: 0, width: 200, height: 120), background: .white))
        #expect(S.pixel(metal, 30, 30) == [255, 0, 0, 255], "top-left quadrant is red")
        #expect(S.pixel(metal, 30, 75) == [0, 0, 255, 255], "bottom-left quadrant is blue")
    }

    @Test func dropShadowAndGlowMatchCoreGraphics() throws {
        var shadowed = Node.path(.rect(CGRect(x: 30, y: 30, width: 60, height: 60)), appearance: Appearance(fill: .solid(Self.red)))
        shadowed.appearance.effects = [.dropShadow(offset: CGPoint(x: 8, y: 10), blur: 6, color: RGBAColor(white: 0, a: 0.6))]
        var glowing = Node.path(.ellipse(in: CGRect(x: 120, y: 120, width: 50, height: 50)), appearance: Appearance(fill: .solid(Self.blue)))
        glowing.appearance.effects = [.outerGlow(blur: 8, color: RGBAColor(r: 1, g: 0.8, b: 0, a: 0.9))]
        let d = try S.compare("shadow", S.document([shadowed, glowing]), region: CGRect(x: 0, y: 0, width: 200, height: 200))
        expectClose(d, flat: 6, mean: 1.5, edges: 0.02, "shadow")
    }

    @Test func clipsNestedDeeperThanTheStencilHolds() throws {
        // Ten nested clips (the stencil holds seven) with an inside stroke at the bottom.
        var node = Node.path(.rect(CGRect(x: 0, y: 0, width: 200, height: 200)),
                             appearance: Appearance(fill: .solid(Self.red), stroke: Stroke(.solid(Self.blue), width: 12, alignment: .inside)))
        for level in 0..<10 {
            let inset = Double(level) * 8
            node = .group([node, .path(.ellipse(in: CGRect(x: inset, y: inset * 0.5, width: 200 - inset, height: 200 - inset * 1.2)))],
                          isClipGroup: true)
        }
        let d = try S.compare("deep-clips", S.document([node]), region: CGRect(x: 0, y: 0, width: 200, height: 200))
        expectClose(d, "deep clips")
    }
}
