// Keyboard focus in a document window rests on the canvas (or the inline text editor while one is open).
import AppKit

/// Makes the canvas its window's resting first responder.
///
/// A window that opens without an `initialFirstResponder` gives focus to the first view in its key-view loop, a
/// SwiftUI control in the dock, which then draws its focus ring and takes Return, Escape, Delete and the arrows
/// away from the tools. So the canvas is the window's initial first responder, takes focus when it first joins a
/// window, and takes it back whenever focus falls to the window itself. Panel controls get focus only when the
/// user Tabs to one or clicks a field.
@MainActor
final class CanvasKeyFocus {
    private let target: () -> NSView?
    private weak var canvas: NSView?
    private weak var window: NSWindow?
    private var observation: NSKeyValueObservation?
    private var tookOpeningFocus = false

    init(canvas: NSView, target: @escaping () -> NSView?) {
        self.canvas = canvas
        self.target = target
    }

    func attach(to w: NSWindow) {
        window = w
        w.initialFirstResponder = canvas
        observation = w.observe(\.firstResponder, options: [.new]) { [weak self] w, _ in
            // Not from inside AppKit's responder change: take focus once it settles.
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.restoreIfUnfocused(w) } }
        }
        if tookOpeningFocus {
            restoreIfUnfocused(w)
        } else {
            tookOpeningFocus = true
            takeOpeningFocus(w)
            // SwiftUI can show the window, and AppKit pick its first key view, after the canvas joined it.
            DispatchQueue.main.async { [weak self, weak w] in
                MainActor.assumeIsolated { if let w { self?.takeOpeningFocus(w) } }
            }
        }
    }

    func detach() {
        observation?.invalidate()
        observation = nil
        if let w = window, w.initialFirstResponder === canvas { w.initialFirstResponder = nil }
        window = nil
    }

    func focus(in w: NSWindow) {
        guard let v = target(), v.window === w, w.firstResponder !== v else { return }
        w.makeFirstResponder(v)
    }

    private func takeOpeningFocus(_ w: NSWindow) {
        guard w === window, !(w.firstResponder is NSText) else { return }
        focus(in: w)
    }

    private func restoreIfUnfocused(_ w: NSWindow) {
        guard w === window, w.firstResponder === w || w.firstResponder == nil else { return }
        focus(in: w)
    }
}

/// Puts keyboard focus back on the canvas of the key window (after committing a field in a bar).
@MainActor
enum CanvasFocus {
    static func restore() {
        guard let w = NSApp.keyWindow, let content = w.contentView, let canvas = find(in: content) else { return }
        w.makeFirstResponder(canvas.textEditor?.view ?? canvas)
    }

    private static func find(in v: NSView) -> CanvasNSView? {
        if let c = v as? CanvasNSView { return c }
        for s in v.subviews { if let c = find(in: s) { return c } }
        return nil
    }
}
