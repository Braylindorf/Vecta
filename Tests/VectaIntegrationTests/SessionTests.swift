import Testing
import VectaCore
import VectaTools
@testable import VectaUI

@MainActor @Suite struct SessionTests {
    @Test func commandsRecordOneUndoStepEach() {
        var doc = Document(size: CGSize(width: 400, height: 300))
        let a = Node.path(.rect(CGRect(x: 0, y: 0, width: 50, height: 50)))
        let b = Node.path(.rect(CGRect(x: 100, y: 0, width: 50, height: 50)))
        doc.layers[0].children = [a, b]
        let session = EditorSession(document: doc)
        #expect(!session.canUndo && !session.isDirty)
        session.selection.set([a.id, b.id])
        #expect(session.selectionSummary.count == 2)
        #expect(session.run(.group))
        #expect(session.canUndo && session.undoName == "Group" && session.isDirty)
        #expect(session.document.layers[0].children.count == 1)
        session.undo()
        #expect(session.document.layers[0].children.count == 2)
        #expect(session.selection.nodes == [a.id, b.id])
        session.redo()
        #expect(session.document.layers[0].children.count == 1)
        session.markSaved(url: nil)
        #expect(!session.isDirty)
    }

    @Test func updateSelectionEditsAppearanceAsOneStep() {
        var doc = Document(size: CGSize(width: 400, height: 300))
        let a = Node.path(.rect(CGRect(x: 0, y: 0, width: 50, height: 50)))
        doc.layers[0].children = [a]
        let session = EditorSession(document: doc)
        session.selection.set([a.id])
        session.updateSelection("Set Fill") { $0.appearance.fill = Fill(.solid(.black)) }
        #expect(session.document.node(a.id)?.appearance.fill?.paint == .solid(.black))
        #expect(session.selectionSummary.appearance?.fill?.paint == .solid(.black))
        session.undo()
        #expect(session.document.node(a.id)?.appearance.fill?.paint == .solid(.white))
    }
}
