import CoreGraphics
import Foundation
import Testing
import VectaCore
@testable import VectaTools

@Suite struct CommandTransformAndAlignTests {
    private func rectNode(_ r: CGRect, strokeWidth: Double = 2) -> Node {
        Node.path(.rect(r), appearance: Appearance(fill: .solid(.white), stroke: Stroke(.solid(.black), width: strokeWidth)))
    }

    @Test func rotateClockwiseAndInverseIdentity() {
        var doc = Document(size: CGSize(width: 400, height: 400))
        // Off-centre point/rect: (100, 0, 20, 20) rotated +90° clockwise around (0, 0) in y-down space lands near (-20, 100).
        let n = rectNode(CGRect(x: 100, y: 0, width: 20, height: 20))
        doc.layers[0].children = [n]
        var sel = Selection(nodes: [n.id])

        #expect(DocumentCommands.perform(.rotate(degrees: 90, pivot: .zero, copy: false), document: &doc, selection: &sel) == "Rotate")
        let rotatedBounds = doc.node(n.id)!.geometryBounds
        #expect(abs(rotatedBounds.midX - (-10)) < 1e-4)
        #expect(abs(rotatedBounds.midY - 110) < 1e-4)

        // Rotate back by -90° restores exact original bounds.
        #expect(DocumentCommands.perform(.rotate(degrees: -90, pivot: .zero, copy: false), document: &doc, selection: &sel) == "Rotate")
        let restored = doc.node(n.id)!.geometryBounds
        #expect(abs(restored.minX - 100) < 1e-4 && abs(restored.minY - 0) < 1e-4)
        #expect(abs(restored.width - 20) < 1e-4 && abs(restored.height - 20) < 1e-4)

        // Zero rotation without copy is disabled and returns nil.
        #expect(!DocumentCommands.availability(of: .rotate(degrees: 0, pivot: nil, copy: false), document: doc, selection: sel).enabled)
        #expect(DocumentCommands.perform(.rotate(degrees: 360, pivot: nil, copy: false), document: &doc, selection: &sel) == nil)
    }

    @Test func scaleRespectsScaleStrokesAndCopyAndTransformAgain() {
        var doc = Document(size: CGSize(width: 400, height: 400))
        let n = rectNode(CGRect(x: 10, y: 10, width: 20, height: 20), strokeWidth: 4)
        doc.layers[0].children = [n]
        var sel = Selection(nodes: [n.id])

        // Scale without scaleStrokes.
        var opts = ToolOptions()
        opts.scaleStrokes = false
        let envNoScale = CommandEnvironment(options: opts)
        #expect(DocumentCommands.perform(.scale(x: 2, y: 2, pivot: nil, copy: false), document: &doc, selection: &sel, environment: envNoScale) == "Scale")
        #expect(abs(doc.node(n.id)!.geometryBounds.width - 40) < 1e-4)
        #expect(abs(doc.node(n.id)!.appearance.strokes[0].width - 4) < 1e-4)

        // Scale with scaleStrokes = true and copy = true.
        opts.scaleStrokes = true
        let envScale = CommandEnvironment(options: opts)
        let copyCmd = EditCommand.scale(x: 0.5, y: 0.5, pivot: nil, copy: true)
        #expect(DocumentCommands.perform(copyCmd, document: &doc, selection: &sel, environment: envScale) == "Scale")
        #expect(doc.layers[0].children.count == 2)
        let copyID = sel.nodes[0]
        #expect(copyID != n.id)
        #expect(abs(doc.node(copyID)!.geometryBounds.width - 20) < 1e-4)
        #expect(abs(doc.node(copyID)!.appearance.strokes[0].width - 2) < 1e-4)

        // Transform Again repeats lastTransform.
        #expect(!DocumentCommands.availability(of: .transformAgain, document: doc, selection: sel, environment: envScale).enabled)
        let repeatEnv = CommandEnvironment(options: opts, lastTransform: .move(dx: 25, dy: 0, copy: true))
        #expect(DocumentCommands.availability(of: .transformAgain, document: doc, selection: sel, environment: repeatEnv).enabled)
        #expect(DocumentCommands.perform(.transformAgain, document: &doc, selection: &sel, environment: repeatEnv) == "Transform Again")
        #expect(doc.layers[0].children.count == 3)
        let thirdID = sel.nodes[0]
        #expect(abs(doc.node(thirdID)!.geometryBounds.minX - (doc.node(copyID)!.geometryBounds.minX + 25)) < 1e-4)

        // Invalid scale 0 is disabled.
        #expect(!DocumentCommands.availability(of: .scale(x: 0, y: 1, pivot: nil, copy: false), document: doc, selection: sel).enabled)
    }

    @Test func reflectAndShearAxesAndLiveShapeClearing() {
        var doc = Document(size: CGSize(width: 400, height: 400))
        // Asymmetric triangle so reflection visibly flips orientation.
        let tri = Node.path(.polygon([CGPoint(x: 0, y: 0), CGPoint(x: 40, y: 0), CGPoint(x: 0, y: 20)]))
        let liveRect = Node.shape(.rectangle(frame: CGRect(x: 100, y: 100, width: 40, height: 20), cornerRadii: [0], rotation: 0))
        doc.layers[0].children = [tri, liveRect]

        // Vertical reflect flips left-to-right across pivot x=20: (40,0) -> (0,0), (0,20) -> (40,20).
        var sel = Selection(nodes: [tri.id])
        #expect(DocumentCommands.perform(.reflect(.vertical, pivot: CGPoint(x: 20, y: 10), copy: false), document: &doc, selection: &sel) == "Reflect")
        let pts = doc.node(tri.id)!.path!.subpaths[0].anchors.map(\.point)
        #expect(abs(pts[0].x - 40) < 1e-4 && abs(pts[1].x - 0) < 1e-4 && abs(pts[2].x - 40) < 1e-4)

        // Horizontal reflect flips top-to-bottom across pivot y=10: y=0 -> y=20, y=20 -> y=0.
        #expect(DocumentCommands.perform(.reflect(.horizontal, pivot: CGPoint(x: 20, y: 10), copy: false), document: &doc, selection: &sel) == "Reflect")
        let pts2 = doc.node(tri.id)!.path!.subpaths[0].anchors.map(\.point)
        #expect(abs(pts2[0].y - 20) < 1e-4 && abs(pts2[2].y - 0) < 1e-4)

        // Shear clears liveShape and rejects 90° and 0°.
        sel.set([liveRect.id])
        #expect(!DocumentCommands.availability(of: .shear(degrees: 90, axis: .horizontal, pivot: nil, copy: false), document: doc, selection: sel).enabled)
        #expect(!DocumentCommands.availability(of: .shear(degrees: 0, axis: .horizontal, pivot: nil, copy: false), document: doc, selection: sel).enabled)
        #expect(DocumentCommands.perform(.shear(degrees: 45, axis: .horizontal, pivot: nil, copy: false), document: &doc, selection: &sel) == "Shear")
        #expect(doc.node(liveRect.id)!.pathContent?.liveShape == nil)
        #expect(doc.node(liveRect.id)!.geometryBounds.width > 55) // 40 + 20 * tan(45°) = 60
    }

    @Test func alignModesAgainstSelectionKeyObjectAndArtboard() {
        var doc = Document(artboards: [
            Artboard(name: "Board 1", frame: CGRect(x: 0, y: 0, width: 200, height: 100)),
            Artboard(name: "Board 2", frame: CGRect(x: 300, y: 0, width: 200, height: 100)),
        ])
        let a = rectNode(CGRect(x: 10, y: 10, width: 20, height: 20))
        let b = rectNode(CGRect(x: 80, y: 50, width: 40, height: 30))
        doc.layers[0].children = [a, b]

        // Align left to selection: b moves to minX = 10.
        var sel = Selection(nodes: [a.id, b.id])
        #expect(DocumentCommands.perform(.align(.left, to: .selection), document: &doc, selection: &sel) == "Align")
        #expect(abs(doc.node(a.id)!.geometryBounds.minX - 10) < 1e-4)
        #expect(abs(doc.node(b.id)!.geometryBounds.minX - 10) < 1e-4)

        // Already left-aligned -> disabled and returns nil.
        #expect(!DocumentCommands.availability(of: .align(.left, to: .selection), document: doc, selection: sel).enabled)
        #expect(DocumentCommands.perform(.align(.left, to: .selection), document: &doc, selection: &sel) == nil)

        // Align bottom to keyObject: b is last selected (key object), so b stays at maxY = 80 and a moves to maxY = 80.
        #expect(DocumentCommands.perform(.align(.bottom, to: .keyObject), document: &doc, selection: &sel) == "Align")
        #expect(abs(doc.node(b.id)!.geometryBounds.maxY - 80) < 1e-4)
        #expect(abs(doc.node(a.id)!.geometryBounds.maxY - 80) < 1e-4)

        // Align centerHorizontal & centerVertical to artboard (Board 1: center = (100, 50)).
        sel.set([a.id])
        #expect(DocumentCommands.perform(.align(.centerHorizontal, to: .artboard), document: &doc, selection: &sel) == "Align")
        #expect(DocumentCommands.perform(.align(.centerVertical, to: .artboard), document: &doc, selection: &sel) == "Align")
        #expect(abs(doc.node(a.id)!.geometryBounds.midX - 100) < 1e-4)
        #expect(abs(doc.node(a.id)!.geometryBounds.midY - 50) < 1e-4)

        // Align right to second artboard when object is inside Board 2.
        let c = rectNode(CGRect(x: 320, y: 20, width: 20, height: 20))
        doc.layers[0].children.append(c)
        sel.set([c.id])
        #expect(DocumentCommands.perform(.align(.right, to: .artboard), document: &doc, selection: &sel) == "Align")
        #expect(abs(doc.node(c.id)!.geometryBounds.maxX - 500) < 1e-4)
    }

    @Test func distributeAllModesIncludingEqualSpacing() {
        var doc = Document(size: CGSize(width: 500, height: 500))
        // Different widths to clearly distinguish spacing from center/edge distribution.
        let a = rectNode(CGRect(x: 0, y: 0, width: 20, height: 10))
        let b = rectNode(CGRect(x: 30, y: 50, width: 60, height: 40))
        let c = rectNode(CGRect(x: 200, y: 200, width: 20, height: 10))
        doc.layers[0].children = [a, b, c]

        // Two objects cannot distribute to selection.
        let twoSel = Selection(nodes: [a.id, b.id])
        #expect(!DocumentCommands.availability(of: .distribute(.spacingHorizontal, to: .selection), document: doc, selection: twoSel).enabled)

        // Horizontal spacing distribution across [0, 220]: total width = 100, remaining = 120 -> two gaps of 60.
        var sel = Selection(nodes: [a.id, b.id, c.id])
        #expect(DocumentCommands.perform(.distribute(.spacingHorizontal, to: .selection), document: &doc, selection: &sel) == "Distribute")
        let ba = doc.node(a.id)!.geometryBounds
        let bb = doc.node(b.id)!.geometryBounds
        let bc = doc.node(c.id)!.geometryBounds
        let gap1 = bb.minX - ba.maxX
        let gap2 = bc.minX - bb.maxX
        #expect(abs(gap1 - 60) < 1e-4 && abs(gap2 - 60) < 1e-4)
        #expect(!DocumentCommands.availability(of: .distribute(.spacingHorizontal, to: .selection), document: doc, selection: sel).enabled)

        // Vertical spacing distribution across [0, 210]: total height = 60, remaining = 150 -> two gaps of 75.
        #expect(DocumentCommands.perform(.distribute(.spacingVertical, to: .selection), document: &doc, selection: &sel) == "Distribute")
        let va = doc.node(a.id)!.geometryBounds
        let vb = doc.node(b.id)!.geometryBounds
        let vc = doc.node(c.id)!.geometryBounds
        #expect(abs((vb.minY - va.maxY) - 75) < 1e-4)
        #expect(abs((vc.minY - vb.maxY) - 75) < 1e-4)

        // Distribute with keyObject keeps key object stationary (b is last in selection).
        // First nudge b off-center so centers are NOT already evenly spaced (10, 110, 210).
        var nudgeSel = Selection(nodes: [b.id])
        #expect(DocumentCommands.perform(.move(dx: -30, dy: 0, copy: false), document: &doc, selection: &nudgeSel) == "Move")
        sel = Selection(nodes: [a.id, c.id, b.id])
        let keyBefore = doc.node(b.id)!.geometryBounds
        #expect(DocumentCommands.perform(.distribute(.centerHorizontal, to: .keyObject), document: &doc, selection: &sel) == "Distribute")
        let ka = doc.node(a.id)!.geometryBounds
        let kb = doc.node(b.id)!.geometryBounds
        let kc = doc.node(c.id)!.geometryBounds
        #expect(abs(kb.midX - keyBefore.midX) < 1e-4) // key object stayed put!
        #expect(abs((kb.midX - ka.midX) - (kc.midX - kb.midX)) < 1e-4) // equal center intervals!

        // Distribute spacingHorizontal to artboard [0, 500]: first at 0, last maxX at 500, equal gaps of (500-100)/2 = 200.
        #expect(DocumentCommands.perform(.distribute(.spacingHorizontal, to: .artboard), document: &doc, selection: &sel) == "Distribute")
        let aa = doc.node(a.id)!.geometryBounds
        let ab = doc.node(b.id)!.geometryBounds
        let ac = doc.node(c.id)!.geometryBounds
        #expect(abs(aa.minX - 0) < 1e-4 && abs(ac.maxX - 500) < 1e-4)
        #expect(abs((ab.minX - aa.maxX) - 200) < 1e-4)
        #expect(abs((ac.minX - ab.maxX) - 200) < 1e-4)

        // Distribute left, right, top, centerVertical, bottom across artboard/selection.
        for mode in [DistributeMode.left, .right, .top, .centerVertical, .bottom] {
            var d = Document(size: CGSize(width: 400, height: 400))
            let x1 = rectNode(CGRect(x: 10, y: 10, width: 20, height: 20))
            let x2 = rectNode(CGRect(x: 40, y: 35, width: 30, height: 25))
            let x3 = rectNode(CGRect(x: 200, y: 250, width: 40, height: 30))
            d.layers[0].children = [x1, x2, x3]
            var s = Selection(nodes: [x1.id, x2.id, x3.id])
            #expect(DocumentCommands.perform(.distribute(mode, to: .selection), document: &d, selection: &s) == "Distribute")
            #expect(!DocumentCommands.availability(of: .distribute(mode, to: .selection), document: d, selection: s).enabled)
        }
    }
}
