import SwiftUI
import VectaCore

extension EditorSession {
    var panelText: TextContent? {
        selection.nodes.reversed().lazy.compactMap { self.document.node($0)?.text }.first
    }

    var panelCharacterStyle: CharacterStyle {
        _ = shell.textEditorRevision
        return activeTextEditor?.selectionStyle ?? panelText?.runs.first?.style ?? currentCharacterStyle
    }

    func editPanelCharacter(_ name: String, _ change: (inout CharacterStyle) -> Void) {
        change(&currentCharacterStyle)
        if let activeTextEditor {
            activeTextEditor.applyCharacterStyle(change)
        } else if panelText != nil {
            editSelectedNodes(name) { node in
                guard var text = node.text else { return }
                for i in text.runs.indices { change(&text.runs[i].style) }
                node.text = text
            }
        }
    }

    func setPanelCharacterFill(_ paint: Paint?) {
        let stored = paint.flatMap(panelPaintForStorage)
        guard paint == nil || stored != nil else { return }
        editPanelCharacter("Text Fill") { $0.fill = stored }
    }

    func editPanelParagraph(_ name: String, _ change: (inout ParagraphStyle) -> Void) {
        if let activeTextEditor {
            activeTextEditor.applyParagraphStyle(change)
        } else if panelText != nil {
            editSelectedNodes(name) { node in
                guard var text = node.text else { return }
                change(&text.paragraph)
                node.text = text
            }
        }
    }
}

struct CharacterPanel: View {
    var body: some View { PanelForm { CharacterControls() } }
}

struct CharacterBasics: View {
    @Environment(EditorSession.self) private var session
    let style: CharacterStyle
    var body: some View {
        FontFamilyPicker(fontName: style.fontName) { name in
            session.editPanelCharacter("Font Family") { $0.fontName = name }
        }
        NumberField(title: "Font Size", value: style.size, range: 0.1...10_000, unit: .length(.points)) { size in
            session.editPanelCharacter("Font Size") { $0.size = size }
        }
    }
}

struct CharacterControls: View {
    @Environment(EditorSession.self) private var session

    var body: some View {
        let _ = session.selectionRevision
        let _ = session.commitRevision
        let _ = session.liveRevision // The current paragraph and inline glyph range can change during editing.
        let style = session.panelCharacterStyle
        let paragraph = session.activeTextEditor?.paragraphStyle ?? session.panelText?.paragraph ?? ParagraphStyle()
        let hasParagraph = session.activeTextEditor != nil || session.panelText != nil
        PanelSection("Character") {
            HStack(spacing: Theme.space2) { CharacterBasics(style: style) }
            HStack {
                Text("Style")
                Spacer(minLength: Theme.space2)
                FontStylePicker(fontName: style.fontName) { value in
                    session.editPanelCharacter("Font Style") { $0.fontName = value }
                }
                .fixedSize(horizontal: true, vertical: false)
            }
            LabeledContent("Text Fill") {
                PaintWell(title: "Text Fill", paint: style.fill,
                          bounds: session.selectionSummary.bounds, nilTitle: "Inherit", apply: session.setPanelCharacterFill)
            }
            NumberRow(title: "Tracking", value: style.tracking, range: -1000...1000, unit: .length(.points)) { value in
                session.editPanelCharacter("Tracking") { $0.tracking = value }
            }
            NumberRow(title: "Baseline Shift", value: style.baselineShift, unit: .length(.points)) { value in
                session.editPanelCharacter("Baseline Shift") { $0.baselineShift = value }
            }
        }
        Divider()
        PanelSection("Paragraph") {
            EnumPicker(title: "Alignment", values: VectaCore.TextAlignment.allCases,
                       value: Binding(get: { paragraph.alignment }, set: { value in
                           session.editPanelParagraph("Paragraph Alignment") { $0.alignment = value }
                       }))
            Toggle("Auto Leading", isOn: Binding(get: { paragraph.leading == nil }, set: { automatic in
                session.editPanelParagraph("Auto Leading") { $0.leading = automatic ? nil : style.size * 1.2 }
            }))
            NumberRow(title: "Leading", value: paragraph.leading ?? style.size * 1.2, range: 0.1...10_000, unit: .length(.points)) { value in
                session.editPanelParagraph("Leading") { $0.leading = value }
            }
            .disabled(paragraph.leading == nil)
            .help(paragraph.leading == nil ? "Turn off Auto Leading to set a fixed value." : "Baseline-to-baseline distance")
            paragraphNumber("Space Before", paragraph, \.spaceBefore, range: 0...10_000)
            paragraphNumber("Space After", paragraph, \.spaceAfter, range: 0...10_000)
            paragraphNumber("First Line Indent", paragraph, \.firstLineIndent, range: -10_000...10_000)
        }
        .disabled(!hasParagraph)
        .help(hasParagraph ? "Paragraph options" : "Select or edit a text object first.")
    }

    private func paragraphNumber(_ title: String, _ paragraph: ParagraphStyle, _ key: WritableKeyPath<ParagraphStyle, Double>,
                                 range: ClosedRange<Double>) -> some View {
        NumberRow(title: title, value: paragraph[keyPath: key], range: range, unit: .length(.points)) { value in
            session.editPanelParagraph(title) { $0[keyPath: key] = value }
        }
    }
}
