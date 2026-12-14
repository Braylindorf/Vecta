// Delivers pointer and key events to a canvas inside the process, the way AppKit would: real `NSEvent`s at
// window locations, through the same handlers a person's mouse and keyboard reach. The scripted walkthrough and
// the integration tests use it; it never posts events to the window server, so nothing outside the app sees them.
import AppKit
import VectaCore

@MainActor
struct CanvasEventDriver {
    let canvas: CanvasNSView
    private var session: EditorSession { canvas.session }

    init(_ canvas: CanvasNSView) { self.canvas = canvas }

    /// A document point in the canvas's window coordinates.
    func windowPoint(_ document: CGPoint) -> CGPoint {
        let view = session.viewport.documentToView(document, viewSize: canvas.bounds.size)
        return canvas.convert(view, to: nil)
    }

    private func mouse(_ type: NSEvent.EventType, at document: CGPoint, modifiers: NSEvent.ModifierFlags, clicks: Int) -> NSEvent? {
        NSEvent.mouseEvent(with: type, location: windowPoint(document), modifierFlags: modifiers,
                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: canvas.window?.windowNumber ?? 0,
                           context: nil, eventNumber: 0, clickCount: clicks, pressure: type == .leftMouseUp ? 0 : 1)
    }

    func press(_ document: CGPoint, modifiers: NSEvent.ModifierFlags = [], clicks: Int = 1) {
        if let e = mouse(.leftMouseDown, at: document, modifiers: modifiers, clicks: clicks) { canvas.mouseDown(with: e) }
    }

    func drag(_ document: CGPoint, modifiers: NSEvent.ModifierFlags = [], clicks: Int = 1) {
        if let e = mouse(.leftMouseDragged, at: document, modifiers: modifiers, clicks: clicks) { canvas.mouseDragged(with: e) }
    }

    func release(_ document: CGPoint, modifiers: NSEvent.ModifierFlags = [], clicks: Int = 1) {
        if let e = mouse(.leftMouseUp, at: document, modifiers: modifiers, clicks: clicks) { canvas.mouseUp(with: e) }
    }

    func hover(_ document: CGPoint, modifiers: NSEvent.ModifierFlags = []) {
        if let e = mouse(.mouseMoved, at: document, modifiers: modifiers, clicks: 0) { canvas.mouseMoved(with: e) }
    }

    /// A click: press and release in place (`clicks` 2 for a double-click's second click).
    func click(_ document: CGPoint, modifiers: NSEvent.ModifierFlags = [], clicks: Int = 1) {
        hover(document, modifiers: modifiers)
        press(document, modifiers: modifiers, clicks: clicks)
        release(document, modifiers: modifiers, clicks: clicks)
    }

    /// Press at `from`, drag through `steps` evenly spaced samples to `to`, release there.
    func dragGesture(from: CGPoint, to: CGPoint, steps: Int = 12, modifiers: NSEvent.ModifierFlags = []) {
        hover(from, modifiers: modifiers)
        press(from, modifiers: modifiers)
        for i in 1...max(steps, 1) {
            let t = Double(i) / Double(max(steps, 1))
            drag(CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t), modifiers: modifiers)
        }
        release(to, modifiers: modifiers)
    }

    /// Press at the first point, drag through the rest, release at the last.
    func stroke(_ points: [CGPoint], modifiers: NSEvent.ModifierFlags = []) {
        guard let first = points.first, let last = points.last else { return }
        hover(first, modifiers: modifiers)
        press(first, modifiers: modifiers)
        for p in points.dropFirst() { drag(p, modifiers: modifiers) }
        release(last, modifiers: modifiers)
    }

    /// One key event through the canvas's key router (the path every key press in a document window takes).
    /// Returns true when the canvas used it.
    @discardableResult
    func key(_ characters: String, code: UInt16, modifiers: NSEvent.ModifierFlags = [], up: Bool = false) -> Bool {
        guard let e = NSEvent.keyEvent(with: up ? .keyUp : .keyDown, location: .zero, modifierFlags: modifiers,
                                       timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: canvas.window?.windowNumber ?? 0, context: nil, characters: characters,
                                       charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code) else { return false }
        return canvas.handleKey(e)
    }

    /// A key pressed and released.
    @discardableResult
    func type(_ characters: String, code: UInt16, modifiers: NSEvent.ModifierFlags = []) -> Bool {
        let used = key(characters, code: code, modifiers: modifiers)
        key(characters, code: code, modifiers: modifiers, up: true)
        return used
    }

    /// A character key pressed and released, on its ANSI key (the router reads the physical key's character).
    @discardableResult
    func type(_ character: Character, modifiers: NSEvent.ModifierFlags = []) -> Bool {
        let text = String(character)
        guard let code = Self.ansiKeyCodes[text.lowercased()] else { return false }
        return type(text, code: code, modifiers: modifiers)
    }

    /// ANSI virtual key codes for letters, digits and the punctuation tool shortcuts use.
    static let ansiKeyCodes: [String: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13,
        "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25,
        "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38,
        "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "`": 50,
    ]

    /// Modifier keys changing with no other key (Shift pressed mid-drag).
    func flags(_ modifiers: NSEvent.ModifierFlags) {
        guard let e = NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: modifiers,
                                       timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: canvas.window?.windowNumber ?? 0, context: nil, characters: "",
                                       charactersIgnoringModifiers: "", isARepeat: false, keyCode: 56) else { return }
        _ = canvas.handleKey(e)
    }
}
