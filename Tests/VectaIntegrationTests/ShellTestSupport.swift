// Shared helpers for the shell tests: documents with known content, isolated defaults and pasteboards, and a
// temporary folder.
import AppKit
import VectaCore
@testable import VectaUI

@MainActor
enum ShellTestSupport {
    /// A two-artboard document with a rectangle and an ellipse on the first artboard.
    static func document() -> (Document, rect: Node, ellipse: Node) {
        var doc = Document(size: CGSize(width: 400, height: 300))
        doc.artboards.append(Artboard(name: "Artboard 2", frame: CGRect(x: 500, y: 0, width: 200, height: 200)))
        let rect = Node.path(.rect(CGRect(x: 10, y: 10, width: 50, height: 40)), name: "Box")
        let ellipse = Node.path(.ellipse(in: CGRect(x: 100, y: 100, width: 60, height: 60)), name: "Dot")
        doc.layers[0].children = [rect, ellipse]
        return (doc, rect, ellipse)
    }

    /// A session sized like a real window, with the view showing the first artboard.
    static func session(_ doc: Document) -> EditorSession {
        isolatePreferences()
        let s = EditorSession(document: doc)
        s.viewSize = CGSize(width: 1000, height: 700)
        s.viewport = .fit(doc.artboards[0].frame, in: s.viewSize)
        return s
    }

    /// Settings in memory, so tests never write preferences to disk.
    static func defaults() -> MemorySettingsStore { MemorySettingsStore() }

    /// Keeps tool option changes in memory (sessions adopt app-wide tool preferences when tracked).
    static func isolatePreferences() {
        if ToolPreferences.shared.isTestInstance { return }
        ToolPreferences.shared = ToolPreferences(defaults: defaults(), app: AppModel())
    }

    /// Keeps saves in tests from touching the user's recent documents.
    static func isolateRecents() {
        if RecentDocuments.shared.isTestInstance { return }
        RecentDocuments.shared = RecentDocuments(defaults: defaults(), mirrorsToSystem: false)
    }

    /// A private pasteboard, released by the caller.
    static func pasteboard() -> NSPasteboard { NSPasteboard(name: NSPasteboard.Name("vecta.tests." + UUID().uuidString)) }

    static func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("vecta-shell-tests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

extension RecentDocuments {
    var isTestInstance: Bool { !mirrorsToSystem }
}

extension ToolPreferences {
    var isTestInstance: Bool { !usesUserDefaults }
}

/// A document window's canvas in a real (off-screen) window, driven with in-process events.
@MainActor
final class CanvasHarness {
    let session: EditorSession
    let window: NSWindow
    let container: CanvasContainerView
    var canvas: CanvasNSView { container.canvas }
    var driver: CanvasEventDriver { CanvasEventDriver(canvas) }

    init(_ doc: Document, size: CGSize = CGSize(width: 1000, height: 700)) {
        ShellTestSupport.isolatePreferences()
        session = EditorSession(document: doc)
        container = CanvasContainerView(session: session)
        window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .resizable],
                          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = container
        container.frame = CGRect(origin: .zero, size: size)
        container.layout()
        canvas.layout()
        window.makeFirstResponder(canvas)
        CanvasNSView.selfTestIgnoresKeyWindow = true
        // 100% with the first artboard's origin near the top-left, so document and view distances match.
        session.viewport = Viewport(zoom: 1, center: CGPoint(x: size.width / 2 - 20, y: size.height / 2 - 20))
    }

    func close() {
        canvas.detachFromSession()
        window.contentView = nil
        window.close()
    }
}

/// A flag an observation callback can set (callbacks are @Sendable; tests read it on the main actor).
final class ObservedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = false
    var value: Bool { lock.lock(); defer { lock.unlock() }; return _value }
    func set() { lock.lock(); _value = true; lock.unlock() }
}
