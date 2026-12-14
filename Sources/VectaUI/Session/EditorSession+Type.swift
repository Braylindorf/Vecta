// Type menu commands that act on the inline editor's range while it is open, else on every selected text object.
import VectaCore

public extension EditorSession {
    /// Why the Type menu's size and alignment commands can't run, or nil.
    var typeCommandReason: String? {
        activeTextEditor != nil || selection.nodes.contains(where: { document.node($0)?.text != nil })
            ? nil : "Select a text object or click into text first."
    }

    /// Type ▸ Size: grows (or shrinks) every character by `delta` points, never below 1 pt.
    func changeFontSize(by delta: Double) {
        let change: (inout CharacterStyle) -> Void = { $0.size = max(1, ($0.size + delta).rounded()) }
        if let editor = activeTextEditor { editor.applyCharacterStyle(change); return }
        updateTextSelection(delta > 0 ? "Increase Font Size" : "Decrease Font Size") { text in
            for i in text.runs.indices { change(&text.runs[i].style) }
        }
    }

    /// Type ▸ Alignment.
    func setTextAlignment(_ alignment: TextAlignment) {
        if let editor = activeTextEditor { editor.applyParagraphStyle { $0.alignment = alignment }; return }
        updateTextSelection("Align Text") { $0.paragraph.alignment = alignment }
    }

    /// Edits the text content of every selected text object as one history step.
    private func updateTextSelection(_ name: String, _ body: @escaping (inout TextContent) -> Void) {
        let ids = selection.nodes.filter { document.node($0)?.text != nil }
        guard !ids.isEmpty else { showMessage("Select a text object first."); return }
        perform(name) { doc, _ in
            doc.updateNodes(ids) { node in
                guard var text = node.text else { return }
                body(&text)
                node.text = text
            }
            return true
        }
    }
}
