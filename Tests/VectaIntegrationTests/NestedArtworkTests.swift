import AppKit
import Testing
import VectaCore
import VectaIO
@testable import VectaUI

@MainActor @Suite
struct NestedArtworkTests {
    @Test func saveAndReopenOnDocumentWorkers() async throws {
        ShellTestSupport.isolateRecents()
        let (doc, rect, _) = ShellTestSupport.document()
        let session = ShellTestSupport.session(doc)
        let dir = try ShellTestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("Nested.vecta")
        try DocumentIO.write(doc, to: url, format: .vecta)
        session.markSaved(url: url)
        session.selection.set([rect.id])
        for depth in 1...128 {
            try #require(session.run(.group))
            guard [99, 100, 128].contains(depth) else { continue }
            var saved: Bool?
            DocumentActions.save(session) { saved = $0 }
            await DocumentActions.waitForWrites()
            #expect(saved == true)
            #expect(!session.isDirty)
            let reopened = await DocumentActions.openNow(url, app: AppModel(), alerts: false)
            #expect(reopened?.document.ancestors(of: rect.id).count == depth)
        }
        let original = try Data(contentsOf: url)
        try #require(session.run(.group))
        #expect(throws: IOError.self) { try DocumentIO.write(session.document, to: url, format: .vecta) }
        #expect(try Data(contentsOf: url) == original)
        #expect(session.isDirty)
        #expect(!session.cutSelection(writing: { _ in Issue.record("Replaced the clipboard"); return true }))
        #expect(session.document.node(rect.id) != nil)
    }

    @Test func nativeCutAndPastePreservesEveryGroupAndFractionalPosition() throws {
        let (doc, rect, _) = ShellTestSupport.document()
        let session = ShellTestSupport.session(doc)
        session.selection.set([rect.id])
        try #require(session.run(.move(dx: 0.123456, dy: 0, copy: false)))
        let before = try #require(session.document.node(rect.id)?.geometryBounds)
        for _ in 0..<101 { try #require(session.run(.group)) }
        let board = ShellTestSupport.pasteboard()
        defer { board.releaseGlobally() }
        try #require(session.cutSelection(to: board))
        let pasted = try #require(session.paste(.inPlace, from: board).first)
        var node = try #require(session.document.node(pasted))
        for _ in 0..<101 { node = try #require(node.children.first) }
        #expect(node.geometryBounds == before)
    }
}
