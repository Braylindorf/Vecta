import CoreGraphics
import Foundation
import Testing
import VectaCore
@testable import VectaTools

@Suite struct CommandCompoundPathfinderExpandTests {
    private func box(_ rect: CGRect, fill: RGBAColor, stroke: RGBAColor? = .black, width: Double = 2) -> Node {
        Node.path(
            .rect(rect),
            appearance: Appearance(fill: .solid(fill), stroke: stroke.map { Stroke(.solid($0), width: width) })
        )
    }

    private func area(of path: VectorPath) -> Double {
        abs(path.area)
    }

    @Test func compoundPathTakesBackmostAppearanceAndCreatesEvenOddHoleThenReleases() {
        var doc = Document(size: CGSize(width: 400, height: 400))
        let red = RGBAColor(hex: 0xE5342B)
        let blue = RGBAColor(hex: 0x2F63C7)
        let outer = box(CGRect(x: 0, y: 0, width: 100, height: 100), fill: red)
        let inner = box(CGRect(x: 25, y: 25, width: 50, height: 50), fill: blue)
        doc.layers[0].children = [outer, inner]

        var sel = Selection(nodes: [outer.id, inner.id])
        #expect(DocumentCommands.perform(.makeCompoundPath, document: &doc, selection: &sel) == "Make Compound Path")
        #expect(doc.layers[0].children.count == 1)
        let compound = doc.layers[0].children[0]
        #expect(sel.nodes == [compound.id])
        #expect(compound.pathContent?.fillRule == .evenOdd)
        #expect(compound.appearance.fills[0].paint == .solid(red)) // backmost appearance
        #expect(compound.path!.subpaths.count == 2)
        // Even-odd rule punches a hole in the center!
        #expect(compound.path!.contains(CGPoint(x: 10, y: 10), rule: .evenOdd))
        #expect(!compound.path!.contains(CGPoint(x: 50, y: 50), rule: .evenOdd))

        // Release splits back into 2 separate paths.
        #expect(DocumentCommands.perform(.releaseCompoundPath, document: &doc, selection: &sel) == "Release Compound Path")
        #expect(doc.layers[0].children.count == 2 && sel.count == 2)
        #expect(!DocumentCommands.availability(of: .releaseCompoundPath, document: doc, selection: sel).enabled)
    }

    @Test func clippingMaskUsesFrontmostObjectAndReleasesCleanly() {
        var doc = Document(size: CGSize(width: 400, height: 400))
        let bg = box(CGRect(x: 0, y: 0, width: 200, height: 200), fill: RGBAColor(hex: 0x2F63C7))
        let mask = Node.path(.ellipse(in: CGRect(x: 50, y: 50, width: 80, height: 80)))
        doc.layers[0].children = [bg, mask]

        var sel = Selection(nodes: [bg.id, mask.id])
        #expect(DocumentCommands.perform(.makeClippingMask, document: &doc, selection: &sel) == "Make Clipping Mask")
        #expect(doc.layers[0].children.count == 1)
        let clipGroup = doc.layers[0].children[0]
        #expect(clipGroup.group?.isClipGroup == true)
        #expect(clipGroup.children.map(\.id) == [bg.id, mask.id]) // frontmost is clip shape
        #expect(abs(clipGroup.geometryBounds.width - 80) < 0.1)

        #expect(DocumentCommands.perform(.releaseClippingMask, document: &doc, selection: &sel) == "Release Clipping Mask")
        #expect(doc.layers[0].children.map(\.id) == [bg.id, mask.id])
        #expect(sel.nodes == [bg.id, mask.id])
        #expect(!DocumentCommands.availability(of: .releaseClippingMask, document: doc, selection: sel).enabled)
    }

    @Test func pathfinderShapeModesUniteMinusFrontMinusBackIntersectExclude() {
        let red = RGBAColor(hex: 0xE5342B)
        let blue = RGBAColor(hex: 0x2F63C7)
        let rectA = CGRect(x: 0, y: 0, width: 100, height: 100) // area 10,000
        let rectB = CGRect(x: 50, y: 0, width: 100, height: 100) // overlap 50x100 = 5,000

        func run(_ op: PathfinderOperation) -> Node {
            var doc = Document(size: CGSize(width: 400, height: 400))
            let a = box(rectA, fill: red)
            let b = box(rectB, fill: blue)
            doc.layers[0].children = [a, b]
            var sel = Selection(nodes: [a.id, b.id])
            let title = DocumentCommands.perform(.pathfinder(op), document: &doc, selection: &sel)
            #expect(title == op.title)
            #expect(doc.layers[0].children.count == 1 && sel.nodes == [doc.layers[0].children[0].id])
            return doc.layers[0].children[0]
        }

        // Unite: frontmost appearance (blue), area 15,000, covers (25,50), (75,50), (125,50).
        let u = run(.unite)
        #expect(u.appearance.fills[0].paint == .solid(blue))
        #expect(abs(area(of: u.path!) - 15000) < 5)
        #expect(u.path!.contains(CGPoint(x: 25, y: 50)) && u.path!.contains(CGPoint(x: 125, y: 50)))

        // Minus Front: backmost appearance (red), area 5,000, covers (25,50) only.
        let mf = run(.minusFront)
        #expect(mf.appearance.fills[0].paint == .solid(red))
        #expect(abs(area(of: mf.path!) - 5000) < 5)
        #expect(mf.path!.contains(CGPoint(x: 25, y: 50)) && !mf.path!.contains(CGPoint(x: 75, y: 50)))

        // Minus Back: frontmost appearance (blue), area 5,000, covers (125,50) only.
        let mb = run(.minusBack)
        #expect(mb.appearance.fills[0].paint == .solid(blue))
        #expect(abs(area(of: mb.path!) - 5000) < 5)
        #expect(mb.path!.contains(CGPoint(x: 125, y: 50)) && !mb.path!.contains(CGPoint(x: 75, y: 50)))

        // Intersect: frontmost appearance (blue), area 5,000, covers (75,50) only.
        let inter = run(.intersect)
        #expect(inter.appearance.fills[0].paint == .solid(blue))
        #expect(abs(area(of: inter.path!) - 5000) < 5)
        #expect(inter.path!.contains(CGPoint(x: 75, y: 50)) && !inter.path!.contains(CGPoint(x: 25, y: 50)))

        // Exclude: frontmost appearance (blue), area 10,000, covers (25,50) & (125,50), NOT (75,50).
        let ex = run(.exclude)
        #expect(ex.appearance.fills[0].paint == .solid(blue))
        #expect(abs(area(of: ex.path!) - 10000) < 5)
        #expect(ex.path!.contains(CGPoint(x: 25, y: 50)) && ex.path!.contains(CGPoint(x: 125, y: 50)))
        #expect(!ex.path!.contains(CGPoint(x: 75, y: 50)))

        // Disjoint intersect is disabled and leaves document untouched.
        var disjointDoc = Document(size: CGSize(width: 400, height: 400))
        let d1 = box(CGRect(x: 0, y: 0, width: 20, height: 20), fill: red)
        let d2 = box(CGRect(x: 100, y: 0, width: 20, height: 20), fill: blue)
        disjointDoc.layers[0].children = [d1, d2]
        var dSel = Selection(nodes: [d1.id, d2.id])
        #expect(!DocumentCommands.availability(of: .pathfinder(.intersect), document: disjointDoc, selection: dSel).enabled)
        let snap = disjointDoc
        #expect(DocumentCommands.perform(.pathfinder(.intersect), document: &disjointDoc, selection: &dSel) == nil)
        #expect(disjointDoc == snap && dSel.nodes == [d1.id, d2.id])
    }

    @Test func pathfinderDivideTrimMergeCropOutlineAndGroupTextParticipants() {
        let red = RGBAColor(hex: 0xE5342B)
        let blue = RGBAColor(hex: 0x2F63C7)
        let green = RGBAColor(hex: 0x2FA84F)

        // 1. Divide: 2 overlapping squares -> 3 faces covering exact union (area 15,000), grouped, frontmost appearance on overlap.
        do {
            var doc = Document(size: CGSize(width: 400, height: 400))
            let a = box(CGRect(x: 0, y: 0, width: 100, height: 100), fill: red)
            let b = box(CGRect(x: 50, y: 0, width: 100, height: 100), fill: blue)
            doc.layers[0].children = [a, b]
            var sel = Selection(nodes: [a.id, b.id])
            #expect(DocumentCommands.perform(.pathfinder(.divide), document: &doc, selection: &sel) == "Divide")
            let group = doc.layers[0].children[0]
            #expect(group.isGroup && group.children.count == 3)
            let totalArea = group.children.reduce(0.0) { $0 + area(of: $1.path!) }
            #expect(abs(totalArea - 15000) < 5)
            // Overlap face at (75, 50) gets blue (frontmost).
            let overlapFace = group.children.first { $0.path!.contains(CGPoint(x: 75, y: 50)) }
            #expect(overlapFace?.appearance.fills[0].paint == .solid(blue))
            let leftFace = group.children.first { $0.path!.contains(CGPoint(x: 25, y: 50)) }
            #expect(leftFace?.appearance.fills[0].paint == .solid(red))
        }

        // 2. Trim: removes hidden part of back square, strips strokes, does NOT merge same-fill squares!
        do {
            var doc = Document(size: CGSize(width: 400, height: 400))
            let a = box(CGRect(x: 0, y: 0, width: 100, height: 100), fill: red, stroke: .black, width: 3)
            let b = box(CGRect(x: 50, y: 0, width: 100, height: 100), fill: red, stroke: .black, width: 3)
            doc.layers[0].children = [a, b]
            var sel = Selection(nodes: [a.id, b.id])
            #expect(DocumentCommands.perform(.pathfinder(.trim), document: &doc, selection: &sel) == "Trim")
            let group = doc.layers[0].children[0]
            #expect(group.isGroup && group.children.count == 2)
            #expect(group.children.allSatisfy { $0.appearance.strokes.isEmpty })
            #expect(abs(area(of: group.children[0].path!) - 5000) < 5)  // trimmed back
            #expect(abs(area(of: group.children[1].path!) - 10000) < 5) // intact front
        }

        // 3. Merge: trims, then unites adjacent same-fill faces while keeping disjoint same-fill and different-fill separate!
        do {
            var doc = Document(size: CGSize(width: 400, height: 400))
            let a = box(CGRect(x: 0, y: 0, width: 100, height: 100), fill: red)
            let b = box(CGRect(x: 50, y: 0, width: 100, height: 100), fill: red)      // adjacent to a, same fill -> merges with a!
            let c = box(CGRect(x: 250, y: 0, width: 50, height: 100), fill: red)     // disjoint same fill -> stays separate!
            let d = box(CGRect(x: 120, y: 0, width: 50, height: 100), fill: blue)    // different fill -> stays separate!
            doc.layers[0].children = [a, b, c, d]
            var sel = Selection(nodes: [a.id, b.id, c.id, d.id])
            #expect(DocumentCommands.perform(.pathfinder(.merge), document: &doc, selection: &sel) == "Merge")
            let group = doc.layers[0].children[0]
            #expect(group.isGroup && group.children.count == 3) // (a+b trimmed by d), c, d
            #expect(group.children.allSatisfy { $0.appearance.strokes.isEmpty })
            let mergedRed = group.children.first { $0.path!.contains(CGPoint(x: 25, y: 50)) }!
            #expect(mergedRed.path!.contains(CGPoint(x: 100, y: 50))) // a and b unified!
            #expect(!mergedRed.path!.contains(CGPoint(x: 275, y: 50))) // disjoint c not merged!
        }

        // 4. Crop: frontmost crops the rest and strips strokes.
        do {
            var doc = Document(size: CGSize(width: 400, height: 400))
            let back = box(CGRect(x: 0, y: 0, width: 100, height: 100), fill: red, stroke: .black, width: 2)
            let cropper = box(CGRect(x: 50, y: 50, width: 100, height: 100), fill: green, stroke: .black, width: 2)
            doc.layers[0].children = [back, cropper]
            var sel = Selection(nodes: [back.id, cropper.id])
            #expect(DocumentCommands.perform(.pathfinder(.crop), document: &doc, selection: &sel) == "Crop")
            let group = doc.layers[0].children[0]
            #expect(group.isGroup && group.children.count == 1)
            let piece = group.children[0]
            #expect(piece.appearance.strokes.isEmpty && piece.appearance.fills[0].paint == .solid(red))
            #expect(abs(area(of: piece.path!) - 2500) < 5)
            #expect(piece.path!.contains(CGPoint(x: 75, y: 75)) && !piece.path!.contains(CGPoint(x: 25, y: 25)))
        }

        // 5. Outline: the edges between crossings become open stroked paths with no fill: each square's outer
        // three sides, its inner side, and the two shared stretches of top and bottom once each.
        do {
            var doc = Document(size: CGSize(width: 400, height: 400))
            let a = box(CGRect(x: 0, y: 0, width: 100, height: 100), fill: red)
            let b = box(CGRect(x: 50, y: 0, width: 100, height: 100), fill: blue)
            doc.layers[0].children = [a, b]
            var sel = Selection(nodes: [a.id, b.id])
            #expect(DocumentCommands.perform(.pathfinder(.outline), document: &doc, selection: &sel) == "Outline")
            let group = doc.layers[0].children[0]
            #expect(group.isGroup && group.children.count == 6)
            #expect(group.children.allSatisfy { child in
                child.appearance.fills.isEmpty
                    && child.appearance.strokes.count == 1
                    && child.path?.subpaths.allSatisfy { !$0.isClosed } == true
            })
        }

        // 6. Group containing live shape + text participates in Pathfinder Unite.
        do {
            var doc = Document(size: CGSize(width: 400, height: 400))
            let live = Node.shape(.rectangle(frame: CGRect(x: 0, y: 0, width: 80, height: 40), cornerRadii: [0], rotation: 0))
            let txt = Node(content: .text(TextContent("Hi", style: CharacterStyle(fontName: "Helvetica", size: 36), at: CGPoint(x: 10, y: 30))), appearance: .standard)
            let grp = Node.group([live, txt])
            doc.layers[0].children = [grp]
            var sel = Selection(nodes: [grp.id])
            #expect(DocumentCommands.perform(.pathfinder(.unite), document: &doc, selection: &sel) == "Unite")
            #expect(doc.layers[0].children.count == 1)
            #expect(doc.layers[0].children[0].pathContent != nil)
            #expect(doc.layers[0].children[0].pathContent?.liveShape == nil)
        }
    }

    @Test func createOutlinesAndExpandHandleTextStrokesLiveShapesAndLeaveClipGroupsAlone() {
        var doc = Document(size: CGSize(width: 400, height: 400))
        let red = RGBAColor(hex: 0xE5342B)
        let blue = RGBAColor(hex: 0x2F63C7)

        // Multi-run text with per-run fill override.
        let textContent = TextContent(
            runs: [
                TextRun("AB", style: CharacterStyle(fontName: "Helvetica", size: 40, fill: .solid(red))),
                TextRun("CD", style: CharacterStyle(fontName: "Helvetica", size: 40, fill: .solid(blue))),
            ],
            transform: CGAffineTransform(translationX: 20, y: 60)
        )
        let textNode = Node(content: .text(textContent), appearance: .standard)
        let expectedBounds = TextLayout.cached(for: textContent).outlines.bounds
        doc.layers[0].children = [textNode]

        var sel = Selection(nodes: [textNode.id])
        #expect(DocumentCommands.perform(.createOutlines, document: &doc, selection: &sel) == "Create Outlines")
        let outlinedGroup = doc.node(sel.nodes[0])!
        #expect(outlinedGroup.isGroup && outlinedGroup.children.count == 2)
        #expect(outlinedGroup.children[0].appearance.fills[0].paint == .solid(red))
        #expect(outlinedGroup.children[1].appearance.fills[0].paint == .solid(blue))
        #expect(abs(outlinedGroup.geometryBounds.width - expectedBounds.width) < 0.5)
        #expect(!DocumentCommands.availability(of: .createOutlines, document: doc, selection: sel).enabled)

        // Expand: live shape -> plain path, stroked path -> outlined group, text -> outlines, clip group -> left alone!
        let liveOnly = Node.shape(
            .rectangle(frame: CGRect(x: 0, y: 0, width: 40, height: 40), cornerRadii: [4], rotation: 0),
            appearance: Appearance(fill: .solid(red), stroke: nil)
        )
        let stroked = box(CGRect(x: 60, y: 0, width: 40, height: 40), fill: blue, stroke: red, width: 6)
        let txt2 = Node(content: .text(TextContent("V", style: CharacterStyle(fontName: "Helvetica", size: 36), at: CGPoint(x: 120, y: 40))), appearance: Appearance(fill: .solid(.black), stroke: nil))
        let clipChild = box(CGRect(x: 0, y: 100, width: 60, height: 60), fill: blue, stroke: red, width: 4)
        let clipShape = Node.shape(.ellipse(frame: CGRect(x: 10, y: 110, width: 40, height: 40), rotation: 0))
        let clipGroup = Node.group([clipChild, clipShape], isClipGroup: true)
        doc.layers[0].children = [liveOnly, stroked, txt2, clipGroup]

        // Clip group alone cannot be expanded.
        var clipSel = Selection(nodes: [clipGroup.id])
        #expect(!DocumentCommands.availability(of: .expand, document: doc, selection: clipSel).enabled)
        let clipSnap = doc.node(clipGroup.id)!
        #expect(DocumentCommands.perform(.expand, document: &doc, selection: &clipSel) == nil)
        #expect(doc.node(clipGroup.id) == clipSnap)

        // Expand all four: first three expand, clip group stays completely untouched!
        sel.set([liveOnly.id, stroked.id, txt2.id, clipGroup.id])
        #expect(DocumentCommands.perform(.expand, document: &doc, selection: &sel) == "Expand")
        #expect(doc.layers[0].children[0].pathContent?.liveShape == nil)
        #expect(doc.layers[0].children[1].isGroup && doc.layers[0].children[1].children.count == 2)
        #expect(doc.layers[0].children[2].isGroup && doc.layers[0].children[2].children[0].pathContent != nil)
        #expect(doc.layers[0].children[3] == clipSnap) // clip group untouched!

        // Running expand again on already-expanded objects is disabled.
        #expect(!DocumentCommands.availability(of: .expand, document: doc, selection: sel).enabled)
    }

    @Test func everyEditCommandReportsReasonAndLeavesEmptyDocumentUntouched() {
        let allCommands: [EditCommand] = [
            .delete, .duplicate,
            .selectAll, .deselect, .selectInverse, .selectSameFill, .selectSameStroke, .selectSameAppearance,
            .bringToFront, .bringForward, .sendBackward, .sendToBack,
            .group, .ungroup,
            .lock, .unlockAll, .hide, .showAll,
            .move(dx: 10, dy: 0, copy: false),
            .rotate(degrees: 45, pivot: nil, copy: false),
            .scale(x: 2, y: 2, pivot: nil, copy: false),
            .reflect(.horizontal, pivot: nil, copy: false),
            .shear(degrees: 15, axis: .horizontal, pivot: nil, copy: false),
            .transformAgain,
            .align(.left, to: .selection),
            .distribute(.spacingHorizontal, to: .selection),
            .join, .average, .reversePath, .closePath, .outlineStroke,
            .offsetPath(distance: 5, join: .miter, miterLimit: 4),
            .simplify(tolerance: 1),
            .addAnchorPoints, .cleanUp,
            .makeCompoundPath, .releaseCompoundPath,
            .makeClippingMask, .releaseClippingMask,
            .expand, .createOutlines,
            .convertAnchorsToCorner, .convertAnchorsToSmooth, .deleteSelectedAnchors, .cutPathAtSelectedAnchors,
        ] + PathfinderOperation.allCases.map { EditCommand.pathfinder($0) }

        var doc = Document(size: CGSize(width: 400, height: 400))
        let snap = doc
        var sel = Selection()

        for cmd in allCommands {
            let avail = DocumentCommands.availability(of: cmd, document: doc, selection: sel)
            #expect(!avail.enabled, "Expected \(cmd) to be disabled on empty document")
            #expect(avail.reason != nil && !avail.reason!.isEmpty, "Expected non-empty reason for \(cmd)")
            #expect(avail.reason != "Not available yet.", "Found placeholder reason for \(cmd)")
            #expect(DocumentCommands.perform(cmd, document: &doc, selection: &sel) == nil)
            #expect(doc == snap && sel.isEmpty)
        }
    }
}
