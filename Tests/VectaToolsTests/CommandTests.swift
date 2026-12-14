import Testing
import VectaCore
@testable import VectaTools

@Suite struct CommandTests {
    func sample() -> (Document, [NodeID]) {
        var doc = Document(size: CGSize(width: 400, height: 400))
        let nodes = (0..<3).map { i in Node.path(.rect(CGRect(x: Double(i) * 50, y: 0, width: 40, height: 40))) }
        doc.layers[0].children = nodes
        return (doc, nodes.map(\.id))
    }

    @Test func groupTakesFrontmostPositionAndUngroupRestoresOrder() {
        var (doc, ids) = sample()
        var selection = Selection(nodes: [ids[0], ids[2]])
        #expect(DocumentCommands.perform(.group, document: &doc, selection: &selection) == "Group")
        #expect(doc.layers[0].children.count == 2)
        let group = doc.layers[0].children[1]
        #expect(group.children.map(\.id) == [ids[0], ids[2]])
        #expect(selection.nodes == [group.id])
        #expect(DocumentCommands.perform(.ungroup, document: &doc, selection: &selection) == "Ungroup")
        #expect(doc.layers[0].children.map(\.id) == [ids[1], ids[0], ids[2]])
    }

    @Test func arrangeAndDuplicateAndDelete() {
        var (doc, ids) = sample()
        var selection = Selection(nodes: [ids[0]])
        DocumentCommands.perform(.bringToFront, document: &doc, selection: &selection)
        #expect(doc.layers[0].children.map(\.id) == [ids[1], ids[2], ids[0]])
        DocumentCommands.perform(.duplicate, document: &doc, selection: &selection)
        #expect(doc.layers[0].children.count == 4 && selection.count == 1 && selection.nodes[0] != ids[0])
        DocumentCommands.perform(.delete, document: &doc, selection: &selection)
        #expect(doc.layers[0].children.count == 3 && selection.isEmpty)
        #expect(!DocumentCommands.availability(of: .delete, document: doc, selection: selection).enabled)
    }

    @MainActor @Test func mockContextCommitsAndReverts() {
        let (doc, ids) = sample()
        let context = MockToolContext(document: doc)
        context.document.updateNode(ids[0]) { $0.apply(CGAffineTransform(translationX: 10, y: 0)) }
        context.revert()
        #expect(context.document.node(ids[0])?.geometryBounds.minX == 0)
        context.document.updateNode(ids[0]) { $0.apply(CGAffineTransform(translationX: 10, y: 0)) }
        context.commit("Move")
        context.undo()
        #expect(context.document.node(ids[0])?.geometryBounds.minX == 0)
    }
}

@Suite struct ToolOptionsCodingTests {
    @Test func olderSavedOptionsKeepTheirValuesAndGainDefaults() throws {
        let old = Data(#"{"polygonSides":9,"snapToGrid":true}"#.utf8)
        let options = try JSONDecoder().decode(ToolOptions.self, from: old)
        #expect(options.polygonSides == 9 && options.snapToGrid)
        #expect(options.starPoints == 5 && options.shapeBuilderGapLength == 3)
        #expect(try JSONDecoder().decode(ToolOptions.self, from: JSONEncoder().encode(options)) == options)
    }
}
