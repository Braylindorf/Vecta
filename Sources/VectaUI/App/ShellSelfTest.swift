// Debug-only scripted walkthrough of the assembled app, run with `scripts/selftest.sh` (or by hand:
// `VECTA_SELFTEST=<dir> VECTA_DRAW_OCCLUDED=1 build/Vecta.app/Contents/MacOS/Vecta` on a debug bundle).
//
// It uses Vecta the way a person would, inside the process: menu key equivalents and menu items, canvas keys,
// pointer gestures delivered to the canvas as NSEvents (`CanvasEventDriver`), inline typing, and the file
// actions. Part one checks the shell (menus, focus, panels, text editing, saving, the close guard); part two
// draws, transforms, edits, styles and undoes artwork with the real tools (ShellSelfTest+HandsOn.swift); part
// three opens, exports, saves and reopens files (ShellSelfTest+Files.swift).
//
// It logs `PASS`/`FAIL` lines to <dir>/selftest.log and `SNAP <name> <windowNumber>` lines for
// `screencapture -l`, waiting after each so the capture lands, then quits. It never activates the app over
// other apps, and never writes the user's defaults or Recent Documents.
#if DEBUG
import AppKit
import VectaCore
import VectaIO
import VectaTools

@MainActor
final class ShellSelfTest {
    static let clipboard = NSPasteboard.withUniqueName()
    let dir: URL
    let app = AppModel.shared
    private var log = ""
    private var failures = 0

    static func startIfRequested() {
        guard let path = ProcessInfo.processInfo.environment["VECTA_SELFTEST"] else { return }
        let test = ShellSelfTest(dir: URL(fileURLWithPath: path))
        Task { await test.run() }
    }

    private init(dir: URL) {
        self.dir = dir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    func write(_ line: String) {
        log += line + "\n"
        try? log.write(to: dir.appendingPathComponent("selftest.log"), atomically: true, encoding: .utf8)
    }
    func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
        if !ok { failures += 1 }
        write("\(ok ? "PASS" : "FAIL") \(name)\(ok ? "" : " — " + detail())")
    }
    func snap(_ name: String, _ w: NSWindow?) async {
        guard let w else { write("SKIP snap \(name) (no window)"); return }
        w.displayIfNeeded()
        await wait(0.4)
        write("SNAP \(name) \(w.windowNumber)")
        await wait(1.5)
    }
    /// Opens Document Setup, captures its sheet (Document Color and its conversion status) and closes it.
    func documentSetup(_ session: EditorSession, _ w: NSWindow, _ name: String) async {
        session.dialog = .documentSetup
        let shown = await waitFor(3) { w.attachedSheet != nil }
        check("Document Setup opens as a sheet (\(name))", shown)
        check("Document Color names the conversion engine", ConversionStatus.line(for: session.document.colorSettings)?.value == "Vecta engine")
        await snap(name, w.attachedSheet)
        session.dialog = nil
        _ = await waitFor(3) { w.attachedSheet == nil }
        await wait(0.3)
    }
    func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }

    func keyEquivalent(_ chars: String, _ mods: NSEvent.ModifierFlags = .command, in w: NSWindow) -> Bool {
        guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: w.windowNumber, context: nil, characters: chars,
                                       charactersIgnoringModifiers: chars, isARepeat: false,
                                       keyCode: Self.keyCodes[chars] ?? 0) else { return false }
        MenuRefresher.refreshIfNeeded()
        return NSApp.mainMenu?.performKeyEquivalent(with: e) ?? false
    }

    /// Post only to this process. An inactive window may take several main-loop
    /// turns to handle the event, so wait for the specific effect before continuing.
    func realKey(_ code: UInt16, _ flags: CGEventFlags, until effect: () -> Bool) async -> Bool {
        let source = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { continue }
            e.flags = flags
            e.postToPid(getpid())
        }
        return await waitFor(5, effect)
    }

    /// Polls `condition` every 0.1 s for up to `seconds`. Returns whether it became true.
    func waitFor(_ seconds: Double, _ condition: () -> Bool) async -> Bool {
        for _ in 0..<Int(seconds * 10) {
            if condition() { return true }
            await wait(0.1)
        }
        return condition()
    }

    /// ANSI key codes for the characters the walkthrough types (menus match on the physical key too).
    private static let keyCodes: [String: UInt16] = ["a": 0, "g": 5, "G": 5, "z": 6, "c": 8, "v": 9, "r": 15, "y": 16, "'": 39, "=": 24, "0": 29]

    func canvasKey(_ chars: String, code: UInt16, _ mods: NSEvent.ModifierFlags = [], type: NSEvent.EventType = .keyDown,
                           in w: NSWindow, canvas: CanvasNSView) -> Bool {
        guard let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: w.windowNumber, context: nil, characters: chars,
                                       charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) else { return false }
        return canvas.handleKey(e)
    }

    func findCanvas(_ v: NSView?) -> CanvasNSView? {
        guard let v else { return nil }
        if let c = v as? CanvasNSView { return c }
        for s in v.subviews { if let c = findCanvas(s) { return c } }
        return nil
    }

    func menuItem(_ menu: String, _ title: String) -> NSMenuItem? {
        NSApp.mainMenu?.items.first { $0.title == menu }?.submenu?.items.first { $0.title == title }
    }

    /// Chooses a menu item by its path ("File", "Document Color Mode", "CMYK Color"), as clicking it would.
    /// Returns false when the item is missing or disabled.
    @discardableResult
    func choose(_ path: String...) -> Bool {
        MenuRefresher.refreshIfNeeded()
        MenuRefresher.refreshNow()
        var menu = NSApp.mainMenu
        for (i, title) in path.enumerated() {
            guard let m = menu else { return false }
            m.delegate?.menuNeedsUpdate?(m)
            m.update()
            guard let index = m.items.firstIndex(where: { $0.title == title && !$0.isHidden }) else {
                write("INFO menu item “\(title)” not found in “\(m.title)”: \(m.items.map(\.title).filter { !$0.isEmpty })")
                return false
            }
            let item = m.items[index]
            if i == path.count - 1 {
                guard item.isEnabled else { write("INFO menu item “\(title)” is disabled: \(item.toolTip ?? "")"); return false }
                m.performActionForItem(at: index)
                return true
            }
            menu = item.submenu
        }
        return false
    }

    /// The state (on/off) a menu item shows.
    func menuState(_ path: String...) -> NSControl.StateValue? {
        var menu = NSApp.mainMenu
        for (i, title) in path.enumerated() {
            guard let m = menu else { return nil }
            m.delegate?.menuNeedsUpdate?(m)
            m.update()
            guard let item = m.items.first(where: { $0.title == title && !$0.isHidden }) else { return nil }
            if i == path.count - 1 { return item.state }
            menu = item.submenu
        }
        return nil
    }

    // MARK: The walkthrough

    private func run() async {
        // Nothing this run does may change the user's settings or recent documents.
        ShellModel.shared.persists = false
        RecentDocuments.shared = RecentDocuments(defaults: MemorySettingsStore(), mirrorsToSystem: false)
        ToolPreferences.shared = ToolPreferences(defaults: MemorySettingsStore())
        DocumentTemplates.shared = DocumentTemplates(defaults: MemorySettingsStore())
        // A first launch after a rebuild can take a few seconds to show its scenes.
        _ = await waitFor(10) { NSApp.windows.contains { $0.isVisible && $0.title == "Welcome to Vecta" } && AppModel.shared.openWindow != nil }
        await wait(0.5)
        // The app is not activated: the canvas draws while covered (VECTA_DRAW_OCCLUDED) and captures are by
        // window, so the person at the Mac keeps their frontmost app.
        let start = NSApp.windows.first { $0.isVisible && $0.title == "Welcome to Vecta" }
        check("start window shows at launch", start != nil,
              "windows: " + NSApp.windows.map { "“\($0.title)” visible \($0.isVisible) \(type(of: $0))" }.joined(separator: "; ")
                + ", hooks \(AppModel.shared.openWindow != nil), active \(NSApp.isActive)")
        await snap("start", start)

        // A document with artwork on two artboards.
        var doc = Document(size: CGSize(width: 800, height: 600))
        doc.artboards.append(Artboard(name: "Back Cover", frame: CGRect(x: 900, y: 0, width: 400, height: 600)))
        let r = Node.path(.roundedRect(CGRect(x: 80, y: 80, width: 260, height: 180), radii: [24, 24, 24, 24]),
                          appearance: Appearance(fill: .solid(RGBAColor(hex: 0x2F63C7)), stroke: Stroke(.solid(.black), width: 2)))
        let c = Node.path(.ellipse(in: CGRect(x: 380, y: 200, width: 240, height: 240)),
                          appearance: Appearance(fill: .solid(RGBAColor(hex: 0xF28C28))))
        let t = Node(content: .text(TextContent("Vecta", style: CharacterStyle(fontName: "HelveticaNeue-Bold", size: 72),
                                                at: CGPoint(x: 90, y: 420))), appearance: Appearance(fill: .solid(.black)))
        doc.layers[0].children = [r, c, t]
        let session = DocumentActions.create(doc, name: "Self Test")
        _ = await waitFor(5) { SessionWindows.shared.window(for: session).flatMap { self.findCanvas($0.contentView) } != nil }
        await wait(0.5)
        guard let w = SessionWindows.shared.window(for: session), let canvas = findCanvas(w.contentView) else {
            check("document window opens", false, "no window")
            return finish()
        }
        w.makeKeyAndOrderFront(nil)
        w.orderFrontRegardless()
        await wait(0.5)
        // Another app may hold focus while this runs: the menus act on the last main document window anyway.
        CanvasNSView.selfTestIgnoresKeyWindow = true
        write("INFO window is key: \(w.isKeyWindow), active session set: \(app.activeSession === session)")
        app.activeSession = session
        await wait(0.3)
        check("document window title shows name, zoom and mode", w.title.hasPrefix("Self Test @ ") && w.title.hasSuffix("% (RGB/Preview)"),
              w.title)
        check("start window closes when a document opens", !(start?.isVisible ?? false))
        check("keyboard focus rests on the canvas", w.firstResponder === canvas, String(describing: w.firstResponder))
        check("canvas drew a frame", canvas.framesDrawn > 0 || !w.occlusionState.contains(.visible),
              "visible \(w.occlusionState.contains(.visible))")
        await snap("document-dark", w)
        await documentSetup(session, w, "document-setup-dark")

        // Menus through their key equivalents.
        check("⌘A selects all", keyEquivalent("a", in: w) && session.selection.count == 3, "\(session.selection.count)")
        await wait(0.2)
        check("⌘G groups", keyEquivalent("g", in: w) && session.document.layers[0].children.count == 1)
        await wait(0.2)
        check("Undo names the action", menuItem("Edit", "Undo Group") != nil,
              NSApp.mainMenu?.items.first { $0.title == "Edit" }?.submenu?.items.first?.title ?? "")
        let groupID = session.history.current.id
        let ungrouped = await realKey(5, [.maskCommand, .maskShift]) {
            session.history.current.id != groupID && session.document.layers[0].children.count == 3
        }
        check("⇧⌘G ungroups (real key)", ungrouped,
              "\(session.document.layers[0].children.count) — \(session.undoName ?? "")")
        let restored = await realKey(6, .maskCommand) { session.history.current.id == groupID && session.canRedo }
        check("⌘Z undoes the ungroup (real key)", ungrouped && restored && session.document.layers[0].children.count == 1)
        check("⌘Z undoes", keyEquivalent("z", in: w) && session.document.layers[0].children.count == 3)
        await wait(0.2)
        check("Copy uses a private pasteboard", NSPasteboard.vectaClipboard.name == Self.clipboard.name && Self.clipboard.name != .general)
        check("⌘C ⌘V pastes a copy", keyEquivalent("c", in: w) && Self.clipboard.data(forType: .vectaFragment) != nil
              && keyEquivalent("v", in: w) && session.document.layers[0].children.count == 6,
              "\(session.document.layers[0].children.count)")
        await wait(0.2)
        check("⌘R shows rulers (real key)", await realKey(15, .maskCommand) { session.showRulers })
        let handledGrid = keyEquivalent("'", in: w)
        await wait(0.5)
        check("⌘' shows the grid", handledGrid && session.showGrid)
        let zoom = session.viewport.zoom
        check("⌘= zooms in", keyEquivalent("=", in: w))
        await wait(0.5)
        check("zoom changed", session.viewport.zoom > zoom, "\(session.viewport.zoom)")
        check("⌘0 fits the artboard", keyEquivalent("0", in: w))
        await wait(0.5)
        session.addGuide(.vertical, at: 400)
        session.addGuide(.horizontal, at: 300)
        await snap("rulers-grid-guides", w)

        // Canvas keys.
        check("Tab hides the panels", canvasKey("\t", code: KeyCode.tab, in: w, canvas: canvas) && session.shell.panelsHidden)
        await wait(0.3)
        await snap("panels-hidden", w)
        _ = canvasKey("\t", code: KeyCode.tab, in: w, canvas: canvas)
        check("Space holds the Hand", canvasKey(" ", code: KeyCode.space, in: w, canvas: canvas) && canvas.spaceHeld)
        _ = canvasKey(" ", code: KeyCode.space, type: .keyUp, in: w, canvas: canvas)
        check("Space release ends the Hand", !canvas.spaceHeld)
        let toolCount = session.document.layers[0].children.count
        session.selection.set([session.document.layers[0].children.last!.id])
        check("Delete removes the selection", canvasKey("\u{7F}", code: KeyCode.delete, in: w, canvas: canvas)
              && session.document.layers[0].children.count == toolCount - 1)
        let menu = canvas.contextMenu()
        check("context menu has items", menu.items.count > 10)

        // Inline text editing.
        session.selection.clear()
        session.textEditingRequest = EditorSession.TextEditingRequest(node: t.id, index: 5)
        await wait(0.4)
        if let editor = canvas.textEditor {
            check("text editor opens and takes focus", w.firstResponder === editor.view)
            editor.view.insertText(" Draw", replacementRange: NSRange(location: NSNotFound, length: 0))
            editor.setSelection(anchor: 6, head: 10)
            await snap("text-editing", w)
            editor.view.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                       windowNumber: w.windowNumber, context: nil, characters: "\u{1B}",
                                                       charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53)!)
            check("Escape ends editing as one Type step", canvas.textEditor == nil && session.undoName == "Type"
                  && session.document.node(t.id)?.text?.string == "Vecta Draw")
        } else {
            check("text editor opens", false)
        }

        // Performance HUD and light appearance.
        ShellModel.shared.showsPerformanceHUD = true
        await wait(0.8)
        await snap("hud", w)
        ShellModel.shared.showsPerformanceHUD = false
        NSApp.appearance = NSAppearance(named: .aqua)
        await wait(0.5)
        await snap("document-light", w)
        await documentSetup(session, w, "document-setup-light")
        _ = keyEquivalent("y", in: w)
        await wait(0.3)
        await snap("outline-light", w)
        _ = keyEquivalent("y", in: w)

        // Save, then the edited dot and proxy icon.
        let url = dir.appendingPathComponent("Self Test.vecta")
        DocumentActions.write(session, to: url, completion: nil)
        await DocumentActions.waitForWrites()
        await wait(0.3)
        check("save clears the edited dot", !w.isDocumentEdited && !session.isDirty)
        check("saved window shows its file", w.representedURL == url)
        session.selection.set([r.id])
        session.run(.delete)
        await wait(0.3)
        check("an edit marks the window edited", w.isDocumentEdited)

        // Closing with unsaved changes asks; Don't Save closes.
        w.performClose(nil)
        await wait(0.8)
        if let sheet = w.attachedSheet {
            await snap("close-guard", w)
            let dontSave = sheet.contentView.flatMap { findButton($0, "Don't Save") }
            check("close guard offers Don't Save", dontSave != nil)
            dontSave?.performClick(nil)
            await wait(1.0)
        } else {
            check("close guard asks before closing", false)
        }
        check("document closed", app.sessions.isEmpty)
        let reopened = NSApp.windows.first { $0.isVisible && $0.title == "Welcome to Vecta" }
        check("start window returns", reopened != nil)
        await snap("start-light", reopened)
        NSApp.appearance = nil
        VectaAppDelegate.applyAppearanceOverride()

        await handsOn()
        await files()
        await sampleArtwork()
        writeCursorSheet()
        finish()
    }

    func findButton(_ v: NSView, _ title: String) -> NSButton? {
        if let b = v as? NSButton, b.title == title { return b }
        for s in v.subviews { if let b = findButton(s, title) { return b } }
        return nil
    }

    func finish() {
        Self.clipboard.releaseGlobally()
        write("DONE \(failures == 0 ? "OK" : "\(failures) FAILED")")
        NSApp.terminate(nil)
    }
}
#endif
