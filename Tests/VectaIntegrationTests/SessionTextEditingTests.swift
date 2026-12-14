import AppKit
import Testing
import VectaCore
@testable import VectaUI

@MainActor @Suite struct SessionTextEditingTests {
    private func setup(_ string: String = "Hello") -> (EditorSession, NodeID, NSView) {
        var doc = Document(size: CGSize(width: 400, height: 300))
        let node = Node(content: .text(TextContent(string, style: CharacterStyle(size: 24), at: CGPoint(x: 40, y: 80))),
                        appearance: Appearance(fill: .solid(.black)))
        doc.layers[0].children = [node]
        let session = ShellTestSupport.session(doc)
        let host = NSView(frame: CGRect(origin: .zero, size: session.viewSize))
        return (session, node.id, host)
    }

    private func editor(_ session: EditorSession, _ id: NodeID, _ host: NSView, caret: Int?) -> InlineTextEditor {
        InlineTextEditor(session: session, nodeID: id, caret: caret, host: host) { _ in }
    }

    @Test func cutOnlyDeletesTextAfterCopySucceeds() {
        let (session, id, host) = setup()
        let e = editor(session, id, host, caret: 0)
        e.setSelection(anchor: 1, head: 4)
        e.cutSelection { value in
            #expect(value == "ell")
            return false
        }
        #expect(e.string == "Hello" && e.selection == NSRange(location: 1, length: 3))
        #expect(!session.canUndo && session.message?.contains("copied") == true)
        let pb = ShellTestSupport.pasteboard()
        defer { pb.releaseGlobally() }
        e.cutSelection { pb.setString($0, forType: .string) }
        #expect(pb.string(forType: .string) == "ell")
        #expect(e.string == "Ho")
        e.end()
        session.undo()
        #expect(session.document.node(id)?.text?.string == "Hello")
    }

    @Test func typingCommitsAsOneTypeStep() {
        let (session, id, host) = setup()
        let e = editor(session, id, host, caret: 5)
        #expect(session.activeTextEditor === e)
        e.insert(",")
        e.insert(" world")
        e.deleteBackward()
        #expect(session.document.node(id)?.text?.string == "Hello, worl")
        #expect(!session.canUndo, "typing edits the live document without history")
        e.commitEditing()
        #expect(session.activeTextEditor == nil)
        #expect(session.undoName == "Type")
        #expect(session.selection.nodes == [id])
        session.undo()
        #expect(session.document.node(id)?.text?.string == "Hello")
        #expect(!session.canUndo)
    }

    @Test func endingWithoutChangesRecordsNothing() {
        let (session, id, host) = setup()
        let e = editor(session, id, host, caret: nil)
        #expect(e.selection == NSRange(location: 0, length: 5), "nil selects everything")
        e.end()
        #expect(!session.canUndo)
    }

    @Test func emptiedTextRemovesTheObject() {
        let (session, id, host) = setup()
        let e = editor(session, id, host, caret: nil)
        e.deleteBackward()
        e.end()
        #expect(session.document.node(id) == nil)
        #expect(session.undoName == "Type")
        session.undo()
        #expect(session.document.node(id)?.text?.string == "Hello")
    }

    @Test func styleChangesApplyToTheSelectedRangeOnly() throws {
        let (session, id, host) = setup("Hello world")
        let e = editor(session, id, host, caret: 0)
        e.setSelection(anchor: 6, head: 11)
        e.applyCharacterStyle { $0.size = 40 }
        let runs = try #require(session.document.node(id)?.text?.runs)
        #expect(runs.map(\.text) == ["Hello ", "world"])
        #expect(runs.map(\.style.size) == [24, 40])
        #expect(e.selectionStyle.size == 40)
        // With an empty selection the change becomes the typing style.
        e.setSelection(anchor: 0, head: 0)
        e.applyCharacterStyle { $0.size = 10 }
        e.insert("X")
        #expect(session.document.node(id)?.text?.runs.first?.text == "X")
        #expect(session.document.node(id)?.text?.runs.first?.style.size == 10)
        e.applyParagraphStyle { $0.alignment = .right }
        #expect(session.document.node(id)?.text?.paragraph.alignment == .right)
        e.end()
        #expect(session.undoName == "Type")
    }

    @Test func caretMovementAndWordSelection() {
        let (session, id, host) = setup("one two\nthree")
        let e = editor(session, id, host, caret: 0)
        e.move(.wordRight, extend: false)
        #expect(e.selection.location == 3)
        e.move(.right, extend: true)
        #expect(e.selection == NSRange(location: 3, length: 1))
        e.move(.lineEnd, extend: false)
        #expect(e.selection.location == 7)
        e.move(.down, extend: false)
        #expect(e.selection.location > 8, "moves to the next line")
        e.move(.documentEnd, extend: false)
        #expect(e.selection.location == 13)
        #expect(e.wordRange(at: 5) == NSRange(location: 4, length: 3))
        e.select(e.wordRange(at: 9))
        e.insert("3")
        #expect(session.document.node(id)?.text?.string == "one two\n3")
        e.undo()
        #expect(session.document.node(id)?.text?.string == "one two\nthree")
        e.redo()
        #expect(session.document.node(id)?.text?.string == "one two\n3")
        e.end()
    }

    @Test func runEditingKeepsRunsTidy() {
        let a = CharacterStyle(size: 12), b = CharacterStyle(size: 20)
        let runs = [TextRun("Hello ", style: a), TextRun("big", style: b), TextRun(" world", style: a)]
        // Replace across a run boundary.
        let replaced = TextRunEditing.replace(runs, range: NSRange(location: 4, length: 4), with: "!", style: a)
        #expect(TextRunEditing.string(replaced) == "Hell!g world")
        #expect(replaced.map(\.style.size) == [12, 20, 12])
        // Applying a's style to b's run merges everything into one run.
        let merged = TextRunEditing.applyStyle(runs, range: NSRange(location: 6, length: 3)) { $0.size = 12 }
        #expect(merged.count == 1 && merged[0].text == "Hello big world")
        // Deleting everything keeps one empty run with the style.
        let empty = TextRunEditing.replace(runs, range: NSRange(location: 0, length: 15), with: "", style: b)
        #expect(empty.count == 1 && empty[0].text.isEmpty)
        // Typing style comes from the character before the caret.
        #expect(TextRunEditing.style(before: 7, in: runs).size == 20)
        #expect(TextRunEditing.style(before: 0, in: runs).size == 12)
        #expect(TextRunEditing.style(at: 6, in: runs).size == 20)
        // Emoji are not split.
        let emoji = [TextRun("a👍b", style: a)]
        let split = TextRunEditing.split(emoji, at: 1)
        #expect(split.map(\.text) == ["a", "👍b"])
    }

    @Test func imeCompositionReplacesTheMarkedRange() {
        let (session, id, host) = setup("ab")
        let e = editor(session, id, host, caret: 2)
        e.view.setMarkedText("k", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(e.markedRange == NSRange(location: 2, length: 1))
        e.view.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        e.view.insertText("カ", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(e.markedRange == nil)
        #expect(session.document.node(id)?.text?.string == "abカ")
        e.end()
        #expect(session.undoName == "Type")
    }
}
