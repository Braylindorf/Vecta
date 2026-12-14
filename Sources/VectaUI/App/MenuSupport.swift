// Keeping SwiftUI's menu bar current without rebuilding it on every commit.
//
// - `MenuRefresher`: SwiftUI re-evaluates `Commands` lazily, so a keyboard shortcut could act on a stale enabled
//   state. Before a key equivalent is matched, stale menu facts are recomputed and the menus updated.
// - `UndoMenuTitles`: "Undo Group" / "Redo Paste" are set on the AppKit items directly when the history names
//   change, so naming an action never rebuilds the menu bar.
// - `TextEditingKeys`: ⌘A ⌘C ⌘X ⌘V ⌘Z ⇧⌘Z reach a focused text field or the inline type editor first.
// - `MainMenuOrder`: Illustrator puts View after Select. Our View menu is a `CommandMenu`; SwiftUI's system View
//   menu is hidden in place (moving SwiftUI's items breaks its updates).
import AppKit
import Observation

@MainActor
enum MenuRefresher {
    private static var monitor: Any?
    /// Number of menu refreshes so far (diagnostics and tests).
    private(set) static var refreshCount = 0

    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            if mayBeKeyEquivalent(e) { refreshIfNeeded() }
            return e
        }
    }

    /// ⌘ and ⌃ chords and function keys can trigger menu items; plain typing can't.
    static func mayBeKeyEquivalent(_ e: NSEvent) -> Bool {
        let flags = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command) || flags.contains(.control) { return true }
        guard let key = e.charactersIgnoringModifiers?.unicodeScalars.first?.value else { return false }
        return (UInt32(NSF1FunctionKey)...UInt32(NSF35FunctionKey)).contains(key)
    }

    /// Everything the menus' titles and enabled states depend on. SwiftUI rebuilds command menus when they open;
    /// a key equivalent needs them rebuilt first whenever this changed.
    struct MenuState: Equatable {
        var session: UUID?
        var facts = MenuFacts()
        var toggles: [Bool] = []
        var recents = 0
        var sessions = 0
        var newDocumentHost: ShellModel.NewDocumentHost?

        init(_ app: AppModel) {
            sessions = app.sessions.count
            recents = RecentDocuments.shared.urls.count
            newDocumentHost = ShellModel.shared.newDocumentHost
            guard let s = commandTarget() else { return }
            session = s.id
            facts = s.shell.menuFacts
            toggles = [s.outlineMode, s.showRulers, s.showGrid, s.showGuides, s.shell.guidesLocked, s.options.smartGuides,
                       s.options.snapToGrid, s.options.snapToPoint, s.options.showBoundingBox, s.shell.panelsHidden,
                       ShellModel.shared.showsPerformanceHUD, s.dialog != nil, s.proofColors]
        }
    }
    private static var last: MenuState?

    /// Recomputes the active document's menu facts if a change is waiting, then lets the menus update when
    /// anything they show changed since the last refresh.
    static func refreshIfNeeded() {
        if let s = AppModel.shared.activeSession, s.shell.factsPending { s.refreshMenuFacts() }
        let state = MenuState(AppModel.shared)
        guard state != last else { return }
        last = state
        refreshNow()
    }

    static func refreshNow() {
        guard let main = NSApp.mainMenu else { return }
        refreshCount += 1
        for item in main.items {
            guard let menu = item.submenu else { continue }
            menu.delegate?.menuNeedsUpdate?(menu)
            menu.update()
        }
    }
}

@MainActor
enum UndoMenuTitles {
    private static var observers: [any NSObjectProtocol] = []

    static func install() {
        guard observers.isEmpty else { return }
        let nc = NotificationCenter.default
        for name in [NSMenu.didAddItemNotification, NSMenu.didChangeItemNotification, NSMenu.didBeginTrackingNotification] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { apply() }
            })
        }
        track()
    }

    private static func track() {
        withObservationTracking {
            let s = AppModel.shared.activeSession
            _ = s?.undoName
            _ = s?.redoName
        } onChange: {
            DispatchQueue.main.async { MainActor.assumeIsolated { apply(); track() } }
        }
        apply()
    }

    /// The titles the Undo and Redo items should show now.
    static func titles(for session: EditorSession?) -> (undo: String, redo: String) {
        (session?.undoName.map { "Undo \($0)" } ?? "Undo", session?.redoName.map { "Redo \($0)" } ?? "Redo")
    }

    static func apply() {
        guard let edit = NSApp.mainMenu?.items.first(where: { $0.title == "Edit" })?.submenu else { return }
        let t = titles(for: AppModel.shared.activeSession)
        for item in edit.items where item.keyEquivalent.lowercased() == "z" {
            let redo = item.keyEquivalentModifierMask.contains(.shift) || item.keyEquivalent == "Z"
            let title = redo ? t.redo : t.undo
            if item.title != title { item.title = title }
        }
    }
}

@MainActor
enum TextEditingKeys {
    private static var monitor: Any?

    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            handle(event) ? nil : event
        }
    }

    /// True when typing goes to a text field or the inline type editor rather than to the document.
    static var textInputHasFocus: Bool {
        guard let r = NSApp.keyWindow?.firstResponder else { return false }
        return r is NSText || r is InlineTextView
    }

    private static func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags.contains(.command), !flags.contains(.control), !flags.contains(.option),
              let window = event.window ?? NSApp.keyWindow,
              window.firstResponder is NSText || window.firstResponder is InlineTextView,
              let key = event.charactersIgnoringModifiers?.lowercased() else { return false }
        let shift = flags.contains(.shift)
        let action: Selector? = switch (key, shift) {
        case ("a", false): #selector(NSText.selectAll(_:))
        case ("c", false): #selector(NSText.copy(_:))
        case ("x", false): #selector(NSText.cut(_:))
        case ("v", false): #selector(NSText.paste(_:))
        case ("z", false): Selector(("undo:"))
        case ("z", true): Selector(("redo:"))
        default: nil
        }
        guard let action else { return false }
        return NSApp.sendAction(action, to: window.firstResponder, from: nil)
    }
}

@MainActor
enum MainMenuOrder {
    private static var observers: [any NSObjectProtocol] = []

    static func install() {
        guard observers.isEmpty else { return }
        let nc = NotificationCenter.default
        for name in [NSMenu.didAddItemNotification, NSMenu.didChangeItemNotification] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { enforce() }
            })
        }
        enforce()
    }

    static func enforce() {
        guard let menu = NSApp.mainMenu else { return }
        let items = menu.items
        guard let select = items.firstIndex(where: { $0.title == "Select" }),
              items[(select + 1)...].contains(where: { $0.title == "View" }) else { return }
        for item in items[..<select] where item.title == "View" && !item.isHidden {
            item.isHidden = true
        }
    }
}
