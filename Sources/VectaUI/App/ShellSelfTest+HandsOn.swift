// Part two of the walkthrough: drawing and editing with the real tools through canvas events, then undoing and
// redoing all of it, paint, artboards, colour modes and view toggles.
#if DEBUG
import AppKit
import VectaCore
import VectaIO
import VectaTools

extension ShellSelfTest {
    /// The document part two builds, kept for part three.
    static var handsOnSession: EditorSession?

    func handsOn() async {
        write("INFO — hands-on pass")
        let session = DocumentActions.create(Document(size: CGSize(width: 800, height: 600)), name: "Hands-On")
        _ = await waitFor(5) { SessionWindows.shared.window(for: session).flatMap { self.findCanvas($0.contentView) } != nil }
        await wait(0.8)
        guard let w = SessionWindows.shared.window(for: session), let canvas = findCanvas(w.contentView) else {
            check("hands-on window opens", false, "no window")
            return
        }
        Self.handsOnSession = session
        w.makeKeyAndOrderFront(nil)
        w.orderFrontRegardless()
        app.activeSession = session
        await wait(0.5)
        // Everything the pass draws stays in view, with room to the right for a second artboard.
        session.viewport = .fit(CGRect(x: 0, y: 0, width: 1300, height: 640), in: canvas.bounds.size)
        await wait(0.3)
        let d = CanvasEventDriver(canvas)
        let layer = { session.document.layers[0].children }
        var steps = 0
        func bounds(_ id: NodeID?) -> CGRect { id.flatMap { session.document.node($0)?.geometryBounds } ?? .null }
        func near(_ a: CGRect, _ b: CGRect, _ tolerance: Double = 1) -> Bool {
            abs(a.minX - b.minX) < tolerance && abs(a.minY - b.minY) < tolerance
                && abs(a.width - b.width) < tolerance && abs(a.height - b.height) < tolerance
        }
        check("hands-on title shows zoom and mode", w.title.hasPrefix("Hands-On @ ") && w.title.hasSuffix("(RGB/Preview)"), w.title)

        // Rectangle (M), Ellipse (L), Star (palette).
        check("M chooses the Rectangle tool", d.type("m") && session.activeToolID == .rectangle, "\(session.activeToolID)")
        d.dragGesture(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 300, y: 250))
        let rect = layer().last?.id
        steps += 1
        check("dragging draws a rectangle", layer().count == 1 && near(bounds(rect), CGRect(x: 100, y: 100, width: 200, height: 150))
              && session.undoName == "Rectangle", "\(bounds(rect)) \(session.undoName ?? "")")
        check("L chooses the Ellipse tool", d.type("l") && session.activeToolID == .ellipse)
        d.dragGesture(from: CGPoint(x: 360, y: 100), to: CGPoint(x: 520, y: 260), modifiers: .shift)
        let ellipse = layer().last?.id
        steps += 1
        check("Shift-drag draws a circle", layer().count == 2 && near(bounds(ellipse), CGRect(x: 360, y: 100, width: 160, height: 160)),
              "\(bounds(ellipse))")
        session.selectTool(.star)
        d.dragGesture(from: CGPoint(x: 660, y: 180), to: CGPoint(x: 740, y: 180))
        let star = layer().last?.id
        steps += 1
        let starPath = star.flatMap { session.document.node($0)?.path }
        check("dragging draws a star", layer().count == 3 && starPath?.subpaths.first?.anchors.count == 2 * session.options.starPoints,
              "\(starPath?.subpaths.first?.anchors.count ?? 0) anchors")

        // Pen: a corner, a dragged smooth point, a corner, then a click on the first anchor closes the path.
        check("P chooses the Pen tool", d.type("p") && session.activeToolID == .pen)
        d.click(CGPoint(x: 100, y: 330))
        d.hover(CGPoint(x: 250, y: 330))
        d.press(CGPoint(x: 250, y: 330))
        for y in stride(from: 340.0, through: 400, by: 10) { d.drag(CGPoint(x: 280, y: y)) }
        d.release(CGPoint(x: 280, y: 400))
        d.click(CGPoint(x: 400, y: 330))
        d.click(CGPoint(x: 100, y: 330))
        await wait(0.1)
        let pen = layer().last
        steps += 1
        let penSub = pen?.path?.subpaths.first
        check("the Pen draws a closed path with a curve", layer().count == 4 && penSub?.isClosed == true && penSub?.anchors.count == 3
              && penSub.map { $0.anchors[1].handleOut != $0.anchors[1].point } == true,
              "anchors \(penSub?.anchors.count ?? 0), closed \(penSub?.isClosed ?? false), pending \(session.activeTool.hasPendingEdit)")
        // Pencil: a wavy freehand stroke.
        check("N chooses the Pencil tool", d.type("n") && session.activeToolID == .pencil)
        let wave = (0...40).map { i -> CGPoint in
            let t = Double(i) / 40
            return CGPoint(x: 460 + 280 * t, y: 360 + 40 * sin(t * .pi * 3))
        }
        d.stroke(wave)
        steps += 1
        let pencil = layer().last
        check("the Pencil draws a smooth open path", layer().count == 5 && pencil?.path?.subpaths.first?.isClosed == false
              && (pencil?.path?.subpaths.first?.anchors.count ?? 0) >= 3, "\(pencil?.path?.subpaths.first?.anchors.count ?? 0) anchors")
        await snap("handson-drawn", w)

        // Selection tool: select, move, scale and rotate with the bounding box.
        check("V chooses the Selection tool", d.type("v") && session.activeToolID == .selection)
        // Smart guides snap to nearby edges and centres; off, the gestures below land exactly where they are aimed.
        check("⌘U turns Smart Guides off", keyEquivalent("u", in: w) && !session.options.smartGuides)
        d.click(CGPoint(x: 200, y: 175))
        check("clicking the rectangle selects it", session.selection.nodes == [rect].compactMap { $0 })
        d.dragGesture(from: CGPoint(x: 200, y: 175), to: CGPoint(x: 240, y: 195))
        steps += 1
        check("dragging moves it", near(bounds(rect), CGRect(x: 140, y: 120, width: 200, height: 150)) && session.undoName == "Move",
              "\(bounds(rect)) \(session.undoName ?? "")")
        d.dragGesture(from: CGPoint(x: 340, y: 270), to: CGPoint(x: 380, y: 300))
        steps += 1
        check("dragging the corner handle scales it", near(bounds(rect), CGRect(x: 140, y: 120, width: 240, height: 180)),
              "\(bounds(rect)) \(session.undoName ?? "")")
        await snap("handson-scaled", w)
        let outside = 12 / session.viewport.zoom
        let corner = CGPoint(x: 380 + outside, y: 300 + outside)
        d.hover(corner)
        let rotateCursor = session.activeTool.cursor(session)
        d.dragGesture(from: corner, to: CGPoint(x: 260 + outside, y: 330 + outside * 3), steps: 16)
        steps += 1
        let rotated = rect.flatMap { session.document.node($0)?.path?.subpaths.first?.anchors.map(\.point) } ?? []
        let tilted = rotated.count >= 2 && abs(rotated[0].y - rotated[1].y) > 1 && abs(rotated[0].x - rotated[1].x) > 1
        check("dragging outside a corner rotates it", rotateCursor == .rotate && tilted, "cursor \(rotateCursor), \(session.undoName ?? "")")

        // Direct selection: drag one of the circle's anchors outwards.
        check("A chooses Direct Selection", d.type("a") && session.activeToolID == .directSelection)
        // Nothing selected, then a press right on an anchor picks and drags just that anchor.
        d.click(CGPoint(x: 620, y: 560))
        let right = CGPoint(x: 520, y: 180)
        d.dragGesture(from: right, to: CGPoint(x: 570, y: 180))
        steps += 1
        let ellipseAnchors = ellipse.flatMap { session.document.node($0)?.path?.subpaths.first?.anchors.map(\.point) } ?? []
        check("dragging an anchor moves only that anchor",
              ellipseAnchors.contains { abs($0.x - 570) < 0.5 && abs($0.y - 180) < 0.5 }
                && ellipseAnchors.contains { abs($0.x - 360) < 0.5 && abs($0.y - 180) < 0.5 },
              "\(ellipseAnchors)")
        await snap("handson-direct", w)

        // Type: click to place a caret, type, style a range, then Escape.
        check("T chooses the Type tool", d.type("t") && session.activeToolID == .type)
        d.click(CGPoint(x: 100, y: 540))
        await wait(0.4)
        if let editor = canvas.textEditor {
            for ch in "Hands on" { typeInto(editor.view, String(ch), window: w) }
            // Shift-Option-Left twice selects "Hands on" back to its start… a word at a time: select the first word.
            for _ in 0..<3 { typeInto(editor.view, "", code: KeyCode.left, modifiers: [.option], window: w) }
            typeInto(editor.view, "", code: KeyCode.right, modifiers: [.option, .shift], window: w)
            await wait(0.1)
            editor.applyCharacterStyle { $0.size = 48 }
            await snap("handson-typing", w)
            typeInto(editor.view, "\u{1B}", code: KeyCode.escape, window: w)
            await wait(0.3)
            steps += 1
            let text = layer().last?.text
            let sizes = Set(text?.runs.map(\.style.size) ?? [])
            check("typing makes text and a styled range", canvas.textEditor == nil && text?.string == "Hands on" && sizes.count == 2
                  && session.undoName == "Type", "“\(text?.string ?? "")” sizes \(sizes) \(session.undoName ?? "")")
        } else {
            check("clicking with the Type tool opens the editor", false)
        }

        // Group and ungroup with the menus, then Align, then Pathfinder.
        _ = d.type("v")
        d.click(CGPoint(x: 260, y: 210))
        d.click(CGPoint(x: 440, y: 230), modifiers: .shift)
        check("Shift-click adds to the selection", session.selection.count == 2, "\(session.selection.count)")
        check("⌘G groups", keyEquivalent("g", in: w) && session.selection.count == 1 && layer().contains { $0.group != nil })
        steps += 1
        await wait(0.3)
        let ungrouped = await realKey(5, [.maskCommand, .maskShift]) { session.selection.count == 2 }
        check("⇧⌘G ungroups (real key)", ungrouped, "\(session.selection.count) selected, \(session.undoName ?? "")")
        steps += 1
        session.run(.align(.top, to: .selection))
        steps += 1
        let tops = session.selection.nodes.map { bounds($0).minY }
        check("Align Top lines up the tops", tops.count == 2 && abs(tops[0] - tops[1]) < 0.5, "\(tops)")
        session.run(.align(.centerHorizontal, to: .selection))
        steps += 1
        let united = session.run(.pathfinder(.unite))
        steps += united ? 1 : 0
        check("Pathfinder Unite makes one shape", united && session.selection.count == 1 && layer().count == 5,
              "\(session.selection.count) selected, \(layer().count) objects")
        await snap("handson-unite", w)
        check("⌘Z undoes Unite", keyEquivalent("z", in: w) && session.selection.count == 2)
        steps -= 1
        let divided = session.run(.pathfinder(.divide))
        steps += divided ? 1 : 0
        let pieces = session.selection.nodes.first.flatMap { session.document.node($0)?.group?.children.count } ?? 0
        check("Pathfinder Divide splits into pieces", divided && pieces >= 3, "\(pieces) pieces")
        await snap("handson-divide", w)

        // Undo everything back to the empty document, then redo all of it.
        let final = session.committedDocument
        var undone = 0
        while session.canUndo, undone < 200 {
            _ = keyEquivalent("z", in: w)
            undone += 1
        }
        check("⌘Z undoes every step back to the empty document", layer().isEmpty && !session.canUndo && undone == steps,
              "\(undone) undos for \(steps) steps, \(layer().count) objects left")
        await snap("handson-undone", w)
        var redone = 0
        while session.canRedo, redone < 60 {
            let before = session.history.currentIndex
            guard await realKey(6, [.maskCommand, .maskShift], until: { session.history.currentIndex == before + 1 }) else { break }
            redone += 1
        }
        check("⇧⌘Z redoes all of it (real keys)", redone == undone && Self.sameArtwork(session.document, final),
              "\(redone) redos, \(layer().count) objects")

        // Fill and stroke: the Color panel's entry points, and the paint keys.
        d.click(CGPoint(x: 660, y: 185))
        check("clicking the star selects it", session.selection.nodes == [star].compactMap { $0 })
        session.paintTarget = .fill
        session.setPanelPaint(.solid(RGBAColor(hex: 0xE5484D)))
        session.setPanelPaint(.solid(RGBAColor(hex: 0x2F63C7)), for: .stroke)
        session.editPanelStroke("Stroke Weight") { $0.width = 6 }
        let paint = star.flatMap { session.document.node($0)?.appearance }
        check("fill and stroke change", paint?.fill?.paint == .solid(RGBAColor(hex: 0xE5484D))
              && paint?.stroke?.paint == .solid(RGBAColor(hex: 0x2F63C7)) && paint?.stroke?.width == 6)
        _ = d.type("/")
        check("/ removes the fill", star.flatMap { session.document.node($0)?.appearance.fill } == nil)
        _ = keyEquivalent("z", in: w)
        check("⌘Z restores it", star.flatMap { session.document.node($0)?.appearance.fill } != nil)
        await snap("handson-paint", w)

        // A second artboard with the Artboard tool.
        check("⇧O chooses the Artboard tool", d.type("O", modifiers: .shift) && session.activeToolID == .artboard, "\(session.activeToolID)")
        d.dragGesture(from: CGPoint(x: 900, y: 40), to: CGPoint(x: 1240, y: 400))
        check("dragging on the pasteboard adds an artboard", session.document.artboards.count == 2,
              "\(session.document.artboards.map(\.frame))")
        _ = d.type("v")
        session.fitAllInWindow()
        await wait(0.4)
        await snap("handson-artboards", w)

        // CMYK and back through the menus; the title follows.
        check("File ▸ Document Color Mode ▸ CMYK Color converts", choose("File", "Document Color Mode", "CMYK Color") && session.colorMode == .cmyk)
        await wait(0.4)
        check("the title says CMYK", w.title.hasSuffix("(CMYK/Preview)"), w.title)
        check("the mode menu shows CMYK", menuState("File", "Document Color Mode", "CMYK Color") == .on)
        let inks = star.flatMap { session.document.node($0)?.appearance.fill?.paint }
        if case .solid(let colour)? = inks { check("colours carry inks in CMYK", colour.inks != nil) }
        await snap("handson-cmyk", w)
        check("Edit ▸ Edit Colors ▸ Convert to RGB converts back", choose("Edit", "Edit Colors", "Convert to RGB") && session.colorMode == .rgb)
        await wait(0.4)
        check("the title says RGB again", w.title.hasSuffix("(RGB/Preview)"), w.title)

        // View toggles.
        check("View ▸ Proof Colors", choose("View", "Proof Colors") && session.proofColors)
        await wait(0.3)
        await snap("handson-proof", w)
        _ = choose("View", "Proof Colors")
        check("⌘Y shows outlines", keyEquivalent("y", in: w) && session.outlineMode)
        await wait(0.4)
        check("the title says Outline", w.title.hasSuffix("(RGB/Outline)"), w.title)
        await snap("handson-outline", w)
        _ = keyEquivalent("y", in: w)
        session.addGuide(.horizontal, at: 300)
        check("⌘' shows the grid", keyEquivalent("'", in: w))
        await wait(0.4)
        let synthetic = keyEquivalent("r", in: w)
        await wait(0.5)
        write("INFO synthetic ⌘R handled \(synthetic), rulers \(session.showRulers); ⌘R items: "
              + Self.items(withKey: "r").map { "\($0.title) [\($0.keyEquivalent) \($0.keyEquivalentModifierMask.rawValue) enabled \($0.isEnabled)]" }
                .joined(separator: ", "))
        if !session.showRulers {
            check("⌘R shows the rulers (real key)", await realKey(15, .maskCommand) { session.showRulers })
        }
        await wait(0.5)
        check("grid and rulers are on", session.showGrid && session.showRulers, "grid \(session.showGrid), rulers \(session.showRulers)")
        await snap("handson-grid-rulers-guides", w)
        check("⌘; hides the guides", keyEquivalent(";", in: w))
        await wait(0.4)
        check("guides are hidden", !session.showGuides)
        _ = keyEquivalent(";", in: w)
        _ = keyEquivalent("'", in: w)
        _ = keyEquivalent("r", in: w)
        await wait(0.4)
    }

    /// A key typed into the inline text editor, through its keyDown (input context and key bindings).
    func typeInto(_ view: NSView, _ characters: String, code: UInt16? = nil, modifiers: NSEvent.ModifierFlags = [], window: NSWindow) {
        let chars = code == KeyCode.left ? String(UnicodeScalar(NSLeftArrowFunctionKey)!)
            : code == KeyCode.right ? String(UnicodeScalar(NSRightArrowFunctionKey)!) : characters
        let keyCode = code ?? CanvasEventDriver.ansiKeyCodes[characters.lowercased()] ?? (characters == " " ? KeyCode.space : 0)
        var flags = modifiers
        if code == KeyCode.left || code == KeyCode.right { flags.insert([.numericPad, .function]) }
        guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                       timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                       context: nil, characters: chars, charactersIgnoringModifiers: chars,
                                       isARepeat: false, keyCode: keyCode) else { return }
        view.keyDown(with: e)
    }

    /// Menu items whose key equivalent is `key` in either case, anywhere in the menu bar.
    static func items(withKey key: String) -> [NSMenuItem] {
        func walk(_ menu: NSMenu?) -> [NSMenuItem] {
            (menu?.items ?? []).flatMap { item in
                (item.keyEquivalent.lowercased() == key ? [item] : []) + walk(item.submenu)
            }
        }
        return walk(NSApp.mainMenu)
    }

    /// Same objects with the same geometry and paint, in the same order.
    static func sameArtwork(_ a: Document, _ b: Document) -> Bool {
        guard a.layers.count == b.layers.count, a.artboards == b.artboards else { return false }
        for (la, lb) in zip(a.layers, b.layers) {
            guard la.children.count == lb.children.count else { return false }
            for (x, y) in zip(la.children, lb.children) where !sameNode(x, y) { return false }
        }
        return true
    }

    static func sameNode(_ a: Node, _ b: Node) -> Bool {
        guard a.id == b.id, a.appearance == b.appearance, a.path == b.path, a.text?.string == b.text?.string else { return false }
        let ca = a.group?.children ?? [], cb = b.group?.children ?? []
        return ca.count == cb.count && zip(ca, cb).allSatisfy { sameNode($0, $1) }
    }
}
#endif
