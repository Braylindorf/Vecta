// The input view of the inline text editor: first responder while editing; handles keys, IME and the mouse, and
// draws only the caret, the selection and the composition underline (the glyphs are the live document drawn by
// the canvas underneath).
import AppKit
import VectaCore

@MainActor
final class InlineTextView: NSView, NSTextInputClient {
    weak var editor: InlineTextEditor?
    /// Document space → this view's coordinates.
    var documentToView: CGAffineTransform = .identity

    private var caretOn = true
    private var blinkTimer: Timer?
    private var dragAnchorRange = NSRange(location: 0, length: 0)
    private var dragGranularity = 1

    static let caretWidth: CGFloat = 1.5
    static let blinkInterval: TimeInterval = 0.53
    static let selectionAlpha: CGFloat = 0.32

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var isOpaque: Bool { false }

    override func becomeFirstResponder() -> Bool { restartBlink(); return true }
    override func resignFirstResponder() -> Bool {
        stopBlink()
        needsDisplay = true
        return true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, editor != nil, window?.firstResponder !== self { window?.makeFirstResponder(self) }
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .iBeam) }

    // MARK: Caret blink

    func restartBlink() {
        caretOn = true
        needsDisplay = true
        blinkTimer?.invalidate()
        let t = Timer(timeInterval: Self.blinkInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.caretOn.toggle()
                self.needsDisplay = true
            }
        }
        t.tolerance = 0.05
        RunLoop.main.add(t, forMode: .common)
        blinkTimer = t
    }

    func stopBlink() {
        blinkTimer?.invalidate()
        blinkTimer = nil
        caretOn = false
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let e = editor, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let t = documentToView
        let sel = e.selection
        if sel.length > 0 {
            ctx.setFillColor(Theme.NS.accent.withAlphaComponent(Self.selectionAlpha).cgColor)
            for quad in e.selectionQuads(for: sel) {
                ctx.addLines(between: quad.map { $0.applying(t) })
                ctx.closePath()
            }
            ctx.fillPath()
        }
        if let m = e.markedRange, m.length > 0 {
            ctx.setStrokeColor(Theme.NS.accent.cgColor)
            ctx.setLineWidth(1.5)
            for quad in e.selectionQuads(for: m) {
                ctx.move(to: quad[3].applying(t))
                ctx.addLine(to: quad[2].applying(t))
            }
            ctx.strokePath()
        }
        if sel.length == 0, caretOn, window?.firstResponder === self {
            let (top, bottom) = e.caret(at: e.selection.location)
            ctx.setStrokeColor(NSColor.textInsertionPointColor.cgColor)
            ctx.setLineWidth(Self.caretWidth)
            ctx.move(to: top.applying(t))
            ctx.addLine(to: bottom.applying(t))
            ctx.strokePath()
        }
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        guard let e = editor else { return }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if !hasMarkedText() {
            // Escape, ⌘Return and keypad Enter finish editing (Return alone types a new line).
            if event.keyCode == 53 || event.keyCode == 76 || (event.keyCode == 36 && flags.contains(.command)) {
                e.end()
                return
            }
        }
        if inputContext?.handleEvent(event) != true { interpretKeyEvents([event]) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard let e = editor, event.type == .keyDown, window?.firstResponder === self else {
            return super.performKeyEquivalent(with: event)
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags.contains(.command) else { return false }
        if event.keyCode == 36 || event.keyCode == 76 { e.end(); return true }
        return false
    }

    /// Standard key bindings land here; unknown commands are swallowed so they never reach canvas tools.
    override func doCommand(by selector: Selector) {
        if responds(to: selector) { perform(selector, with: nil) }
    }

    override func insertNewline(_ sender: Any?) { editor?.insert("\n") }
    override func insertLineBreak(_ sender: Any?) { editor?.insert("\u{2028}") }
    override func insertNewlineIgnoringFieldEditor(_ sender: Any?) { editor?.insert("\n") }
    override func insertTab(_ sender: Any?) { editor?.insert("\t") }
    override func insertTabIgnoringFieldEditor(_ sender: Any?) { editor?.insert("\t") }
    override func cancelOperation(_ sender: Any?) { editor?.end() }

    override func deleteBackward(_ sender: Any?) { editor?.deleteBackward() }
    override func deleteBackwardByDecomposingPreviousCharacter(_ sender: Any?) { editor?.deleteBackward() }
    override func deleteWordBackward(_ sender: Any?) { editor?.deleteBackward(word: true) }
    override func deleteForward(_ sender: Any?) { editor?.deleteForward() }
    override func deleteWordForward(_ sender: Any?) { editor?.deleteForward(word: true) }

    override func moveLeft(_ sender: Any?) { editor?.move(.left, extend: false) }
    override func moveRight(_ sender: Any?) { editor?.move(.right, extend: false) }
    override func moveUp(_ sender: Any?) { editor?.move(.up, extend: false) }
    override func moveDown(_ sender: Any?) { editor?.move(.down, extend: false) }
    override func moveBackward(_ sender: Any?) { editor?.move(.left, extend: false) }
    override func moveForward(_ sender: Any?) { editor?.move(.right, extend: false) }
    override func moveWordLeft(_ sender: Any?) { editor?.move(.wordLeft, extend: false) }
    override func moveWordRight(_ sender: Any?) { editor?.move(.wordRight, extend: false) }
    override func moveToBeginningOfLine(_ sender: Any?) { editor?.move(.lineStart, extend: false) }
    override func moveToEndOfLine(_ sender: Any?) { editor?.move(.lineEnd, extend: false) }
    override func moveToLeftEndOfLine(_ sender: Any?) { editor?.move(.lineStart, extend: false) }
    override func moveToRightEndOfLine(_ sender: Any?) { editor?.move(.lineEnd, extend: false) }
    override func moveToBeginningOfParagraph(_ sender: Any?) { editor?.move(.lineStart, extend: false) }
    override func moveToEndOfParagraph(_ sender: Any?) { editor?.move(.lineEnd, extend: false) }
    override func moveToBeginningOfDocument(_ sender: Any?) { editor?.move(.documentStart, extend: false) }
    override func moveToEndOfDocument(_ sender: Any?) { editor?.move(.documentEnd, extend: false) }

    override func moveLeftAndModifySelection(_ sender: Any?) { editor?.move(.left, extend: true) }
    override func moveRightAndModifySelection(_ sender: Any?) { editor?.move(.right, extend: true) }
    override func moveUpAndModifySelection(_ sender: Any?) { editor?.move(.up, extend: true) }
    override func moveDownAndModifySelection(_ sender: Any?) { editor?.move(.down, extend: true) }
    override func moveBackwardAndModifySelection(_ sender: Any?) { editor?.move(.left, extend: true) }
    override func moveForwardAndModifySelection(_ sender: Any?) { editor?.move(.right, extend: true) }
    override func moveWordLeftAndModifySelection(_ sender: Any?) { editor?.move(.wordLeft, extend: true) }
    override func moveWordRightAndModifySelection(_ sender: Any?) { editor?.move(.wordRight, extend: true) }
    override func moveToBeginningOfLineAndModifySelection(_ sender: Any?) { editor?.move(.lineStart, extend: true) }
    override func moveToEndOfLineAndModifySelection(_ sender: Any?) { editor?.move(.lineEnd, extend: true) }
    override func moveToLeftEndOfLineAndModifySelection(_ sender: Any?) { editor?.move(.lineStart, extend: true) }
    override func moveToRightEndOfLineAndModifySelection(_ sender: Any?) { editor?.move(.lineEnd, extend: true) }
    override func moveParagraphBackwardAndModifySelection(_ sender: Any?) { editor?.move(.lineStart, extend: true) }
    override func moveParagraphForwardAndModifySelection(_ sender: Any?) { editor?.move(.lineEnd, extend: true) }
    override func moveToBeginningOfDocumentAndModifySelection(_ sender: Any?) { editor?.move(.documentStart, extend: true) }
    override func moveToEndOfDocumentAndModifySelection(_ sender: Any?) { editor?.move(.documentEnd, extend: true) }
    override func pageUp(_ sender: Any?) { editor?.move(.documentStart, extend: false) }
    override func pageDown(_ sender: Any?) { editor?.move(.documentEnd, extend: false) }

    override func selectAll(_ sender: Any?) { editor?.selectAll() }
    @objc func copy(_ sender: Any?) { editor?.copySelection() }
    @objc func cut(_ sender: Any?) { editor?.cutSelection() }
    @objc func paste(_ sender: Any?) { editor?.paste() }
    @objc func pasteAsPlainText(_ sender: Any?) { editor?.paste() }
    @objc func undo(_ sender: Any?) { editor?.undo() }
    @objc func redo(_ sender: Any?) { editor?.redo() }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        guard let e = editor else { return }
        if window?.firstResponder !== self { window?.makeFirstResponder(self) }
        inputContext?.discardMarkedText()
        e.markedRange = nil
        let i = e.index(atView: convert(event.locationInWindow, from: nil))
        dragGranularity = min(event.clickCount, 3)
        switch dragGranularity {
        case 2: dragAnchorRange = e.wordRange(at: i); e.select(dragAnchorRange)
        case 3: dragAnchorRange = e.paragraphRange(at: i); e.select(dragAnchorRange)
        default:
            dragAnchorRange = NSRange(location: i, length: 0)
            if event.modifierFlags.contains(.shift) { e.setSelection(anchor: e.selection.location, head: i) } else { e.setSelection(anchor: i, head: i) }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let e = editor else { return }
        let i = e.index(atView: convert(event.locationInWindow, from: nil))
        let unit: NSRange = switch dragGranularity {
        case 2: e.wordRange(at: i)
        case 3: e.paragraphRange(at: i)
        default: NSRange(location: i, length: 0)
        }
        let lo = min(dragAnchorRange.location, unit.location)
        let hi = max(NSMaxRange(dragAnchorRange), NSMaxRange(unit))
        if unit.location < dragAnchorRange.location { e.setSelection(anchor: hi, head: lo) } else { e.setSelection(anchor: lo, head: hi) }
    }

    // MARK: NSTextInputClient

    private func plain(_ string: Any) -> String {
        (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
    }

    func insertText(_ string: Any, replacementRange: NSRange) {
        guard let e = editor else { return }
        let s = plain(string)
        if replacementRange.location != NSNotFound {
            e.markedRange = nil
            e.replace(replacementRange, with: s, typing: true)
        } else {
            e.insert(s)
        }
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        guard let e = editor else { return }
        let s = plain(string)
        let target = replacementRange.location != NSNotFound ? replacementRange : (e.markedRange ?? e.selection)
        let r = e.clampRange(target)
        let length = (s as NSString).length
        let sel = NSRange(location: min(selectedRange.location, length),
                          length: min(selectedRange.length, max(0, length - selectedRange.location)))
        e.markedRange = nil
        e.replace(r, with: s, typing: true, selectAfter: sel)
        e.markedRange = length > 0 ? NSRange(location: r.location, length: length) : nil
        needsDisplay = true
    }

    func unmarkText() {
        editor?.markedRange = nil
        needsDisplay = true
    }

    func selectedRange() -> NSRange { editor?.selection ?? NSRange(location: NSNotFound, length: 0) }
    func markedRange() -> NSRange { editor?.markedRange ?? NSRange(location: NSNotFound, length: 0) }
    func hasMarkedText() -> Bool { editor?.markedRange != nil }

    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        guard let e = editor else { return nil }
        let r = e.clampRange(range)
        actualRange?.pointee = r
        return NSAttributedString(string: (e.string as NSString).substring(with: r))
    }

    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }

    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let e = editor, let window else { return .zero }
        let r = e.clampRange(range)
        actualRange?.pointee = r
        let points: [CGPoint]
        if let quad = e.selectionQuads(for: r).first {
            points = quad.map { $0.applying(documentToView) }
        } else {
            let (top, bottom) = e.caret(at: r.location)
            points = [top.applying(documentToView), bottom.applying(documentToView)]
        }
        let xs = points.map(\.x), ys = points.map(\.y)
        let rect = CGRect(x: xs.min() ?? 0, y: ys.min() ?? 0, width: max((xs.max() ?? 0) - (xs.min() ?? 0), 1),
                          height: (ys.max() ?? 0) - (ys.min() ?? 0))
        return window.convertToScreen(convert(rect, to: nil))
    }

    func characterIndex(for point: NSPoint) -> Int {
        guard let e = editor, let window else { return NSNotFound }
        return e.index(atView: convert(window.convertPoint(fromScreen: point), from: nil))
    }

    // MARK: Accessibility

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .textArea }
    override func accessibilityLabel() -> String? { "Text" }
    override func accessibilityValue() -> Any? { editor?.string }
    override func accessibilitySelectedTextRange() -> NSRange { editor?.selection ?? NSRange(location: 0, length: 0) }
}
