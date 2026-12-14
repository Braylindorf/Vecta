// Canvas input: pointer and tablet events to the active tool, temporary tools (Space for the Hand, ⌘ for the
// Selection tool), scroll and pinch zoom, guide dragging, keys (tool shortcuts, nudges, Delete, Escape, Tab) and
// the cursor. Every handler works in view points and converts once through the viewport.
import AppKit
import VectaCore
import VectaTools

/// Virtual key codes used by the canvas (layout-independent physical keys).
enum KeyCode {
    static let space: UInt16 = 49
    static let tab: UInt16 = 48
    static let `return`: UInt16 = 36
    static let enter: UInt16 = 76
    static let escape: UInt16 = 53
    static let delete: UInt16 = 51
    static let forwardDelete: UInt16 = 117
    static let left: UInt16 = 123
    static let right: UInt16 = 124
    static let down: UInt16 = 125
    static let up: UInt16 = 126
}

/// Which tools have real implementations (asked once; building a tool to find out isn't free).
@MainActor
enum ToolAvailability {
    private static var cache: [ToolID: Bool] = [:]
    static func isAvailable(_ id: ToolID) -> Bool {
        if let known = cache[id] { return known }
        let answer = ToolRegistry.isAvailable(id)
        cache[id] = answer
        return answer
    }
}

extension CanvasNSView {
    // MARK: Tools

    /// The tool pointer events go to: Selection while ⌘ is held with another tool, else the active tool.
    var effectiveToolID: ToolID { commandTool ?? session.activeToolID }
    var effectiveTool: any Tool { session.tool(for: effectiveToolID) }

    static func modifiers(_ f: NSEvent.ModifierFlags) -> ToolModifiers {
        var m: ToolModifiers = []
        if f.contains(.shift) { m.insert(.shift) }
        if f.contains(.option) { m.insert(.option) }
        if f.contains(.command) { m.insert(.command) }
        if f.contains(.control) { m.insert(.control) }
        return m
    }

    /// ⌘ gives a temporary Selection tool, like Illustrator, except to the selection tools themselves (they use ⌘
    /// for deep selection), the Hand and Zoom tools, and while typing.
    func updateCommandTool(_ flags: NSEvent.ModifierFlags) {
        guard !mouseIsDown else { return }
        let exempt: Set<ToolID> = [.selection, .directSelection, .hand, .zoom]
        let want: ToolID? = flags.contains(.command) && !exempt.contains(session.activeToolID) && textEditor == nil
            && ToolAvailability.isAvailable(.selection) ? .selection : nil
        guard want != commandTool else { return }
        commandTool = want
        updateCursor()
        setNeedsRedraw()
    }

    func toolEvent(_ e: NSEvent, at p: CGPoint) -> ToolEvent {
        let tablet = e.subtype == .tabletPoint
        let clicks = [.leftMouseDown, .leftMouseUp, .leftMouseDragged].contains(e.type) ? e.clickCount : 0
        return ToolEvent(location: session.viewport.viewToDocument(p, viewSize: bounds.size), viewLocation: p,
                         modifiers: Self.modifiers(e.modifierFlags), clickCount: clicks,
                         pressure: tablet ? Double(e.pressure) : 1, timestamp: e.timestamp)
    }

    // MARK: Mouse

    override public func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        stopAnimation()
        let p = convert(e.locationInWindow, from: nil)
        pointerMoved(toView: p)
        // A press outside the text being edited commits it; the press then goes to the tool as usual.
        if textEditor != nil { endTextEditing() }
        if spaceHeld {
            // Space-⌘-click zooms in, Space-⌘-⌥-click zooms out, plain Space drags the view.
            if e.modifierFlags.contains(.command) {
                e.modifierFlags.contains(.option) ? session.zoomOut(at: p) : session.zoomIn(at: p)
                return
            }
            panAnchor = p
            updateCursor()
            return
        }
        if let g = grabbableGuide(at: p) {
            guideDrag = (g.id, g.axis)
            updateCursor()
            return
        }
        mouseIsDown = true
        // Drawing tools get every pointer sample instead of coalesced ones.
        NSEvent.isMouseCoalescingEnabled = false
        let tool = effectiveTool
        dragTool = tool
        tool.pointerDown(toolEvent(e, at: p), session)
        updateCursor()
    }

    override public func mouseDragged(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        pointerMoved(toView: p)
        if let anchor = panAnchor {
            var v = session.viewport
            v.pan(by: CGPoint(x: p.x - anchor.x, y: p.y - anchor.y))
            panAnchor = p
            session.viewport = v
            return
        }
        if let g = guideDrag {
            session.moveGuide(g.id, to: guidePosition(g.axis, atView: p), commit: false)
            return
        }
        dragTool?.pointerDragged(toolEvent(e, at: p), session)
        updateCursor()
    }

    override public func mouseUp(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        if panAnchor != nil {
            panAnchor = nil
            updateCursor()
            return
        }
        if let g = guideDrag {
            guideDrag = nil
            // Dropping a guide outside the canvas (back on a ruler) removes it.
            if bounds.contains(p) {
                session.moveGuide(g.id, to: guidePosition(g.axis, atView: p), commit: true)
            } else {
                session.removeGuide(g.id)
            }
            updateCursor()
            return
        }
        mouseIsDown = false
        NSEvent.isMouseCoalescingEnabled = true
        guard let tool = dragTool else { return }
        dragTool = nil
        tool.pointerUp(toolEvent(e, at: p), session)
        // ⌘ may have been released during the gesture.
        updateCommandTool(NSEvent.modifierFlags)
        updateCursor()
    }

    override public func mouseMoved(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        pointerMoved(toView: p)
        guard !spaceHeld else { return }
        effectiveTool.pointerMoved(toolEvent(e, at: p), session)
        updateCursor()
    }

    override public func mouseEntered(with e: NSEvent) { mouseMoved(with: e) }
    override public func mouseExited(with e: NSEvent) { clearPointer() }

    override public func tabletPoint(with e: NSEvent) {
        // Pen samples between drags arrive here on some tablets; treat them as drags while pressed.
        if mouseIsDown { mouseDragged(with: e) }
    }

    // Middle button pans, as in most design tools.
    override public func otherMouseDown(with e: NSEvent) { panAnchor = convert(e.locationInWindow, from: nil); updateCursor() }
    override public func otherMouseDragged(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        guard let anchor = panAnchor else { return }
        var v = session.viewport
        v.pan(by: CGPoint(x: p.x - anchor.x, y: p.y - anchor.y))
        panAnchor = p
        session.viewport = v
    }
    override public func otherMouseUp(with e: NSEvent) { panAnchor = nil; updateCursor() }

    override public func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow,
                                                              .inVisibleRect, .cursorUpdate], owner: self))
    }

    override public func cursorUpdate(with event: NSEvent) { updateCursor() }

    /// The pointer moved over the canvas: feeds rulers and readouts without touching observed state.
    func pointerMoved(toView p: CGPoint) {
        pointer = p
        session.shell.pointerFeed.update(session.viewport.viewToDocument(p, viewSize: bounds.size))
        container?.updateRulerPointer(p)
    }

    func clearPointer() {
        guard pointer != nil else { return }
        pointer = nil
        session.shell.pointerFeed.update(nil)
        container?.updateRulerPointer(nil)
    }

    func windowResignedKey() {
        clearPointer()
        if mouseIsDown, let tool = dragTool { _ = tool.keyUp(.space, modifiers: [], session) }
        spaceHeld = false
        panAnchor = nil
        if commandTool != nil { commandTool = nil; setNeedsRedraw() }
    }

    /// The cursor for what a press here would do now.
    func updateCursor() {
        guard let w = window, w.isKeyWindow, let p = pointer, bounds.contains(p) else { return }
        let cursor: NSCursor
        if spaceHeld || panAnchor != nil {
            cursor = panAnchor != nil ? .closedHand : .openHand
        } else if let g = guideDrag.map({ $0.axis }) ?? grabbableGuide(at: p)?.axis {
            cursor = g == .horizontal ? NSCursor.frameResize(position: .top, directions: .all)
                                      : NSCursor.frameResize(position: .right, directions: .all)
        } else {
            cursor = CanvasCursors.cursor(for: effectiveTool.cursor(session))
        }
        cursor.set()
    }

    // MARK: Guides

    /// A guide the Selection tools can drag at a view point: guides shown and unlocked, no object under the pointer.
    func grabbableGuide(at p: CGPoint) -> Guide? {
        guard [.selection, .directSelection].contains(effectiveToolID),
              let guide = session.guide(atView: p, tolerance: Double(CanvasStyle.guideHitSlop)) else { return nil }
        let d = session.viewport.viewToDocument(p, viewSize: bounds.size)
        let hit = session.document.hitTest(d, options: HitOptions(tolerance: CanvasStyle.pickTolerance / session.viewport.zoom,
                                                                  isolatedGroup: session.isolatedGroup))
        return hit == nil ? guide : nil
    }

    func guidePosition(_ axis: Guide.Axis, atView p: CGPoint) -> Double {
        let d = session.viewport.viewToDocument(p, viewSize: bounds.size)
        return axis == .horizontal ? d.y : d.x
    }

    // MARK: Scroll and gestures

    override public func scrollWheel(with e: NSEvent) {
        stopAnimation()
        let anchor = convert(e.locationInWindow, from: nil)
        var v = session.viewport
        if e.modifierFlags.contains(.option) || e.modifierFlags.contains(.command) {
            let dy = e.hasPreciseScrollingDeltas ? e.scrollingDeltaY : e.scrollingDeltaY * 8
            v.zoom(to: v.zoom * pow(1.01, Double(dy)), anchor: anchor, viewSize: bounds.size)
        } else {
            let k: CGFloat = e.hasPreciseScrollingDeltas ? 1 : 10
            var d = CGPoint(x: e.scrollingDeltaX * k, y: e.scrollingDeltaY * k)
            // Shift + mouse wheel scrolls sideways.
            if !e.hasPreciseScrollingDeltas, e.modifierFlags.contains(.shift), d.x == 0 { d = CGPoint(x: d.y, y: 0) }
            v.pan(by: d)
        }
        session.viewport = v
        if let p = pointer { pointerMoved(toView: p) }
    }

    override public func magnify(with e: NSEvent) {
        stopAnimation()
        let anchor = convert(e.locationInWindow, from: nil)
        var v = session.viewport
        v.zoom(to: v.zoom * (1 + Double(e.magnification)), anchor: anchor, viewSize: bounds.size)
        session.viewport = v
    }

    /// Two-finger double tap: between fitting the artboard and 100% at the pointer.
    override public func smartMagnify(with e: NSEvent) {
        let anchor = convert(e.locationInWindow, from: nil)
        if abs(session.viewport.zoom - 1) < 0.001 { session.fitArtboardInWindow() } else { session.setZoom(1, anchor: anchor, animated: true) }
    }

    // MARK: Keys

    /// Keys the router didn't use end here quietly instead of beeping.
    override public func keyDown(with event: NSEvent) {}

    func installMonitors() {
        if keyMonitor == nil {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] e in
                guard let self, e.window === window else { return e }
                return handleKey(e) ? nil : e
            }
        }
        if pressMonitor == nil {
            pressMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] e in
                self?.pressInWindow(e)
                return e
            }
        }
    }

    func removeMonitors() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        if let pressMonitor { NSEvent.removeMonitor(pressMonitor) }
        keyMonitor = nil
        pressMonitor = nil
    }

    /// A press anywhere in the window before it reaches its view: a panel field being edited commits when the
    /// press lands outside it (AppKit only ends field editing when another view takes focus, and most panel
    /// surfaces never do).
    func pressInWindow(_ e: NSEvent) {
        guard let w = window, e.window === w,
              let editor = w.firstResponder as? NSText, editor.isFieldEditor,
              let field = editor.delegate as? NSView, field.window === w else { return }
        let inField = field.convert(field.bounds, to: nil).contains(e.locationInWindow)
        if !inField { w.makeFirstResponder(textEditor?.view ?? self) }
    }

    /// Scripted runs and tests only: route keys even when another app holds focus.
    static var selfTestIgnoresKeyWindow = false

    /// The canvas, or nothing in particular, has keyboard focus (not a panel control).
    var canvasHasFocus: Bool {
        guard let w = window else { return false }
        let r = w.firstResponder
        return r === self || r === w || r == nil
    }

    private var pointerIsOverCanvas: Bool {
        guard let w = window else { return false }
        return bounds.contains(convert(w.mouseLocationOutsideOfEventStream, from: nil))
    }

    /// Routes one key event. Returns true when the canvas used it.
    func handleKey(_ e: NSEvent) -> Bool {
        let isKey = window?.isKeyWindow == true || Self.selfTestIgnoresKeyWindow
        guard isKey, window?.attachedSheet == nil else { return false }
        if e.type == .flagsChanged {
            updateCommandTool(e.modifierFlags)
            effectiveTool.modifiersChanged(Self.modifiers(e.modifierFlags), session)
            updateCursor()
            return false
        }
        if TextEditingKeys.textInputHasFocus { return false }
        let flags = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
        // ⌘ and ⌃ combinations belong to the menus.
        if flags.contains(.command) || flags.contains(.control) { return false }
        if e.keyCode == KeyCode.space {
            guard canvasHasFocus || pointerIsOverCanvas else { return false }
            let mods = Self.modifiers(flags)
            if e.type == .keyDown {
                // Mid-gesture, Space belongs to the tool (the Pen and shape tools reposition what is being
                // drawn while it is held); otherwise it holds the Hand.
                if mouseIsDown, let tool = dragTool {
                    _ = tool.keyDown(.space, modifiers: mods, session)
                } else if !spaceHeld, !mouseIsDown {
                    spaceHeld = true
                    updateCursor()
                }
            } else if e.type == .keyUp {
                _ = (dragTool ?? effectiveTool).keyUp(.space, modifiers: mods, session)
                spaceHeld = false
                panAnchor = nil
                updateCursor()
            }
            return true
        }
        if e.type == .keyUp {
            // Releases go to the tool holding the gesture (or the active tool) so held-key behaviours end.
            guard canvasHasFocus, let key = toolKey(e) else { return false }
            return (dragTool ?? session.activeTool).keyUp(key, modifiers: Self.modifiers(flags), session)
        }
        guard e.type == .keyDown, canvasHasFocus else { return false }
        return handleCanvasKey(e, flags: flags)
    }

    /// The tool's name for a key: a special key, or the unshifted character.
    func toolKey(_ e: NSEvent) -> ToolKey? {
        if e.keyCode == KeyCode.space { return .space }
        if let special = specialKey(e) { return special }
        guard let typed = (e.characters(byApplyingModifiers: []) ?? e.charactersIgnoringModifiers)?.lowercased(),
              !typed.isEmpty else { return nil }
        return .character(typed)
    }

    private func specialKey(_ e: NSEvent) -> ToolKey? {
        switch e.keyCode {
        case KeyCode.return, KeyCode.enter: .return
        case KeyCode.escape: .escape
        case KeyCode.delete, KeyCode.forwardDelete: .delete
        case KeyCode.tab: .tab
        case KeyCode.left: .left
        case KeyCode.right: .right
        case KeyCode.up: .up
        case KeyCode.down: .down
        default: nil
        }
    }

    private func handleCanvasKey(_ e: NSEvent, flags: NSEvent.ModifierFlags) -> Bool {
        let mods = Self.modifiers(flags)
        let tool = session.activeTool
        if let key = specialKey(e) {
            if tool.keyDown(key, modifiers: mods, session) { return true }
            switch key {
            case .tab:
                if mods.contains(.shift) { session.shell.dockHidden.toggle() } else { session.shell.panelsHidden.toggle() }
            case .escape:
                tool.cancel(session)
            case .return:
                if tool.hasPendingEdit { session.endPendingToolEdits() }
            case .delete:
                runCommand(.delete, on: session)
            case .left, .right, .up, .down:
                guard !session.selection.isEmpty else { return false }
                let step = session.options.keyboardIncrement * (mods.contains(.shift) ? 10 : 1)
                let (dx, dy): (Double, Double) = switch key {
                case .left: (-step, 0)
                case .right: (step, 0)
                case .up: (0, -step)
                default: (0, step)
                }
                session.run(.move(dx: dx, dy: dy, copy: mods.contains(.option)))
            default:
                return false
            }
            return true
        }
        // The unshifted character, so Shift-` and Shift-C match their shortcuts on any layout.
        guard let typed = (e.characters(byApplyingModifiers: []) ?? e.charactersIgnoringModifiers)?.lowercased(),
              !typed.isEmpty else { return false }
        if tool.keyDown(.character(typed), modifiers: mods, session) { return true }
        if handlePaintKey(typed, shift: mods.contains(.shift)) { return true }
        let shift = mods.contains(.shift)
        guard let match = ToolID.allCases.first(where: { $0.shortcut?.key == typed && $0.shortcut?.shift == shift }) else { return false }
        if ToolAvailability.isAvailable(match) {
            session.selectTool(match)
        } else {
            session.showMessage("The \(match.title) tool is not available yet.")
        }
        return true
    }

    /// Illustrator's paint keys: D default fill and stroke, X toggles which one the panels edit, Shift-X swaps
    /// them, / sets the edited one to none. They set the paint for new objects and change the selection.
    private func handlePaintKey(_ key: String, shift: Bool) -> Bool {
        switch (key, shift) {
        case ("d", false):
            session.currentAppearance = .standard
            applyToSelection("Default Fill and Stroke") { a in
                a.fills = Appearance.standard.fills
                a.strokes = Appearance.standard.strokes
            }
        case ("x", false):
            session.paintTarget = session.paintTarget == .fill ? .stroke : .fill
        case ("x", true):
            let swap: (inout Appearance) -> Void = { a in
                let fill = a.fill?.paint, stroke = a.stroke?.paint
                if let stroke { if a.fill != nil { a.fill?.paint = stroke } else { a.fill = Fill(stroke) } } else { a.fill = nil }
                if let fill { if a.stroke != nil { a.stroke?.paint = fill } else { a.stroke = Stroke(fill) } } else { a.stroke = nil }
            }
            swap(&session.currentAppearance)
            applyToSelection("Swap Fill and Stroke", swap)
        case ("/", false):
            let target = session.paintTarget
            let clear: (inout Appearance) -> Void = { a in if target == .fill { a.fill = nil } else { a.stroke = nil } }
            clear(&session.currentAppearance)
            applyToSelection(target == .fill ? "Fill None" : "Stroke None", clear)
        default:
            return false
        }
        return true
    }

    /// Changes the appearance of selected paths and text (groups and images have no fill or stroke of their own).
    private func applyToSelection(_ name: String, _ change: @escaping (inout Appearance) -> Void) {
        guard !session.selection.isEmpty else { return }
        session.updateSelection(name) { node in
            switch node.content {
            case .path, .text: change(&node.appearance)
            case .group, .image: break
            }
        }
    }
}
