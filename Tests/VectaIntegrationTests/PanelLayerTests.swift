import Testing
import VectaCore
@testable import VectaUI

@MainActor @Suite struct PanelLayerTests {
    @Test func liveGesturesLeaveLargeOutlineUntouchedUntilCommit() throws {
        let path = VectorPath.rect(CGRect(x: 0, y: 0, width: 10, height: 10))
        let children = (1...10_000).map { index in
            Node(id: NodeID(raw: UInt64(index)), content: .path(PathContent(path: path)))
        }
        let session = EditorSession(document: Document(artboards: [], layers: [Layer(name: "Artwork", children: children)]))
        let rows = LayerRows()
        let initial = rows.update(session)
        #expect(initial.rows.count == 10_001)
        let first = children[0].id
        let last = children[9_999].id
        let lastRow = try #require(rows.byID[last])
        let revision = lastRow.node?.revision
        session.selection.set([first])
        session.previewSelection { $0.opacity = 0.5 }
        #expect(rows.update(session).rows.isEmpty)
        #expect(rows.byID[first]?.node?.opacity == 1)
        session.commit("Opacity")
        #expect(rows.update(session).rows == [first])
        #expect(rows.byID[first]?.node?.opacity == 0.5)
        #expect(rows.byID[last] === lastRow)
        #expect(lastRow.node?.revision == revision)
    }

    @Test func reparentAndReorderKeepPaintOrderAndIdentity() throws {
        let a = Node.group([], name: "A")
        let b = Node.group([], name: "B")
        let c = Node.group([], name: "C")
        let group = Node.group([c], name: "Destination")
        let back = Layer(name: "Back", children: [a, b])
        let front = Layer(name: "Front", children: [group])
        let session = EditorSession(document: Document(artboards: [], layers: [back, front]))
        let rows = LayerRows()
        _ = rows.update(session)
        let row = try #require(rows.byID[b.id])
        #expect(session.movePanelRows([b.id], to: LayerDrop(parent: group.id, index: 1)))
        #expect(session.document.layer(back.id)?.children.map(\.id) == [a.id])
        #expect(session.document.node(group.id)?.children.map(\.id) == [b.id, c.id])
        let diff = rows.update(session)
        #expect(diff.structure == [back.id, group.id])
        #expect(rows.byID[b.id] === row)
        #expect(row.parent?.id == group.id)
        #expect(!session.canDropPanelRows([group.id], at: LayerDrop(parent: b.id, index: 0)))
        #expect(session.movePanelRows([b.id], to: LayerDrop(parent: group.id, index: 0)))
        #expect(session.document.node(group.id)?.children.map(\.id) == [c.id, b.id])
        #expect(session.movePanelRows([back.id], to: LayerDrop(parent: nil, index: 0)))
        #expect(session.document.layers.map(\.id) == [front.id, back.id])
        session.undo()
        #expect(session.document.layers.map(\.id) == [back.id, front.id])
    }

    @Test func locksAndVisibilityUpdateRowsAndPruneSelection() throws {
        let (session, id) = makePanelSession()
        let layer = try #require(session.document.layers.first)
        let rows = LayerRows()
        _ = rows.update(session)
        session.togglePanelRow(layer.id, lock: true)
        #expect(rows.update(session).rows == [layer.id])
        #expect(rows.byID[layer.id]?.state.locked == true)
        #expect(session.selection.isEmpty)
        session.togglePanelRow(layer.id, lock: true)
        #expect(session.document.isEditable(id))
        session.selection.set([id])
        session.togglePanelRow(id, lock: false)
        #expect(rows.update(session).rows == [layer.id, id])
        #expect(rows.byID[id]?.state.visible == false)
        #expect(session.selection.isEmpty)
        session.undo()
        #expect(session.document.node(id)?.isVisible == true)
        #expect(session.selection.nodes == [id])
    }
}
