// The menu bar in Illustrator's layout and shortcuts: File, Edit, Object, Type, Select, View, Window, Help.
// Items act on the frontmost document window's session. An item that can't apply is disabled and its help tag
// says why. Bodies read `session.shell.menuFacts`, which changes only when a menu answer changes, so a commit
// that changes no answer doesn't rebuild the menu bar; Undo/Redo titles are set by `UndoMenuTitles`.
import AppKit
import SwiftUI
import VectaCore
import VectaIO
import VectaTools

/// The session the menus act on: the main window's document, unless a sheet is up on it.
@MainActor
func commandTarget() -> EditorSession? {
    guard let s = AppModel.shared.activeSession, s.dialog == nil,
          AppModel.shared.sessions.contains(where: { $0 === s }) else { return nil }
    if case .session(s.id)? = ShellModel.shared.newDocumentHost { return nil }
    return s
}

/// Sends an editing action to a focused text field or the inline type editor. False when neither has focus.
@MainActor
@discardableResult
func sendToTextInput(_ selector: Selector) -> Bool {
    guard TextEditingKeys.textInputHasFocus else { return false }
    return NSApp.sendAction(selector, to: nil, from: nil)
}

/// Runs a command; when it does nothing, the status bar says why.
@MainActor
func runCommand(_ command: EditCommand, on session: EditorSession?) {
    guard let session else { return }
    if !session.run(command), let reason = session.availability(of: command).reason { session.showMessage(reason) }
}

extension View {
    /// Disables a menu item or control and shows why in its help tag.
    func unavailable(because reason: String?) -> some View {
        disabled(reason != nil).help(reason ?? "")
    }
}

/// Function keys for menu shortcuts (F7 Layers).
enum FunctionKey {
    static func key(_ code: Int) -> KeyEquivalent { KeyEquivalent(Character(UnicodeScalar(code) ?? " ")) }
}

public struct VectaCommands: Commands {
    let app: AppModel
    public init(app: AppModel = .shared) { self.app = app }

    public var body: some Commands {
        FileCommands(app: app)
        EditCommands()
        ObjectCommands()
        TypeCommands()
        SelectCommands()
        ViewCommands()
        WindowCommands()
        HelpCommands()
    }
}

// MARK: - File

struct FileCommands: Commands {
    let app: AppModel
    private var recents: RecentDocuments { .shared }

    var body: some Commands {
        let s = commandTarget()
        let facts = s?.shell.menuFacts ?? MenuFacts()
        CommandGroup(replacing: .newItem) {
            Button("New…") { ShellModel.shared.presentNewDocument(app: app) }
                .keyboardShortcut("n")
            Button("Open…") { DocumentActions.showOpenPanel(app: app) }
                .keyboardShortcut("o")
            Menu("Open Recent") {
                ForEach(recents.urls, id: \.self) { url in
                    Button(url.lastPathComponent) { DocumentActions.open(url, app: app) }
                }
                Divider()
                Button("Clear Menu") { recents.clear() }.disabled(recents.urls.isEmpty)
            }
        }
        CommandGroup(replacing: .saveItem) {
            Button("Close") { NSApp.keyWindow?.performClose(nil) }
                .keyboardShortcut("w")
            Button("Close All") { DocumentActions.closeAll() }
                .keyboardShortcut("w", modifiers: [.command, .option])
                .disabled(app.sessions.isEmpty)
            Divider()
            Button("Save") { if let s { DocumentActions.save(s, completion: nil) } }
                .keyboardShortcut("s")
                .unavailable(because: s == nil ? "Open a document first." : nil)
            Button("Save As…") { if let s { DocumentActions.saveAs(s) } }
                .keyboardShortcut("S", modifiers: [.command, .shift])
                .unavailable(because: s == nil ? "Open a document first." : nil)
            Button("Revert") { if let s { DocumentActions.revert(s) } }
                .unavailable(because: s == nil ? "Open a document first."
                    : !facts.hasFile ? "The document hasn't been saved yet." : !facts.isDirty ? "There are no unsaved changes." : nil)
            Divider()
            Button("Place…") { if let s { DocumentActions.showPlacePanel(s) } }
                .keyboardShortcut("P", modifiers: [.command, .shift])
                .unavailable(because: s == nil ? "Open a document first." : nil)
        }
        CommandGroup(replacing: .importExport) {
            Menu("Export") {
                Button("Export As…") { s?.dialog = .export(.png) }
                    .keyboardShortcut("e", modifiers: [.command, .option])
                Divider()
                ForEach(DocumentFormat.exportable, id: \.self) { format in
                    Button("\(format.title)…") { s?.dialog = .export(format) }
                }
            }
            .unavailable(because: s == nil ? "Open a document first." : nil)
            Divider()
            Button("Document Setup…") { s?.dialog = .documentSetup }
                .keyboardShortcut("p", modifiers: [.command, .option])
                .unavailable(because: s == nil ? "Open a document first." : nil)
            Menu("Document Color Mode") {
                ForEach(DocumentColorMode.allCases, id: \.self) { mode in
                    Toggle(mode == .cmyk ? "CMYK Color" : "RGB Color",
                           isOn: Binding(get: { facts.colorMode == mode && s != nil },
                                         set: { on in if on, let s { s.convertColorMode(to: mode) } }))
                }
            }
            .unavailable(because: s == nil ? "Open a document first." : nil)
        }
        CommandGroup(replacing: .appInfo) {
            Button("About Vecta") { AppIcon.showAboutPanel() }
        }
        CommandGroup(replacing: .printItem) {}
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { s?.dialog = .preferences }
                .keyboardShortcut(",")
                .unavailable(because: s == nil ? "Open a document to change its settings." : nil)
        }
    }
}

// MARK: - Edit

struct EditCommands: Commands {
    var body: some Commands {
        let s = commandTarget()
        let facts = s?.shell.menuFacts ?? MenuFacts()
        CommandGroup(replacing: .undoRedo) {
            Button("Undo") { if !sendToTextInput(Selector(("undo:"))) { s?.undo() } }
                .keyboardShortcut("z")
                .disabled(s == nil || (!facts.canUndo && !facts.isEditingText))
            Button("Redo") { if !sendToTextInput(Selector(("redo:"))) { s?.redo() } }
                .keyboardShortcut("Z", modifiers: [.command, .shift])
                .disabled(s == nil || (!facts.canRedo && !facts.isEditingText))
        }
        CommandGroup(replacing: .pasteboard) {
            Button("Cut") { if !sendToTextInput(#selector(NSText.cut(_:))) { s?.cutSelection() } }
                .keyboardShortcut("x")
                .unavailable(because: facts.isEditingText ? nil : facts.reason(.delete))
            Button("Copy") { if !sendToTextInput(#selector(NSText.copy(_:))) { s?.copySelection() } }
                .keyboardShortcut("c")
                .unavailable(because: facts.isEditingText ? nil : facts.reason(.duplicate))
            Button("Paste") { if !sendToTextInput(#selector(NSText.paste(_:))) { s?.paste(.paste) } }
                .keyboardShortcut("v")
                .disabled(s == nil)
            Button("Paste in Front") { s?.paste(.front) }
                .keyboardShortcut("f")
                .disabled(s == nil || facts.isEditingText)
            Button("Paste in Back") { s?.paste(.back) }
                .keyboardShortcut("b")
                .disabled(s == nil || facts.isEditingText)
            Button("Paste in Place") { s?.paste(.inPlace) }
                .keyboardShortcut("V", modifiers: [.command, .shift])
                .disabled(s == nil || facts.isEditingText)
            Button("Delete") { runCommand(.delete, on: s) }
                .unavailable(because: facts.reason(.delete))
            Button("Duplicate") { runCommand(.duplicate, on: s) }
                .unavailable(because: facts.reason(.duplicate))
        }
        CommandGroup(after: .pasteboard) {
            Divider()
            Menu("Edit Colors") {
                Button("Convert to CMYK") { s?.convertColorMode(to: .cmyk) }
                    .unavailable(because: facts.convertReason(to: .cmyk))
                Button("Convert to RGB") { s?.convertColorMode(to: .rgb) }
                    .unavailable(because: facts.convertReason(to: .rgb))
            }
            .unavailable(because: s == nil ? "Open a document first." : nil)
            Button("Assign Profile…") { s?.dialog = .documentSetup }
                .unavailable(because: s == nil ? "Open a document first." : nil)
        }
    }
}
