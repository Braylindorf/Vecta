import Testing
@testable import VectaCore

@Suite struct DocumentTests {
    func sample() -> (Document, NodeID, NodeID, NodeID) {
        var doc = Document(size: CGSize(width: 800, height: 600))
        let a = Node.shape(.rectangle(frame: CGRect(x: 10, y: 10, width: 100, height: 50), cornerRadii: [0], rotation: 0))
        let b = Node.path(.ellipse(in: CGRect(x: 200, y: 200, width: 40, height: 40)))
        let group = Node.group([b])
        doc.layers[0].children = [a, group]
        return (doc, a.id, b.id, group.id)
    }

    @Test func lookupFindsNestedNodesAndTracksStructure() {
        var (doc, a, b, group) = sample()
        #expect(doc.location(of: b) == NodeLocation(layer: 0, indices: [1, 0]))
        #expect(doc.parentGroup(of: b)?.id == group)
        #expect(doc.nodeCount == 3)
        doc.removeNodes([a])
        #expect(doc.location(of: b) == NodeLocation(layer: 0, indices: [0, 0]))
        #expect(doc.node(a) == nil)
    }

    @Test func updateNodeIsCopyOnWriteAndBumpsRevisions() {
        var (doc, _, b, group) = sample()
        let snapshot = doc
        let before = doc.node(group)!.revision
        doc.updateNode(b) { $0.apply(CGAffineTransform(translationX: 5, y: 0)) }
        #expect(doc.node(b)!.geometryBounds.minX == 205)
        #expect(snapshot.node(b)!.geometryBounds.minX == 200)
        #expect(doc.node(group)!.revision != before)
        #expect(snapshot.node(group)!.revision == before)
        #expect(doc != snapshot)
    }

    @Test func insertAboveAndTopLevelFiltering() {
        var (doc, a, b, group) = sample()
        let c = Node.path(.line(from: .zero, to: CGPoint(x: 1, y: 1)))
        let inserted = doc.insert([c], at: .above(a))
        #expect(inserted)
        #expect(doc.location(of: c.id)?.indices == [1])
        #expect(doc.topLevel([b, group, a]) == [a, group])
        #expect(doc.sortedByPaintOrder([group, a, c.id]) == [a, c.id, group])
    }

    @Test func hitTestResolvesToOutermostGroupUnlessDeep() {
        let (doc, a, b, group) = sample()
        let inEllipse = CGPoint(x: 220, y: 220)
        #expect(doc.hitTest(inEllipse, options: HitOptions(tolerance: 2)) == group)
        #expect(doc.hitTest(inEllipse, options: HitOptions(tolerance: 2, deep: true)) == b)
        #expect(doc.hitTest(CGPoint(x: 50, y: 30), options: HitOptions(tolerance: 2)) == a)
        #expect(doc.hitTest(CGPoint(x: 500, y: 500), options: HitOptions(tolerance: 2)) == nil)
    }

    @Test func liveShapeSurvivesTranslationAndDropsOnShear() {
        var node = Node.shape(.ellipse(frame: CGRect(x: 0, y: 0, width: 10, height: 20), rotation: 0))
        node.apply(CGAffineTransform(translationX: 3, y: 4))
        #expect(node.pathContent?.liveShape == .ellipse(frame: CGRect(x: 3, y: 4, width: 10, height: 20), rotation: 0))
        node.apply(CGAffineTransform(a: 1, b: 0, c: 0.5, d: 1, tx: 0, ty: 0))
        #expect(node.pathContent?.liveShape == nil)
    }

    @Test func historyUndoRedoRestoresSnapshots() {
        var (doc, a, _, _) = sample()
        var history = History(initial: doc)
        doc.removeNodes([a])
        history.record("Delete", doc, selection: .empty)
        #expect(history.undoName == "Delete")
        #expect(history.undo()?.document.node(a) != nil)
        #expect(history.redo()?.document.node(a) == nil)
    }

    @Test func nodeCodableRoundTrip() throws {
        let (doc, _, _, _) = sample()
        let data = try JSONEncoder().encode(doc.layers)
        let back = try JSONDecoder().decode([Layer].self, from: data)
        #expect(back.count == 1 && back[0].children.count == 2)
        #expect(back[0].children[0].pathContent == doc.layers[0].children[0].pathContent)
        #expect(back[0].children[0].appearance == Appearance.standard)
    }

    @Test func textLayoutProducesOutlinesAndCarets() {
        let text = TextContent("Vecta", style: CharacterStyle(fontName: "Helvetica", size: 48), at: CGPoint(x: 100, y: 100))
        let layout = TextLayout.cached(for: text)
        #expect(layout.lines.count == 1)
        #expect(!layout.outlines.isEmpty)
        #expect(layout.bounds.minX >= 99 && layout.bounds.width > 60)
        #expect(layout.characterIndex(at: CGPoint(x: 1000, y: 100)) == 5)
        #expect(layout.caret(at: 0).bottom.x == 100)
    }
}

@Suite struct VisualBoundsTests {
    @Test func strokedRectangleIsPaddedByHalfItsStrokeNotTheMiterLimit() {
        let node = Node.path(.rect(CGRect(x: 10, y: 10, width: 50, height: 40)),
                             appearance: Appearance(fill: .solid(.white), stroke: Stroke(.solid(.black), width: 1)))
        let b = node.visualBounds
        #expect(abs(b.minX - 9.5) < 1e-6 && abs(b.width - 51) < 1e-6 && abs(b.height - 41) < 1e-6)
        let inside = Node.path(.rect(CGRect(x: 0, y: 0, width: 20, height: 20)),
                               appearance: Appearance(fill: nil, stroke: Stroke(.solid(.black), width: 4, alignment: .inside)))
        #expect(inside.visualBounds == CGRect(x: 0, y: 0, width: 20, height: 20))
    }
}
