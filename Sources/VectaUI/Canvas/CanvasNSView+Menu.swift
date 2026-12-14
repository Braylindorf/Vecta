// The canvas context menu and drag and drop of images, SVG and PDF files (or image data) onto the canvas.
import AppKit
import UniformTypeIdentifiers
import VectaCore
import VectaIO
import VectaTools

/// Runs a closure for a menu item built in code. The item holds it as its represented object (targets are weak).
final class MenuAction: NSObject {
    private let handler: () -> Void
    init(_ handler: @escaping () -> Void) { self.handler = handler }
    @objc func run(_ sender: Any?) { handler() }
}

/// A context-menu item that runs `handler`; disabled with `enabledReason` as its tooltip when given.
@MainActor
func ClosureMenuItem(_ title: String, enabledReason: String? = nil, handler: @escaping () -> Void) -> NSMenuItem {
    let action = MenuAction(handler)
    let item = NSMenuItem(title: title, action: #selector(MenuAction.run(_:)), keyEquivalent: "")
    item.target = action
    item.representedObject = action
    item.isEnabled = enabledReason == nil
    item.toolTip = enabledReason
    return item
}

extension CanvasNSView {
    override public func menu(for event: NSEvent) -> NSMenu? {
        let p = convert(event.locationInWindow, from: nil)
        selectObject(atView: p)
        return contextMenu()
    }

    /// Right-clicking an unselected object selects it, so the menu acts on what's under the pointer.
    private func selectObject(atView p: CGPoint) {
        let d = session.viewport.viewToDocument(p, viewSize: bounds.size)
        let options = HitOptions(tolerance: CanvasStyle.pickTolerance / session.viewport.zoom, isolatedGroup: session.isolatedGroup)
        guard let hit = session.document.hitTest(d, options: options), !session.selection.contains(hit) else { return }
        session.endPendingToolEdits()
        session.selection = Selection(nodes: [hit])
    }

    /// The menu for the current selection, with the same availability as the menu bar.
    func contextMenu() -> NSMenu {
        let s = session
        let menu = NSMenu(title: "Canvas")
        menu.autoenablesItems = false
        let reason: (EditCommand) -> String? = { s.availability(of: $0).enabled ? nil : (s.availability(of: $0).reason ?? "Not available.") }
        func command(_ c: EditCommand, _ title: String? = nil) -> NSMenuItem {
            ClosureMenuItem(title ?? c.title, enabledReason: reason(c)) { runCommand(c, on: s) }
        }
        func dialog(_ title: String, _ d: DialogRequest, gate: EditCommand) -> NSMenuItem {
            ClosureMenuItem(title, enabledReason: reason(gate)) { s.dialog = d }
        }
        let titles = UndoMenuTitles.titles(for: s)
        menu.addItem(ClosureMenuItem(titles.undo, enabledReason: s.canUndo ? nil : "There is nothing to undo.") { s.undo() })
        menu.addItem(ClosureMenuItem(titles.redo, enabledReason: s.canRedo ? nil : "There is nothing to redo.") { s.redo() })
        menu.addItem(.separator())
        let nothing = s.selection.isEmpty ? "Select an object first." : nil
        menu.addItem(ClosureMenuItem("Cut", enabledReason: nothing) { s.cutSelection() })
        menu.addItem(ClosureMenuItem("Copy", enabledReason: nothing) { s.copySelection() })
        menu.addItem(ClosureMenuItem("Paste") { s.paste(.paste) })
        menu.addItem(ClosureMenuItem("Paste in Place") { s.paste(.inPlace) })
        menu.addItem(.separator())
        menu.addItem(command(.group))
        menu.addItem(command(.ungroup))
        let arrange = NSMenu(title: "Arrange")
        for c in [EditCommand.bringToFront, .bringForward, .sendBackward, .sendToBack] { arrange.addItem(command(c)) }
        let arrangeItem = NSMenuItem(title: "Arrange", action: nil, keyEquivalent: "")
        arrangeItem.submenu = arrange
        menu.addItem(arrangeItem)
        let transform = NSMenu(title: "Transform")
        transform.addItem(command(.transformAgain))
        transform.addItem(dialog("Move…", .move, gate: .move(dx: 0, dy: 0, copy: false)))
        transform.addItem(dialog("Rotate…", .rotate, gate: .rotate(degrees: 0, pivot: nil, copy: false)))
        transform.addItem(dialog("Reflect…", .reflect, gate: .reflect(.vertical, pivot: nil, copy: false)))
        transform.addItem(dialog("Scale…", .scale, gate: .scale(x: 1, y: 1, pivot: nil, copy: false)))
        transform.addItem(dialog("Shear…", .shear, gate: .shear(degrees: 0, axis: .horizontal, pivot: nil, copy: false)))
        let transformItem = NSMenuItem(title: "Transform", action: nil, keyEquivalent: "")
        transformItem.submenu = transform
        menu.addItem(transformItem)
        menu.addItem(.separator())
        menu.addItem(command(.makeClippingMask))
        menu.addItem(command(.releaseClippingMask))
        menu.addItem(command(.makeCompoundPath))
        menu.addItem(command(.releaseCompoundPath))
        menu.addItem(command(.createOutlines))
        menu.addItem(.separator())
        menu.addItem(command(.lock))
        menu.addItem(command(.hide))
        menu.addItem(command(.unlockAll))
        menu.addItem(command(.showAll))
        menu.addItem(.separator())
        menu.addItem(command(.selectAll))
        menu.addItem(command(.deselect))
        return menu
    }
}

// MARK: - Drag and drop

/// What the canvas accepts from Finder and other apps.
@MainActor
enum CanvasDrop {
    static let acceptedTypes: [NSPasteboard.PasteboardType] = [.fileURL, .png, .tiff, .svgImage, .pdf]

    /// File URLs among the dragged items that Place can bring in.
    static func placeableURLs(_ pasteboard: NSPasteboard) -> [URL] {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.filter { url in
            if let format = DocumentFormat(url: url) { return DocumentFormat.openable.contains(format) || DocumentFormat.placeable.contains(format) }
            return UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true
        }
    }

    /// Dragged data from another app (an image or vector clip), when there are no files.
    static func hasData(_ pasteboard: NSPasteboard) -> Bool {
        pasteboard.availableType(from: [.png, .tiff, .svgImage, .pdf]) != nil
    }
}

extension CanvasNSView {
    override public func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let pb = sender.draggingPasteboard
        return !CanvasDrop.placeableURLs(pb).isEmpty || CanvasDrop.hasData(pb) ? .copy : []
    }

    override public func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let pb = sender.draggingPasteboard
        let p = convert(sender.draggingLocation, from: nil)
        let point = session.viewport.viewToDocument(p, viewSize: bounds.size)
        let urls = CanvasDrop.placeableURLs(pb)
        window?.makeKeyAndOrderFront(nil)
        if !urls.isEmpty {
            session.place(urls, at: point)
            return true
        }
        if case .artwork(let artwork)? = EditorSession.clipboardContent(in: pb) {
            return !session.insert(artwork, mode: .centered(point), actionName: "Place").isEmpty
        }
        return false
    }
}
