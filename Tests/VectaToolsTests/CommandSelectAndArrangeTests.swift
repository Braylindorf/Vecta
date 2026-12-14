import CoreGraphics
import Foundation
import Testing
import VectaCore
@testable import VectaTools

@Suite struct CommandSelectAndArrangeTests {
    private func coloredRect(_ rect: CGRect, fill: RGBAColor?, stroke: RGBAColor? = .black, width: Double = 1) -> Node {
        let app = Appearance(
            fill: fill.map { .solid($0) },
            stroke: stroke.map { Stroke(.solid($0), width: width) }
        )
        return Node.path(.rect(rect), appearance: app)
    }

    @Test func selectAllDeselectInverseRespectIsolationLockedAndHidden() {
        var doc = Document(size: CGSize(width: 400, height: 400))
        let a = coloredRect(CGRect(x: 0, y: 0, width: 20, height: 20), fill: .white)
        var locked = coloredRect(CGRect(x: 30, y: 0, width: 20, height: 20), fill: .white)
        locked.isLocked = true
        var hidden = coloredRect(CGRect(x: 60, y: 0, width: 20, height: 20), fill: .white)
        hidden.isVisible = false
        let child1 = coloredRect(CGRect(x: 90, y: 0, width: 20, height: 20), fill: .white)
        let child2 = coloredRect(CGRect(x: 120, y: 0, width: 20, height: 20), fill: .white)
        let grp = Node.group([child1, child2])
        doc.layers[0].children = [a, locked, hidden, grp]

        var lockedLayer = Layer(name: "Locked", children: [coloredRect(CGRect(x: 0, y: 50, width: 20, height: 20), fill: .white)])
        lockedLayer.isLocked = true
        doc.layers.append(lockedLayer)

        var selection = Selection()
        let beforeDoc = doc

        // Select All selects only visible unlocked top-level objects on unlocked visible layers.
        #expect(DocumentCommands.availability(of: .selectAll, document: doc, selection: selection).enabled)
        #expect(DocumentCommands.perform(.selectAll, document: &doc, selection: &selection) == nil)
        #expect(doc == beforeDoc)
        #expect(selection.nodes == [a.id, grp.id])

        // Already all selected -> Select All disabled with reason.
        let allAvail = DocumentCommands.availability(of: .selectAll, document: doc, selection: selection)
        #expect(!allAvail.enabled && allAvail.reason != nil)

        // Inverse from all selected -> empty.
        #expect(DocumentCommands.availability(of: .selectInverse, document: doc, selection: selection).enabled)
        #expect(DocumentCommands.perform(.selectInverse, document: &doc, selection: &selection) == nil)
        #expect(selection.isEmpty)

        // Inverse from partial selection.
        selection.set([a.id])
        #expect(DocumentCommands.perform(.selectInverse, document: &doc, selection: &selection) == nil)
        #expect(selection.nodes == [grp.id])

        // Deselect.
        #expect(DocumentCommands.availability(of: .deselect, document: doc, selection: selection).enabled)
        #expect(DocumentCommands.perform(.deselect, document: &doc, selection: &selection) == nil)
        #expect(selection.isEmpty)
        #expect(!DocumentCommands.availability(of: .deselect, document: doc, selection: selection).enabled)

        // Isolation mode restricts selectAll and selectInverse to the isolated group's editable children.
        let isoEnv = CommandEnvironment(isolatedGroup: grp.id)
        #expect(DocumentCommands.perform(.selectAll, document: &doc, selection: &selection, environment: isoEnv) == nil)
        #expect(selection.nodes == [child1.id, child2.id])
        selection.set([child1.id])
        #expect(DocumentCommands.perform(.selectInverse, document: &doc, selection: &selection, environment: isoEnv) == nil)
        #expect(selection.nodes == [child2.id])
    }

    @Test func selectSameFillStrokeAndAppearanceUseKeyObject() {
        var doc = Document(size: CGSize(width: 400, height: 400))
        let red = RGBAColor(hex: 0xFF0000)
        let blue = RGBAColor(hex: 0x0000FF)
        let green = RGBAColor(hex: 0x00FF00)

        let n1 = coloredRect(CGRect(x: 0, y: 0, width: 20, height: 20), fill: red, stroke: .black, width: 1)
        let n2 = coloredRect(CGRect(x: 30, y: 0, width: 20, height: 20), fill: red, stroke: green, width: 2)
        let n3 = coloredRect(CGRect(x: 60, y: 0, width: 20, height: 20), fill: blue, stroke: .black, width: 1)
        let n4 = coloredRect(CGRect(x: 90, y: 0, width: 20, height: 20), fill: red, stroke: .black, width: 1)
        var lockedRed = coloredRect(CGRect(x: 120, y: 0, width: 20, height: 20), fill: red, stroke: .black, width: 1)
        lockedRed.isLocked = true
        doc.layers[0].children = [n1, n2, n3, n4, lockedRed]

        // Key object is last selected (n1).
        var sel = Selection(nodes: [n3.id, n1.id])
        #expect(DocumentCommands.perform(.selectSameFill, document: &doc, selection: &sel) == nil)
        #expect(Set(sel.nodes) == Set([n1.id, n2.id, n4.id]))

        // Calling again when selection already matches is disabled.
        #expect(!DocumentCommands.availability(of: .selectSameFill, document: doc, selection: sel).enabled)

        // Same stroke color against n1 (black stroke) -> n1, n3, n4.
        sel.set([n1.id])
        #expect(DocumentCommands.perform(.selectSameStroke, document: &doc, selection: &sel) == nil)
        #expect(Set(sel.nodes) == Set([n1.id, n3.id, n4.id]))

        // Same full appearance against n1 (red fill + 1pt black stroke) -> n1, n4 only.
        sel.set([n1.id])
        #expect(DocumentCommands.perform(.selectSameAppearance, document: &doc, selection: &sel) == nil)
        #expect(Set(sel.nodes) == Set([n1.id, n4.id]))

        // Unique object -> disabled with reason.
        sel.set([n2.id])
        let uniqueAvail = DocumentCommands.availability(of: .selectSameAppearance, document: doc, selection: sel)
        #expect(!uniqueAvail.enabled && uniqueAvail.reason != nil)
    }

    @Test func arrangeMultiSelectionPreservesRelativeOrderAndAvailability() {
        var doc = Document(size: CGSize(width: 400, height: 400))
        let nodes = (0..<5).map { i in coloredRect(CGRect(x: Double(i) * 30, y: 0, width: 20, height: 20), fill: .white) }
        let ids = nodes.map(\.id)
        doc.layers[0].children = nodes

        // Select [0, 2] and bring forward -> [1, 0, 3, 2, 4]
        var sel = Selection(nodes: [ids[0], ids[2]])
        #expect(DocumentCommands.perform(.bringForward, document: &doc, selection: &sel) == "Bring Forward")
        #expect(doc.layers[0].children.map(\.id) == [ids[1], ids[0], ids[3], ids[2], ids[4]])

        // Bring to front -> [1, 3, 4, 0, 2] (relative order 0 before 2 preserved)
        #expect(DocumentCommands.perform(.bringToFront, document: &doc, selection: &sel) == "Bring to Front")
        #expect(doc.layers[0].children.map(\.id) == [ids[1], ids[3], ids[4], ids[0], ids[2]])

        // Already at front -> bringToFront and bringForward are disabled and return nil.
        #expect(!DocumentCommands.availability(of: .bringToFront, document: doc, selection: sel).enabled)
        #expect(!DocumentCommands.availability(of: .bringForward, document: doc, selection: sel).enabled)
        let snap = doc
        #expect(DocumentCommands.perform(.bringToFront, document: &doc, selection: &sel) == nil)
        #expect(doc == snap)

        // Send backward -> [1, 3, 0, 2, 4]
        #expect(DocumentCommands.perform(.sendBackward, document: &doc, selection: &sel) == "Send Backward")
        #expect(doc.layers[0].children.map(\.id) == [ids[1], ids[3], ids[0], ids[2], ids[4]])

        // Send to back -> [0, 2, 1, 3, 4]
        #expect(DocumentCommands.perform(.sendToBack, document: &doc, selection: &sel) == "Send to Back")
        #expect(doc.layers[0].children.map(\.id) == [ids[0], ids[2], ids[1], ids[3], ids[4]])

        // Already at back -> disabled.
        #expect(!DocumentCommands.availability(of: .sendToBack, document: doc, selection: sel).enabled)
        #expect(!DocumentCommands.availability(of: .sendBackward, document: doc, selection: sel).enabled)
    }

    @Test func arrangeWorksInsideNestedGroupsAndProtectsClipShape() {
        var doc = Document(size: CGSize(width: 400, height: 400))
        let a = coloredRect(CGRect(x: 0, y: 0, width: 20, height: 20), fill: .white)
        let b = coloredRect(CGRect(x: 10, y: 0, width: 20, height: 20), fill: .white)
        let clip = coloredRect(CGRect(x: 0, y: 0, width: 50, height: 50), fill: .white)
        let clipGroup = Node.group([a, b, clip], isClipGroup: true)
        doc.layers[0].children = [clipGroup]

        // Bring `a` forward inside clip group -> swaps with `b`, stays behind `clip`.
        var sel = Selection(nodes: [a.id])
        #expect(DocumentCommands.perform(.bringForward, document: &doc, selection: &sel) == "Bring Forward")
        #expect(doc.node(clipGroup.id)?.children.map(\.id) == [b.id, a.id, clip.id])

        // `a` cannot jump above `clip`!
        #expect(!DocumentCommands.availability(of: .bringForward, document: doc, selection: sel).enabled)
    }

    @Test func lockUnlockHideShowAndUngroupClipGroup() {
        var doc = Document(size: CGSize(width: 400, height: 400))
        let a = coloredRect(CGRect(x: 0, y: 0, width: 20, height: 20), fill: .white)
        let b = coloredRect(CGRect(x: 30, y: 0, width: 20, height: 20), fill: .white)
        doc.layers[0].children = [a, b]

        // Initially nothing locked or hidden.
        #expect(!DocumentCommands.availability(of: .unlockAll, document: doc, selection: .empty).enabled)
        #expect(!DocumentCommands.availability(of: .showAll, document: doc, selection: .empty).enabled)

        var sel = Selection(nodes: [a.id])
        #expect(DocumentCommands.perform(.lock, document: &doc, selection: &sel) == "Lock Selection")
        #expect(sel.isEmpty && doc.node(a.id)?.isLocked == true)

        // Cannot delete locked node even if forced into selection.
        var badSel = Selection(nodes: [a.id])
        #expect(!DocumentCommands.availability(of: .delete, document: doc, selection: badSel).enabled)
        #expect(DocumentCommands.perform(.delete, document: &doc, selection: &badSel) == nil)
        #expect(doc.contains(a.id))

        #expect(DocumentCommands.perform(.unlockAll, document: &doc, selection: &sel) == "Unlock All")
        #expect(doc.node(a.id)?.isLocked == false && sel.nodes == [a.id])

        // Hide and Show All.
        #expect(DocumentCommands.perform(.hide, document: &doc, selection: &sel) == "Hide Selection")
        #expect(sel.isEmpty && doc.node(a.id)?.isVisible == false)
        #expect(DocumentCommands.perform(.showAll, document: &doc, selection: &sel) == "Show All")
        #expect(doc.node(a.id)?.isVisible == true && sel.nodes == [a.id])

        // Ungroup releases a clip group properly.
        sel.set([a.id, b.id])
        #expect(DocumentCommands.perform(.makeClippingMask, document: &doc, selection: &sel) == "Make Clipping Mask")
        #expect(doc.layers[0].children.count == 1 && doc.layers[0].children[0].group?.isClipGroup == true)
        #expect(DocumentCommands.perform(.ungroup, document: &doc, selection: &sel) == "Ungroup")
        #expect(doc.layers[0].children.map(\.id) == [a.id, b.id])
        #expect(sel.nodes == [a.id, b.id])
    }

    @Test func groupThenUngroupIdentityOnAdjacentSelection() {
        var doc = Document(size: CGSize(width: 400, height: 400))
        let nodes = (0..<4).map { i in coloredRect(CGRect(x: Double(i) * 40, y: 0, width: 30, height: 30), fill: .white) }
        let ids = nodes.map(\.id)
        doc.layers[0].children = nodes

        var sel = Selection(nodes: [ids[1], ids[2]])
        #expect(DocumentCommands.perform(.group, document: &doc, selection: &sel) == "Group")
        #expect(DocumentCommands.perform(.ungroup, document: &doc, selection: &sel) == "Ungroup")
        #expect(doc.layers[0].children.map(\.id) == ids)
    }

    @Test func handlesThousandsOfObjectsWithoutQuadraticBlowup() {
        var doc = Document(size: CGSize(width: 4000, height: 4000))
        let count = 2000
        doc.layers[0].children = (0..<count).map { i in
            Node.path(.rect(CGRect(x: Double(i % 50) * 20, y: Double(i / 50) * 20, width: 10, height: 10)))
        }
        var sel = Selection()
        _ = DocumentCommands.perform(.selectAll, document: &doc, selection: &sel)
        #expect(sel.count == count)
        #expect(DocumentCommands.perform(.move(dx: 5, dy: 10, copy: false), document: &doc, selection: &sel) == "Move")
        #expect(doc.layers[0].children[0].geometryBounds.origin == CGPoint(x: 5, y: 10))
        #expect(DocumentCommands.perform(.duplicate, document: &doc, selection: &sel) == "Duplicate")
        #expect(doc.layers[0].children.count == count * 2)
        #expect(DocumentCommands.perform(.delete, document: &doc, selection: &sel) == "Delete")
        #expect(doc.layers[0].children.count == count)
    }
}
