// Edits a text object in place on the canvas.
//
// Every keystroke rewrites the node's `TextContent` in the live document (no history), so the canvas renderer
// draws the true result at any zoom and transform. On top, an `InlineTextView` takes keys, IME and the mouse and
// draws only the caret, selection and composition underline, positioned from the same `TextLayout` the renderer
// uses. Ending (click-away, Escape, ⌘Return, another tool, save) records one history step named "Type"; text that
// ends up empty removes its object.
import AppKit
import VectaCore

@MainActor
final class InlineTextEditor: TextEditorProxy {
    let nodeID: NodeID
    private weak var session: EditorSession?
    private weak var host: NSView?
    let view: InlineTextView
    private let onEnd: (InlineTextEditor) -> Void
    private(set) var isEnded = false

    /// The text being edited (mirrors the node in the live document).
    private(set) var text: TextContent
    var layout: TextLayout { TextLayout.cached(for: text) }
    var string: String { text.string }
    var length: Int { (string as NSString).length }

    // Selection in UTF-16 offsets: `anchor` stays, `head` moves with Shift-arrows and drags.
    private(set) var anchor = 0
    private(set) var head = 0
    var selection: NSRange { NSRange(location: min(anchor, head), length: abs(head - anchor)) }
    /// IME composition range.
    var markedRange: NSRange?
    /// Style for the next typed characters after a style change with an empty selection.
    private var typingStyle: CharacterStyle?
    /// Remembered x for consecutive up/down moves.
    private var goalX: Double?

    private struct Snapshot { var text: TextContent; var anchor: Int; var head: Int }
    private var undoStack: [Snapshot] = []
    private var redoStack: [Snapshot] = []
    private var coalescingTyping = false

    init(session: EditorSession, nodeID: NodeID, caret: Int?, host: NSView, onEnd: @escaping (InlineTextEditor) -> Void) {
        self.session = session
        self.nodeID = nodeID
        self.host = host
        self.onEnd = onEnd
        text = session.document.node(nodeID)?.text ?? TextContent(runs: [TextRun("")])
        view = InlineTextView(frame: .zero)
        view.editor = self
        session.endPendingToolEdits()
        if let caret { anchor = clamp(caret, 0, length); head = anchor } else { anchor = 0; head = length }
        session.activeTextEditor = self
        host.addSubview(view)
        updateLayout()
        view.window?.makeFirstResponder(view)
        view.restartBlink()
        selectionChanged()
    }

    // MARK: TextEditorProxy

    var selectionStyle: CharacterStyle {
        if selection.length > 0 { return TextRunEditing.style(at: selection.location, in: text.runs) }
        return typingStyle ?? TextRunEditing.style(before: head, in: text.runs)
    }

    var paragraphStyle: ParagraphStyle { text.paragraph }

    func applyCharacterStyle(_ change: (inout CharacterStyle) -> Void) {
        syncFromDocument()
        if selection.length == 0 {
            var style = selectionStyle
            change(&style)
            typingStyle = style
            if length == 0 {
                // An empty object shows its caret at the new size.
                text.runs = [TextRun("", style: style)]
                write()
            }
            selectionChanged()
            return
        }
        pushUndo()
        text.runs = TextRunEditing.applyStyle(text.runs, range: selection, change)
        write()
    }

    func applyParagraphStyle(_ change: (inout ParagraphStyle) -> Void) {
        syncFromDocument()
        pushUndo()
        change(&text.paragraph)
        write()
    }

    func commitEditing() { end() }

    // MARK: Ending

    /// Ends editing: empty text removes the object; any change becomes one history step named "Type".
    func end() {
        guard !isEnded else { return }
        isEnded = true
        view.stopBlink()
        let window = view.window
        let wasFocused = window?.firstResponder === view
        view.removeFromSuperview()
        view.editor = nil
        if wasFocused, let host { window?.makeFirstResponder(host) }
        defer { onEnd(self) }
        guard let session else { return }
        if session.activeTextEditor === self { session.activeTextEditor = nil }
        guard session.document.contains(nodeID) else { return }
        if string.isEmpty {
            session.document.removeNodes([nodeID])
            session.selection.remove(nodeID)
        } else if !session.selection.contains(nodeID) || session.selection.count != 1 {
            session.selection = Selection(nodes: [nodeID])
        }
        if session.document != session.committedDocument { session.commit("Type") }
        session.invalidateOverlay()
    }

    // MARK: Layout

    /// Places the input view over the text after zoom, pan, resize or an edit.
    func updateLayout() {
        guard !isEnded, let session, let host else { return }
        guard session.document.node(nodeID)?.text != nil else { end(); return }
        let toView = session.viewport.transform(viewSize: host.bounds.size)
        let size = max(selectionStyle.size, 1)
        var box = layout.bounds.insetBy(dx: -size * 0.5, dy: -size * 0.5)
        if box.isNull || box.isEmpty { box = CGRect(x: 0, y: 0, width: 1, height: 1) }
        let frame = box.applying(toView).integral.insetBy(dx: -4, dy: -4)
        if view.frame != frame { view.frame = frame }
        view.documentToView = toView.concatenating(CGAffineTransform(translationX: -frame.minX, y: -frame.minY))
        view.needsDisplay = true
        view.window?.invalidateCursorRects(for: view)
    }

    // MARK: Geometry for the view (document space)

    /// The caret before `index`: top and bottom points in document space.
    func caret(at index: Int) -> (top: CGPoint, bottom: CGPoint) { layout.caret(at: index) }

    /// Quadrilaterals covering `range`, line by line, in document space.
    func selectionQuads(for range: NSRange) -> [[CGPoint]] {
        guard range.length > 0 else { return [] }
        let lo = range.location, hi = range.location + range.length
        var quads: [[CGPoint]] = []
        for line in layout.lines {
            let a = max(lo, line.range.lowerBound), b = min(hi, line.range.upperBound)
            guard b > a else { continue }
            let x0 = Double(line.origin.x) + line.caretOffsets[clamp(a - line.range.lowerBound, 0, line.caretOffsets.count - 1)]
            var x1 = Double(line.origin.x) + line.caretOffsets[clamp(b - line.range.lowerBound, 0, line.caretOffsets.count - 1)]
            if x1 - x0 < 2, b > a { x1 = x0 + 4 }
            let top = Double(line.origin.y) - line.ascent, bottom = Double(line.origin.y) + line.descent
            quads.append([CGPoint(x: x0, y: top), CGPoint(x: x1, y: top), CGPoint(x: x1, y: bottom), CGPoint(x: x0, y: bottom)]
                .map { $0.applying(text.transform) })
        }
        return quads
    }

    /// The caret index nearest a point in the input view's coordinates.
    func index(atView p: CGPoint) -> Int {
        let doc = p.applying(view.documentToView.inverted())
        return clamp(layout.characterIndex(at: doc), 0, length)
    }

    // MARK: Selection

    func setSelection(anchor a: Int, head h: Int, keepGoal: Bool = false) {
        anchor = clamp(a, 0, length)
        head = clamp(h, 0, length)
        if !keepGoal { goalX = nil }
        typingStyle = nil
        coalescingTyping = false
        selectionChanged()
    }

    func select(_ range: NSRange) { setSelection(anchor: range.location, head: range.location + range.length) }
    func selectAll() { setSelection(anchor: 0, head: length) }

    /// Moves the caret into place for a new request on the same object (nil selects everything).
    func placeCaret(_ index: Int?) {
        if let index { setSelection(anchor: index, head: index) } else { selectAll() }
    }

    func wordRange(at index: Int) -> NSRange {
        guard length > 0 else { return NSRange(location: 0, length: 0) }
        return NSAttributedString(string: string).doubleClick(at: clamp(index, 0, length - 1))
    }

    /// The line (between explicit returns) holding `index`.
    func paragraphRange(at index: Int) -> NSRange {
        (string as NSString).paragraphRange(for: NSRange(location: clamp(index, 0, length), length: 0))
    }

    enum Motion { case left, right, up, down, wordLeft, wordRight, lineStart, lineEnd, documentStart, documentEnd }

    func move(_ motion: Motion, extend: Bool) {
        let ns = string as NSString
        var target = head
        var keepGoal = false
        if !extend, selection.length > 0, [.left, .right].contains(motion) {
            target = motion == .left ? selection.location : selection.location + selection.length
            setSelection(anchor: target, head: target)
            return
        }
        switch motion {
        case .left: target = head > 0 ? ns.rangeOfComposedCharacterSequence(at: head - 1).location : 0
        case .right: target = head < length ? NSMaxRange(ns.rangeOfComposedCharacterSequence(at: head)) : length
        case .wordLeft:
            var i = head
            while i > 0, isSpace(ns.character(at: i - 1)) { i -= 1 }
            while i > 0, !isSpace(ns.character(at: i - 1)) { i -= 1 }
            target = i
        case .wordRight:
            var i = head
            while i < length, isSpace(ns.character(at: i)) { i += 1 }
            while i < length, !isSpace(ns.character(at: i)) { i += 1 }
            target = i
        case .lineStart, .lineEnd:
            if let line = lineIndex(for: head).map({ layout.lines[$0] }) {
                if motion == .lineStart { target = line.range.lowerBound } else {
                    var end = line.range.upperBound
                    while end > line.range.lowerBound, isNewline(ns.character(at: end - 1)) { end -= 1 }
                    target = end
                }
            }
        case .up, .down:
            keepGoal = true
            target = verticalTarget(down: motion == .down)
        case .documentStart: target = 0
        case .documentEnd: target = length
        }
        setSelection(anchor: extend ? anchor : target, head: target, keepGoal: keepGoal)
    }

    private func isSpace(_ c: unichar) -> Bool { c == 32 || c == 9 || isNewline(c) }
    private func isNewline(_ c: unichar) -> Bool { c == 10 || c == 13 || c == 0x2028 || c == 0x2029 }

    private func lineIndex(for index: Int) -> Int? {
        let lines = layout.lines
        guard !lines.isEmpty else { return nil }
        return lines.lastIndex { $0.range.lowerBound <= index } ?? 0
    }

    private func verticalTarget(down: Bool) -> Int {
        let lines = layout.lines
        guard let i = lineIndex(for: head) else { return head }
        let line = lines[i]
        let x = goalX ?? (Double(line.origin.x) + line.caretOffsets[clamp(head - line.range.lowerBound, 0, line.caretOffsets.count - 1)])
        goalX = x
        let j = down ? i + 1 : i - 1
        guard lines.indices.contains(j) else { return down ? length : 0 }
        let target = lines[j]
        var best = target.range.lowerBound, distance = Double.infinity
        for (k, offset) in target.caretOffsets.enumerated() {
            let index = target.range.lowerBound + k
            // Don't land after a line's own return.
            if index > target.range.lowerBound, index == target.range.upperBound, j < lines.count - 1 { continue }
            let d = abs(Double(target.origin.x) + offset - x)
            if d < distance { distance = d; best = index }
        }
        return best
    }

    // MARK: Editing

    /// Types `s` over the selection (or the marked text).
    func insert(_ s: String) {
        replace(markedRange ?? selection, with: s, typing: true)
        markedRange = nil
    }

    /// Replaces `range` and puts the caret after the new text, or selects `selectAfter` (relative to the new
    /// text's start) for IME composition.
    func replace(_ range: NSRange, with s: String, typing: Bool, selectAfter: NSRange? = nil) {
        syncFromDocument()
        if !(typing && coalescingTyping) { pushUndo() }
        let r = clampRange(range)
        let style = typingStyle ?? (r.length > 0 ? TextRunEditing.style(at: r.location, in: text.runs)
                                                 : TextRunEditing.style(before: r.location, in: text.runs))
        text.runs = TextRunEditing.replace(text.runs, range: r, with: s, style: style)
        let inserted = (s as NSString).length
        if let sel = selectAfter {
            anchor = r.location + sel.location
            head = anchor + sel.length
        } else {
            anchor = r.location + inserted
            head = anchor
        }
        goalX = nil
        write()
        coalescingTyping = typing
        selectionChanged()
    }

    func deleteBackward(word: Bool = false) {
        if selection.length > 0 { replace(selection, with: "", typing: false); return }
        guard head > 0 else { return }
        let start: Int
        if word {
            let saved = head
            move(.wordLeft, extend: false)
            start = head
            head = saved; anchor = saved
        } else {
            start = (string as NSString).rangeOfComposedCharacterSequence(at: head - 1).location
        }
        replace(NSRange(location: start, length: head - start), with: "", typing: false)
    }

    func deleteForward(word: Bool = false) {
        if selection.length > 0 { replace(selection, with: "", typing: false); return }
        guard head < length else { return }
        let end: Int
        if word {
            let saved = head
            move(.wordRight, extend: false)
            end = head
            head = saved; anchor = saved
        } else {
            end = NSMaxRange((string as NSString).rangeOfComposedCharacterSequence(at: head))
        }
        replace(NSRange(location: head, length: end - head), with: "", typing: false)
    }

    func clampRange(_ r: NSRange) -> NSRange {
        let lo = clamp(r.location == NSNotFound ? head : r.location, 0, length)
        return NSRange(location: lo, length: clamp(r.length, 0, length - lo))
    }

    // MARK: Clipboard

    private static func writeText(_ value: String) -> Bool {
        let pb = NSPasteboard.vectaClipboard
        pb.clearContents()
        return pb.setString(value, forType: .string)
    }

    @discardableResult
    func copySelection(writing write: @MainActor (String) -> Bool = InlineTextEditor.writeText) -> Bool {
        guard selection.length > 0 else { return false }
        guard write((string as NSString).substring(with: selection)) else {
            session?.showMessage("The text couldn't be copied.")
            return false
        }
        return true
    }

    func cutSelection(writing write: @MainActor (String) -> Bool = InlineTextEditor.writeText) {
        guard copySelection(writing: write) else { return }
        replace(selection, with: "", typing: false)
    }

    func paste() {
        guard let s = NSPasteboard.vectaClipboard.string(forType: .string), !s.isEmpty else { return }
        replace(selection, with: s, typing: false)
    }

    // MARK: Undo inside the editing session

    private func pushUndo() {
        undoStack.append(Snapshot(text: text, anchor: anchor, head: head))
        if undoStack.count > 200 { undoStack.removeFirst() }
        redoStack.removeAll()
        coalescingTyping = false
    }

    func undo() {
        guard let s = undoStack.popLast() else { NSSound.beep(); return }
        redoStack.append(Snapshot(text: text, anchor: anchor, head: head))
        restore(s)
    }

    func redo() {
        guard let s = redoStack.popLast() else { NSSound.beep(); return }
        undoStack.append(Snapshot(text: text, anchor: anchor, head: head))
        restore(s)
    }

    private func restore(_ s: Snapshot) {
        text = s.text
        anchor = s.anchor
        head = s.head
        coalescingTyping = false
        markedRange = nil
        write()
        selectionChanged()
    }

    // MARK: Document

    /// Adopts a change made to the node from outside the editor (a panel, a command).
    private func syncFromDocument() {
        guard let current = session?.document.node(nodeID)?.text, current != text else { return }
        text = current
        anchor = clamp(anchor, 0, length)
        head = clamp(head, 0, length)
    }

    /// Writes the text into the live document; the canvas redraws it.
    private func write() {
        guard let session else { return }
        let updated = text
        guard session.document.updateNode(nodeID, { $0.text = updated }) else { end(); return }
        updateLayout()
    }

    private func selectionChanged() {
        view.restartBlink()
        view.needsDisplay = true
        session?.shell.noteTextEditorChanged()
    }
}
