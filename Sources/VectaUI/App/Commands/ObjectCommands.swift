// Object, Type and Select menus.
import AppKit
import SwiftUI
import VectaCore
import VectaTools

/// A menu item that runs an `EditCommand`, disabled with its reason when the selection can't take it.
struct CommandItem: View {
    let title: String
    let command: EditCommand
    let session: EditorSession?
    let facts: MenuFacts

    init(_ command: EditCommand, _ session: EditorSession?, _ facts: MenuFacts) {
        self.init(command.title, command, session, facts)
    }

    init(_ title: String, _ command: EditCommand, _ session: EditorSession?, _ facts: MenuFacts) {
        self.title = title
        self.command = command
        self.session = session
        self.facts = facts
    }

    var body: some View {
        Button(title) { runCommand(command, on: session) }
            .unavailable(because: facts.reason(command))
    }
}

/// A menu item that opens a dialog when the selection can take the command behind it.
struct DialogItem: View {
    let title: String
    let dialog: DialogRequest
    let gate: EditCommand
    let session: EditorSession?
    let facts: MenuFacts

    var body: some View {
        Button(title) { session?.dialog = dialog }
            .unavailable(because: facts.reason(gate))
    }
}

// MARK: - Object

struct ObjectCommands: Commands {
    var body: some Commands {
        let s = commandTarget()
        let f = s?.shell.menuFacts ?? MenuFacts()
        CommandMenu("Object") {
            Menu("Transform") {
                CommandItem("Transform Again", .transformAgain, s, f).keyboardShortcut("d")
                Divider()
                DialogItem(title: "Move…", dialog: .move, gate: .move(dx: 0, dy: 0, copy: false), session: s, facts: f)
                    .keyboardShortcut("M", modifiers: [.command, .shift])
                DialogItem(title: "Rotate…", dialog: .rotate, gate: .rotate(degrees: 0, pivot: nil, copy: false), session: s, facts: f)
                DialogItem(title: "Reflect…", dialog: .reflect, gate: .reflect(.vertical, pivot: nil, copy: false), session: s, facts: f)
                DialogItem(title: "Scale…", dialog: .scale, gate: .scale(x: 1, y: 1, pivot: nil, copy: false), session: s, facts: f)
                DialogItem(title: "Shear…", dialog: .shear, gate: .shear(degrees: 0, axis: .horizontal, pivot: nil, copy: false), session: s, facts: f)
            }
            Menu("Arrange") {
                CommandItem(.bringToFront, s, f).keyboardShortcut("]", modifiers: [.command, .shift])
                CommandItem(.bringForward, s, f).keyboardShortcut("]")
                CommandItem(.sendBackward, s, f).keyboardShortcut("[")
                CommandItem(.sendToBack, s, f).keyboardShortcut("[", modifiers: [.command, .shift])
            }
            Divider()
            CommandItem(.group, s, f).keyboardShortcut("g")
            CommandItem(.ungroup, s, f).keyboardShortcut("G", modifiers: [.command, .shift])
            Menu("Lock") {
                CommandItem("Selection", .lock, s, f).keyboardShortcut("2")
            }
            CommandItem(.unlockAll, s, f).keyboardShortcut("2", modifiers: [.command, .option])
            Menu("Hide") {
                CommandItem("Selection", .hide, s, f).keyboardShortcut("3")
            }
            CommandItem(.showAll, s, f).keyboardShortcut("3", modifiers: [.command, .option])
            Divider()
            CommandItem("Expand", .expand, s, f)
            Divider()
            Menu("Path") {
                CommandItem(.join, s, f).keyboardShortcut("j")
                CommandItem(.average, s, f).keyboardShortcut("j", modifiers: [.command, .option])
                Divider()
                CommandItem(.outlineStroke, s, f)
                DialogItem(title: "Offset Path…", dialog: .offsetPath, gate: .offsetPath(distance: 1, join: .miter, miterLimit: 4), session: s, facts: f)
                CommandItem(.reversePath, s, f)
                Divider()
                DialogItem(title: "Simplify…", dialog: .simplify, gate: .simplify(tolerance: 1), session: s, facts: f)
                CommandItem(.addAnchorPoints, s, f)
                CommandItem("Clean Up", .cleanUp, s, f)
            }
            Menu("Pathfinder") {
                ForEach(PathfinderOperation.allCases, id: \.self) { op in
                    CommandItem(.pathfinder(op), s, f)
                    if op == .exclude { Divider() }
                }
            }
            Divider()
            Menu("Clipping Mask") {
                CommandItem("Make", .makeClippingMask, s, f).keyboardShortcut("7")
                CommandItem("Release", .releaseClippingMask, s, f).keyboardShortcut("7", modifiers: [.command, .option])
            }
            Menu("Compound Path") {
                CommandItem("Make", .makeCompoundPath, s, f).keyboardShortcut("8")
                CommandItem("Release", .releaseCompoundPath, s, f).keyboardShortcut("8", modifiers: [.command, .option, .shift])
            }
            Menu("Artboards") {
                Button("Fit to Artwork Bounds") { s?.fitArtboardToArtwork() }
                    .unavailable(because: s == nil ? "Open a document first." : (f.artboardCount == 0 ? "The document has no artboards." : nil))
                Button("Fit to Selected Art") { s?.fitArtboardToSelection() }
                    .unavailable(because: s == nil ? "Open a document first."
                        : f.artboardCount == 0 ? "The document has no artboards." : f.hasSelection ? nil : "Select some artwork first.")
                Divider()
                Button("Artboard Options…") {
                    if let s, s.document.artboards.indices.contains(s.shell.currentArtboard) {
                        s.dialog = .artboardOptions(s.document.artboards[s.shell.currentArtboard].id)
                    }
                }
                .unavailable(because: s == nil ? "Open a document first." : (f.artboardCount == 0 ? "The document has no artboards." : nil))
            }
        }
    }
}

// MARK: - Type

struct TypeCommands: Commands {
    var body: some Commands {
        let s = commandTarget()
        let f = s?.shell.menuFacts ?? MenuFacts()
        let textReason: String? = s == nil ? "Open a document first."
            : (f.isEditingText || f.selectionHasText) ? nil : "Select a text object or click into text first."
        CommandMenu("Type") {
            Menu("Size") {
                Button("Increase") { s?.changeFontSize(by: 2) }
                    .keyboardShortcut(".", modifiers: [.command, .shift])
                Button("Decrease") { s?.changeFontSize(by: -2) }
                    .keyboardShortcut(",", modifiers: [.command, .shift])
            }
            .unavailable(because: textReason)
            Menu("Alignment") {
                Button("Align Left") { s?.setTextAlignment(.left) }.keyboardShortcut("L", modifiers: [.command, .shift])
                Button("Align Center") { s?.setTextAlignment(.center) }.keyboardShortcut("C", modifiers: [.command, .shift])
                Button("Align Right") { s?.setTextAlignment(.right) }.keyboardShortcut("R", modifiers: [.command, .shift])
                Button("Justify") { s?.setTextAlignment(.justified) }.keyboardShortcut("J", modifiers: [.command, .shift])
            }
            .unavailable(because: textReason)
            Divider()
            CommandItem(.createOutlines, s, f).keyboardShortcut("O", modifiers: [.command, .shift])
        }
    }
}

// MARK: - Select

struct SelectCommands: Commands {
    var body: some Commands {
        let s = commandTarget()
        let f = s?.shell.menuFacts ?? MenuFacts()
        CommandMenu("Select") {
            Button("All") { if !sendToTextInput(#selector(NSText.selectAll(_:))) { runCommand(.selectAll, on: s) } }
                .keyboardShortcut("a")
                .disabled(s == nil && !TextEditingKeys.textInputHasFocus)
            CommandItem("Deselect", .deselect, s, f).keyboardShortcut("A", modifiers: [.command, .shift])
            CommandItem("Inverse", .selectInverse, s, f)
            Divider()
            Menu("Same") {
                CommandItem("Fill Color", .selectSameFill, s, f)
                CommandItem("Stroke Color", .selectSameStroke, s, f)
                CommandItem("Appearance", .selectSameAppearance, s, f)
            }
        }
    }
}
