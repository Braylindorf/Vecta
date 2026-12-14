// View, Window and Help menus.
import AppKit
import SwiftUI
import VectaCore
import VectaTools

struct ViewCommands: Commands {
    var body: some Commands {
        let s = commandTarget()
        let none = s == nil ? "Open a document first." : nil
        // SwiftUI's own View menu sits after Edit; Illustrator's comes after Select. Our View menu is a
        // CommandMenu, and `MainMenuOrder` hides the emptied system one.
        CommandGroup(replacing: .toolbar) {}
        CommandGroup(replacing: .sidebar) {}
        CommandMenu("View") {
            Button(s?.outlineMode == true ? "Preview" : "Outline") { s?.toggleOutlineMode() }
                .keyboardShortcut("y")
                .unavailable(because: none)
            Divider()
            Toggle("Proof Colors", isOn: binding(s, \.proofColors))
                .unavailable(because: none)
            Divider()
            Button("Zoom In") { s?.zoomIn() }.keyboardShortcut("=").unavailable(because: none)
            Button("Zoom Out") { s?.zoomOut() }.keyboardShortcut("-").unavailable(because: none)
            Button("Fit Artboard in Window") { s?.fitArtboardInWindow() }.keyboardShortcut("0").unavailable(because: none)
            Button("Fit All in Window") { s?.fitAllInWindow() }.keyboardShortcut("0", modifiers: [.command, .option]).unavailable(because: none)
            Button("Actual Size") { s?.actualSize() }.keyboardShortcut("1").unavailable(because: none)
            Divider()
            Toggle("Bounding Box", isOn: binding(s, \.options.showBoundingBox))
                .keyboardShortcut("B", modifiers: [.command, .shift])
                .unavailable(because: none)
            Toggle("Rulers", isOn: binding(s, \.showRulers))
                .keyboardShortcut("r")
                .unavailable(because: none)
            Menu("Guides") {
                Toggle("Show Guides", isOn: binding(s, \.showGuides)).keyboardShortcut(";")
                Toggle("Lock Guides", isOn: Binding(get: { s?.shell.guidesLocked ?? false }, set: { s?.shell.guidesLocked = $0 }))
                    .keyboardShortcut(";", modifiers: [.command, .option])
                Button("Clear Guides") { s?.clearGuides() }
                    .unavailable(because: (s?.shell.menuFacts.guideCount ?? 0) == 0 ? "There are no guides." : nil)
            }
            .unavailable(because: none)
            Toggle("Smart Guides", isOn: binding(s, \.options.smartGuides))
                .keyboardShortcut("u")
                .unavailable(because: none)
            Toggle("Grid", isOn: binding(s, \.showGrid))
                .keyboardShortcut("'")
                .unavailable(because: none)
            Toggle("Snap to Grid", isOn: binding(s, \.options.snapToGrid))
                .keyboardShortcut("'", modifiers: [.command, .shift])
                .unavailable(because: none)
            Toggle("Snap to Point", isOn: binding(s, \.options.snapToPoint))
                .keyboardShortcut("'", modifiers: [.command, .option])
                .unavailable(because: none)
            Divider()
            Toggle("Performance HUD", isOn: Binding(get: { ShellModel.shared.showsPerformanceHUD },
                                                     set: { ShellModel.shared.showsPerformanceHUD = $0 }))
            Divider()
            Button("Show Tab Bar") { NSApp.keyWindow?.toggleTabBar(nil) }.unavailable(because: none)
            Button("Enter Full Screen") { NSApp.keyWindow?.toggleFullScreen(nil) }
                .keyboardShortcut("f", modifiers: [.command, .control])
                .unavailable(because: none)
        }
    }

    private func binding(_ s: EditorSession?, _ keyPath: ReferenceWritableKeyPath<EditorSession, Bool>) -> Binding<Bool> {
        Binding(get: { s?[keyPath: keyPath] ?? false }, set: { s?[keyPath: keyPath] = $0 })
    }
}

// MARK: - Window

struct WindowCommands: Commands {
    private var layout: WorkspaceLayout { .shared }

    /// Illustrator's panel shortcuts.
    static func shortcut(_ panel: PanelID) -> (KeyEquivalent, EventModifiers)? {
        switch panel {
        case .layers: (FunctionKey.key(NSF7FunctionKey), [])
        case .color: (FunctionKey.key(NSF6FunctionKey), [])
        case .appearance: (FunctionKey.key(NSF6FunctionKey), .shift)
        case .align: (FunctionKey.key(NSF7FunctionKey), .shift)
        case .transform: (FunctionKey.key(NSF8FunctionKey), .shift)
        case .gradient: (FunctionKey.key(NSF9FunctionKey), .command)
        case .stroke: (FunctionKey.key(NSF10FunctionKey), .command)
        case .pathfinder: (FunctionKey.key(NSF9FunctionKey), [.command, .shift])
        case .character: ("t", .command)
        case .properties, .artboards, .swatches, .history: nil
        }
    }

    var body: some Commands {
        let s = commandTarget()
        CommandGroup(before: .windowList) {
            ForEach(PanelID.allCases.sorted { $0.title < $1.title }) { p in
                let toggle = Toggle(p.title, isOn: Binding(get: { layout.isVisible(p) }, set: { _ in
                    layout.toggle(p)
                    if layout.isVisible(p) { s?.shell.panelsHidden = false; s?.shell.dockHidden = false }
                }))
                if let (key, modifiers) = Self.shortcut(p) { toggle.keyboardShortcut(key, modifiers: modifiers) } else { toggle }
            }
            Divider()
            Button(s?.shell.panelsHidden == true ? "Show Panels" : "Hide Panels") { s?.shell.panelsHidden.toggle() }
                .disabled(s == nil)
            Button("Reset Workspace") {
                layout.reset()
                s?.shell.panelsHidden = false
                s?.shell.dockHidden = false
            }
            Divider()
        }
    }
}

// MARK: - Help

struct HelpCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .help) {
            Button("Keyboard Shortcuts") { openWindow(id: SceneID.shortcuts) }
                .keyboardShortcut("/", modifiers: [.command, .option, .shift])
        }
    }
}
