import Testing
import VectaCore
@testable import VectaUI

@MainActor @Suite struct PanelEditingTests {
    @Test func appearanceEditsAreSeparateUndoSteps() throws {
        let (session, id) = makePanelSession()
        let initial = try #require(session.document.node(id)?.appearance)
        let gradient = Paint.panelGradient(in: session.selectionSummary.bounds)
        let effect = EffectSettings(kind: .outerGlow).effect
        session.setPanelPaint(gradient)
        session.setPanelPaint(.solid(.white), for: .stroke)
        session.editPanelStroke("Dash") { $0.dashes = [4, 3, 2, 1] }
        session.editPanelStroke("Arrowheads") { $0.startArrow = .circle; $0.endArrow = .triangle }
        session.editAppearance("Add Effect") { $0.effects.append(effect) }
        #expect(session.history.entries.count == 6)
        let updated = try #require(session.document.node(id)?.appearance)
        #expect(updated.fill?.paint == gradient)
        #expect(updated.stroke?.paint == .solid(.white))
        #expect(updated.stroke?.dashes == [4, 3, 2, 1])
        #expect(updated.stroke?.startArrow == .circle)
        #expect(updated.stroke?.endArrow == .triangle)
        #expect(updated.effects == [effect])
        for _ in 0..<5 { session.undo() }
        #expect(session.document.node(id)?.appearance == initial)
    }

    @Test func groupAcceptsEffectsAndSkipsObjectPaint() {
        let group = Node.group([])
        var document = Document(size: CGSize(width: 800, height: 600))
        document.layers[0].children = [group]
        let session = EditorSession(document: document)
        session.selection.set([group.id])
        #expect(session.panelPaintUnavailable != nil)
        session.setPanelPaint(.solid(.white))
        #expect(session.history.entries.count == 1)
        #expect(session.document.node(group.id)?.appearance.fills.isEmpty == true)
        let effect = EffectSettings(kind: .gaussianBlur).effect
        session.editAppearance("Add Effect") { $0.effects.append(effect) }
        #expect(session.document.node(group.id)?.appearance.effects == [effect])
        #expect(session.history.entries.count == 2)
    }

    @Test func opacityGestureCommitsOnceAndCancellationKeepsTheSelection() {
        let (session, id) = makePanelSession()
        let gesture = AppearanceGesture()
        gesture.begin(session)
        gesture.preview(session, change: { $0.opacity = 0.4 })
        gesture.preview(session, change: { $0.opacity = 0.8 })
        #expect(session.document.node(id)?.opacity == 0.8)
        #expect(session.history.entries.count == 1)
        gesture.cancel(session)
        #expect(session.selection.nodes == [id])
        #expect(session.document.node(id)?.opacity == 1)

        gesture.begin(session)
        gesture.preview(session, change: { $0.opacity = 0.4 })
        gesture.preview(session, change: { $0.opacity = 0.6 })
        gesture.finish(session, "Opacity")
        #expect(session.history.entries.count == 2)
        #expect(session.document.node(id)?.opacity == 0.6)
        session.undo()
        #expect(session.document.node(id)?.opacity == 1)
    }

    @Test func revertingToTheStartingValueDoesNotCreateAnUndoStep() {
        let (session, id) = makePanelSession()
        let original = session.document
        let gesture = AppearanceGesture()
        gesture.begin(session)
        gesture.preview(session, change: { $0.opacity = 0.5 })
        gesture.preview(session, change: { $0.opacity = 1 })
        gesture.finish(session, "Opacity")
        session.editSelectedNodes("Opacity") { $0.opacity = 1 }
        #expect(session.history.entries.count == 1)
        #expect(session.document == original)
        #expect(session.selection.nodes == [id])
    }

    @Test func defaultPaintAndGradientSwatches() throws {
        let (session, id) = makePanelSession()
        session.selection.clear()
        session.paintTarget = .stroke
        let gradient = Paint.panelGradient(in: nil)
        session.setPanelPaint(gradient)
        #expect(session.currentAppearance.stroke?.paint == gradient)
        #expect(session.history.entries.count == 1)
        let swatch = try #require(session.addPanelSwatch())
        session.renamePanelSwatch(swatch, to: "Ink")
        #expect(session.document.swatches.last?.name == "Ink")
        session.selection.set([id])
        session.applyPanelSwatch(swatch)
        let paint = try #require(session.document.node(id)?.appearance.stroke?.paint)
        #expect(paint == gradient.placed(in: session.selectionSummary.bounds))
        session.deletePanelSwatch(swatch)
        #expect(!session.document.swatches.contains { $0.id == swatch })
        session.undo()
        #expect(session.document.swatches.last?.paint == gradient)
    }

    @Test func characterEditsAllRunsOrTheActiveTextRange() throws {
        let text = Node(content: .text(TextContent(runs: [TextRun("First"), TextRun("Second", style: CharacterStyle(size: 30))])))
        var document = Document(size: CGSize(width: 800, height: 600))
        document.layers[0].children = [text]
        let session = EditorSession(document: document)
        session.selection.set([text.id])
        session.editPanelCharacter("Font Size") { $0.size = 18 }
        #expect(session.history.entries.count == 2)
        #expect(session.document.node(text.id)?.text?.runs.map(\.style.size) == [18, 18])
        #expect(session.currentCharacterStyle.size == 18)
        session.editPanelParagraph("Paragraph Alignment") { $0.alignment = .justified }
        #expect(session.document.node(text.id)?.text?.paragraph.alignment == .justified)

        let editor = PanelTestTextEditor(nodeID: text.id)
        session.activeTextEditor = editor
        session.editPanelCharacter("Tracking") { $0.tracking = 3 }
        session.editPanelParagraph("Leading") { $0.leading = 24 }
        #expect(session.history.entries.count == 3)
        #expect(editor.selectionStyle.tracking == 3)
        #expect(editor.paragraphStyle.leading == 24)
        #expect(session.currentCharacterStyle.tracking == 3)
        #expect(session.document.node(text.id)?.text?.runs.first?.style.tracking == 0)
    }

    @Test func scaleStrokesFollowsTheSavedSettingAndHistory() {
        var document = Document(size: CGSize(width: 800, height: 600))
        document.settings.scaleStrokes = true
        let session = EditorSession(document: document)
        #expect(session.options.scaleStrokes)
        session.editPanelSettings("Document Setup") { $0.scaleStrokes = false }
        #expect(!session.options.scaleStrokes)
        session.undo()
        #expect(session.options.scaleStrokes)
        session.redo()
        #expect(!session.options.scaleStrokes)
    }

    @Test func artboardsCanBeEditedReorderedAndDuplicated() throws {
        let (session, id) = makePanelSession()
        let first = try #require(session.document.artboards.first)
        session.deletePanelArtboard(first.id)
        #expect(session.history.entries.count == 1)
        let next = try #require(session.addPanelArtboard(size: CGSize(width: 300, height: 200)))
        #expect(session.document.artboards.last?.frame.width == 300)
        session.editPanelArtboard(next, "Rename Artboard") { $0.name = "Second" }
        let second = try #require(session.document.artboards.last)
        let copy = try #require(session.addPanelArtboard(copying: second))
        #expect(session.document.artboards.last?.name == "Second Copy")
        session.movePanelArtboard(copy, by: -1)
        #expect(session.document.artboards.map(\.id) == [first.id, copy, next])
        session.fitPanelArtboard(next)
        #expect(session.document.artboards.last?.frame == session.document.node(id)?.visualBounds)
        session.deletePanelArtboard(copy)
        #expect(session.document.artboards.map(\.id) == [first.id, next])
        #expect(session.history.entries.count == 7)
    }
}

@MainActor func makePanelSession() -> (EditorSession, NodeID) {
    let node = Node.path(.rect(CGRect(x: 10, y: 20, width: 30, height: 40)))
    var document = Document(size: CGSize(width: 800, height: 600))
    document.layers[0].children = [node]
    let session = EditorSession(document: document)
    session.selection.set([node.id])
    return (session, node.id)
}

@MainActor private final class PanelTestTextEditor: TextEditorProxy {
    let nodeID: NodeID
    var selectionStyle = CharacterStyle()
    var paragraphStyle = ParagraphStyle()
    init(nodeID: NodeID) { self.nodeID = nodeID }
    func applyCharacterStyle(_ change: (inout CharacterStyle) -> Void) { change(&selectionStyle) }
    func applyParagraphStyle(_ change: (inout ParagraphStyle) -> Void) { change(&paragraphStyle) }
    func commitEditing() {}
}
