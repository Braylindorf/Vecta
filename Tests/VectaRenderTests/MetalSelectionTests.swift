import CoreGraphics
import Testing
import VectaCore
@testable import VectaRender

@Suite(.enabled(if: MetalTestSupport.context != nil, "needs a Metal device"))
@MainActor struct MetalSelectionTests {
    @Test(arguments: [0, SceneBuilder.nestedNodes])
    func selectedChildKeepsAncestorClipsAndOpacity(siblings: Int) throws {
        let art = Node.path(.rect(CGRect(x: 0, y: 0, width: 80, height: 70)), appearance: Appearance(fill: .solid(.black)))
        let mask = Node.path(.rect(CGRect(x: 10, y: 10, width: 40, height: 40)))
        let others = (0..<siblings).map { _ in Node.path(.rect(CGRect(x: 0, y: 0, width: 80, height: 70)),
                                                         appearance: Appearance(fill: .solid(.white))) }
        let inner = Node.group([art] + others + [mask], isClipGroup: true)
        var group = Node.group([inner])
        group.opacity = 0.5
        let doc = MetalTestSupport.document([group])
        var options = ArtworkRenderOptions(region: doc.artboards[0].frame, scale: 1, background: .white)
        options.only = [art.id]
        let ref = try #require(QuartzRenderer.image(of: doc, options: options))
        let image = try ArtworkRasterizer.image(of: doc, options: options)
        #expect(MetalTestSupport.pixel(image, 5, 15) == [255, 255, 255, 255])
        #expect(abs(MetalTestSupport.pixel(image, 20, 20)[0] - 128) <= 2)
        #expect(MetalTestSupport.diff(image, ref).flatMax <= 2)
    }
}
