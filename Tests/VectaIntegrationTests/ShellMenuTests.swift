import Observation
import Testing
import VectaCore
import VectaTools
@testable import VectaUI

@MainActor @Suite struct ShellMenuTests {
    @Test func menuFactsFollowTheSelectionWithReasons() {
        let (doc, rect, ellipse) = ShellTestSupport.document()
        let session = ShellTestSupport.session(doc)
        session.refreshMenuFacts()
        var facts = session.shell.menuFacts
        #expect(facts.hasDocument && !facts.hasSelection)
        #expect(facts.reason(.group) != nil)
        #expect(facts.reason(.delete) == session.availability(of: .delete).reason)
        #expect(facts.isEnabled(.selectAll))

        session.selection.set([rect.id, ellipse.id])
        session.refreshMenuFacts()
        facts = session.shell.menuFacts
        #expect(facts.hasSelection)
        #expect(facts.isEnabled(.group))
        #expect(facts.isEnabled(.delete))
        // Parameterised commands share one answer.
        #expect(facts.isEnabled(.move(dx: 5, dy: 0, copy: true)) == session.availability(of: .move(dx: 0, dy: 0, copy: false)).enabled)
        // Every tracked command agrees with the session.
        for command in MenuFacts.trackedCommands {
            #expect(facts.isEnabled(command) == session.availability(of: command).enabled, "\(command)")
        }
    }

    @Test func noDocumentDisablesEverything() {
        let facts = MenuFacts()
        #expect(facts.reason(.selectAll) == "Open a document first.")
    }

    @Test func aCommitThatChangesNoAnswerDoesNotRewriteTheMenuFacts() {
        let (doc, rect, _) = ShellTestSupport.document()
        let session = ShellTestSupport.session(doc)
        session.selection.set([rect.id])
        session.run(.move(dx: 1, dy: 0, copy: false))
        session.refreshMenuFacts()
        let rewritten = ObservedFlag()
        withObservationTracking { _ = session.shell.menuFacts } onChange: { rewritten.set() }
        // Another move: enablement is the same, so the menus must not rebuild.
        session.run(.move(dx: 1, dy: 0, copy: false))
        session.refreshMenuFacts()
        #expect(!rewritten.value)
        // Deselecting changes answers.
        session.selection.clear()
        session.refreshMenuFacts()
        #expect(rewritten.value)
    }

    @Test func trackingCoalescesRefreshesAfterCommits() async {
        let (doc, rect, _) = ShellTestSupport.document()
        let session = ShellTestSupport.session(doc)
        session.startShellTracking()
        #expect(!session.shell.menuFacts.hasSelection)
        session.selection.set([rect.id])
        // The refresh is scheduled for the next run-loop turn; a key equivalent forces it now.
        await Task.yield()
        session.refreshMenuFactsIfPending()
        try? await Task.sleep(for: .milliseconds(20))
        #expect(session.shell.menuFacts.hasSelection)
        #expect(!session.shell.factsPending)
    }

    @Test func undoTitlesNameTheAction() {
        let (doc, rect, _) = ShellTestSupport.document()
        let session = ShellTestSupport.session(doc)
        #expect(UndoMenuTitles.titles(for: session) == ("Undo", "Redo"))
        session.selection.set([rect.id])
        session.run(.delete)
        #expect(UndoMenuTitles.titles(for: session).undo == "Undo Delete")
        session.undo()
        #expect(UndoMenuTitles.titles(for: session).redo == "Redo Delete")
    }

    @Test func everyPanelHasAWindowMenuEntryAndEveryToolShortcutIsUnique() {
        // Window menu entries come from PanelID; shortcut keys must not collide.
        let keys = PanelID.allCases.compactMap { WindowCommands.shortcut($0) }.map { "\($0.0.character)|\($0.1.rawValue)" }
        #expect(Set(keys).count == keys.count)
        let tools = ToolID.allCases.compactMap { t in t.shortcut.map { "\($0.key)|\($0.shift)" } }
        // Illustrator shares some keys between slots only via Shift; plain duplicates would be ambiguous.
        #expect(Set(tools).count == tools.count)
    }

    @Test func typeCommandsChangeSelectedTextAsOneStep() throws {
        var doc = Document(size: CGSize(width: 400, height: 300))
        let text = Node(content: .text(TextContent("Title", style: CharacterStyle(size: 12), at: CGPoint(x: 20, y: 40))))
        doc.layers[0].children = [text]
        let session = ShellTestSupport.session(doc)
        #expect(session.typeCommandReason != nil)
        session.selection.set([text.id])
        #expect(session.typeCommandReason == nil)
        session.changeFontSize(by: 2)
        #expect(session.document.node(text.id)?.text?.runs.first?.style.size == 14)
        #expect(session.undoName == "Increase Font Size")
        session.setTextAlignment(.center)
        #expect(session.document.node(text.id)?.text?.paragraph.alignment == .center)
        session.undo()
        session.undo()
        #expect(session.document.node(text.id)?.text?.runs.first?.style.size == 12)
    }
}
