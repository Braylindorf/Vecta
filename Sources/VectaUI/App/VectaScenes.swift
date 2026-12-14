// App scenes: the Start window (shown when no document is open), one window per document (native tabs work),
// and the keyboard shortcuts reference.
import AppKit
import Observation
import SwiftUI
import VectaCore
import VectaTools

public struct VectaScenes: Scene {
    @State private var app = AppModel.shared
    public init() {}

    public var body: some Scene {
        Window("Welcome to Vecta", id: SceneID.start) {
            StartView()
                .modifier(WindowHooks())
                .environment(app)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .defaultPosition(.center)
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(.presented)
        .commands { VectaCommands(app: app) }

        WindowGroup("Document", id: SceneID.document, for: UUID.self) { $sessionID in
            DocumentWindowRoot(sessionID: $sessionID)
                .environment(app)
        }
        .defaultSize(width: 1440, height: 900)
        .windowToolbarStyle(.unifiedCompact(showsTitle: true))
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(.suppressed)

        Window("Keyboard Shortcuts", id: SceneID.shortcuts) {
            ShortcutsView()
        }
        .windowResizability(.contentSize)
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(.suppressed)
    }
}

enum SceneID {
    static let start = "start"
    static let document = "document"
    static let shortcuts = "shortcuts"
}

/// Installs the hooks models use to open and close windows. Any live window provides them; documents
/// registered before the first window existed (opened from Finder at launch) get their windows here.
struct WindowHooks: ViewModifier {
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow

    func body(content: Content) -> some View {
        content.onAppear {
            let open = openWindow, dismiss = dismissWindow
            let hadHooks = app.openWindow != nil
            app.openStartWindow = { open(id: SceneID.start) }
            app.closeStartWindow = { dismiss(id: SceneID.start) }
            app.openWindow = { open(value: $0) }
            if !hadHooks {
                for s in app.sessions where SessionWindows.shared.window(for: s) == nil { open(value: s.id) }
            }
        }
    }
}

struct DocumentWindowRoot: View {
    @Binding var sessionID: UUID?
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Group {
            if let id = sessionID, let s = app.session(id) {
                WorkspaceView()
                    .modifier(DialogHost())
                    .modifier(NewDocumentSheet(host: .session(s.id)))
                    .environment(s)
                    .navigationTitle(s.shell.windowTitle.isEmpty ? s.displayName : s.shell.windowTitle)
                    // The control bar's surface shows through the title bar so the two read as one band.
                    .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
                    .background(WindowBridge(session: s))
            } else {
                // A stale or empty window (New Window, a closed document): nothing to show.
                Color.clear.frame(width: 1, height: 1).onAppear { dismiss() }
            }
        }
        .modifier(WindowHooks())
    }
}

/// Presents the New Document sheet when File ▸ New targets this window.
struct NewDocumentSheet: ViewModifier {
    let host: ShellModel.NewDocumentHost
    private var shell: ShellModel { .shared }

    func body(content: Content) -> some View {
        content.sheet(isPresented: Binding(get: { shell.newDocumentHost == host },
                                           set: { if !$0, shell.newDocumentHost == host { shell.newDocumentHost = nil } })) {
            NewDocumentView(onCreate: { document, name in
                shell.newDocumentHost = nil
                DocumentActions.create(document, name: name)
            }, onCancel: { shell.newDocumentHost = nil })
        }
    }
}

/// Connects the SwiftUI window to AppKit: close guard, edited dot, proxy icon, tab grouping, import warnings.
///
/// Observing the edited state and file URL here lets AppKit update the title bar without invalidating the
/// window's root SwiftUI view.
struct WindowBridge: NSViewRepresentable {
    let session: EditorSession

    func makeNSView(context: Context) -> BridgeView { BridgeView() }
    func updateNSView(_ v: BridgeView, context: Context) {
        if v.session !== session {
            v.session = session
            v.follow()
        }
    }

    final class BridgeView: NSView {
        weak var session: EditorSession?
        private var generation = 0

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let w = window, let s = session else { return }
            #if DEBUG
            // Only the in-process event driver should pan or edit a walkthrough document.
            if ProcessInfo.processInfo.environment["VECTA_SELFTEST"] != nil { w.ignoresMouseEvents = true }
            #endif
            w.tabbingIdentifier = "vecta.document"
            w.tabbingMode = .preferred
            w.collectionBehavior.insert(.fullScreenPrimary)
            // Join the current document window's tab group when one is open, or fill the screen's usable area.
            let asTabs = UserDefaults.standard.object(forKey: "vecta.openDocumentsAsTabs") as? Bool ?? true
            if asTabs, (w.tabbedWindows?.count ?? 1) <= 1,
               let anchor = (NSApp.mainWindow.flatMap { m in SessionWindows.shared.documentWindows.first { $0.1 === m }?.1 })
                   ?? SessionWindows.shared.documentWindows.first(where: { $0.1 !== w && $0.1.isVisible })?.1,
               anchor !== w {
                anchor.addTabbedWindow(w, ordered: .above)
                w.makeKeyAndOrderFront(nil)
            } else if (w.tabbedWindows?.count ?? 1) <= 1 {
                fillScreen(w)
            }
            SessionWindows.shared.register(w, for: s)
            s.startShellTracking()
            apply()
            AppModel.shared.closeStartWindow?()
            if let (warnings, name) = s.shell.takeImportWarnings() {
                DispatchQueue.main.async { [weak w] in
                    MainActor.assumeIsolated { ShellAlerts.showWarnings(warnings, for: name, in: w) }
                }
            }
        }

        /// A new document window (not a tab in an existing one) opens filling the screen's usable area.
        /// `vecta.openDocumentsFillScreen = false` keeps the default size; scripted runs skip resizing.
        private func fillScreen(_ w: NSWindow) {
            guard ProcessInfo.processInfo.environment["VECTA_SELFTEST"] == nil,
                  UserDefaults.standard.object(forKey: "vecta.openDocumentsFillScreen") as? Bool ?? true,
                  !w.styleMask.contains(.fullScreen) else { return }
            let place = { [weak w] in
                guard let w, let screen = w.screen ?? NSScreen.main, !w.styleMask.contains(.fullScreen) else { return }
                if w.frame != screen.visibleFrame { w.setFrame(screen.visibleFrame, display: true) }
            }
            place()
            // SwiftUI may still size the new window from `defaultSize` after it joins the hierarchy.
            DispatchQueue.main.async { MainActor.assumeIsolated { place() } }
        }

        /// Applies the session's edited state and URL now and whenever they change.
        func follow() {
            generation += 1
            track(generation)
        }

        private func track(_ g: Int) {
            guard g == generation, let s = session else { return }
            withObservationTracking {
                _ = s.isDirty
                _ = s.fileURL
            } onChange: { [weak self] in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.apply(); self?.track(g) } }
            }
            apply()
        }

        func apply() {
            guard let w = window, let s = session else { return }
            if w.isDocumentEdited != s.isDirty { w.isDocumentEdited = s.isDirty }
            if w.representedURL != s.fileURL { w.representedURL = s.fileURL }
        }
    }
}
