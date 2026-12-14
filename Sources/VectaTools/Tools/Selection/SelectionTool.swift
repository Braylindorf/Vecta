// The Selection tool (V): pick, marquee, move, scale and rotate whole objects; isolation mode; nudging. The
// bounding box turns with what it holds (see SelectionFrame): its handles scale along the box's own axes.
import VectaCore

@MainActor
final class SelectionTool: Tool {
    let id = ToolID.selection

    private enum Mode {
        case idle
        /// Pressed on an object (or with Command on a stack); a drag moves the selection.
        case pressed(hit: NodeID?)
        case moving(TransformDrag, bounds: CGRect)
        case scaling(TransformDrag?, handle: BoxHandle, frame: SelectionFrame)
        case rotating(TransformDrag?, frame: SelectionFrame)
        case marquee(CGRect)
    }

    private var mode = Mode.idle
    private var down: ToolEvent?
    private var lastDrag: ToolEvent?
    private var selectionAtPress = Selection()
    private var frameAtPress: SelectionFrame?
    private var hovered: NodeID?
    private var hoverCursor = ToolCursor.arrow
    private var label: (text: String, at: CGPoint)?
    private let snapper = Snapper()

    // MARK: Pointer

    func pointerDown(_ e: ToolEvent, _ context: any ToolContext) {
        down = e
        lastDrag = nil
        label = nil
        selectionAtPress = context.selection
        hovered = nil
        let shift = e.modifiers.contains(.shift)

        frameAtPress = SelectionFrame.current(context)
        if context.options.showBoundingBox, let frame = frameAtPress {
            if let handle = BoxHandle.hit(e.viewLocation, frame: frame, context: context) {
                mode = .scaling(nil, handle: handle, frame: frame)
                return
            }
            if BoxHandle.isRotateZone(e.viewLocation, frame: frame, context: context) {
                mode = .rotating(nil, frame: frame)
                return
            }
        }

        if e.clickCount >= 2 {
            doubleClick(e, context)
            return
        }

        let index = SceneIndex.shared(for: context)
        let tolerance = ToolSupport.hitTolerance(context)
        if e.modifiers.contains(.command) {
            // Select behind: each Command-click picks the next object down the stack under the pointer.
            let stack = index.hits(at: e.location, tolerance: tolerance, deep: false, in: context.document)
            var next = stack.first
            if let current = context.selection.nodes.last, let i = stack.firstIndex(of: current) {
                next = stack[(i + 1) % stack.count]
            }
            if let next {
                if shift { context.selection.toggle(next) } else { context.selection.set([next]) }
            } else if !shift {
                context.selection.clear()
            }
            mode = .pressed(hit: next)
            context.invalidateOverlay()
            return
        }

        if let hit = index.pick(at: e.location, tolerance: tolerance, deep: false, in: context.document) {
            if shift { context.selection.toggle(hit) } else if !context.selection.contains(hit) { context.selection.set([hit]) }
            context.selection.anchors.removeAll()
            mode = .pressed(hit: hit)
        } else {
            if !shift { context.selection.clear() }
            mode = .marquee(CGRect(origin: e.location, size: .zero))
        }
        context.invalidateOverlay()
    }

    func pointerDragged(_ e: ToolEvent, _ context: any ToolContext) {
        guard let down else { return }
        lastDrag = e
        let isDrag = ToolMath.isDrag(from: down.viewLocation, to: e.viewLocation)
        let shift = e.modifiers.contains(.shift), option = e.modifiers.contains(.option)
        switch mode {
        case .idle:
            return
        case .pressed(let hit):
            guard isDrag, let hit, context.selection.contains(hit) else { return }
            let drag = TransformDrag(selection: context.selection.nodes, in: context.document)
            guard !drag.originals.isEmpty else { return }
            frameAtPress = SelectionFrame.current(context)
            let bounds = context.document.topLevel(drag.originals).reduce(CGRect.null) {
                $0.unionIgnoringNull(context.document.node($1).map { SceneIndex.bounds(of: $0).geometry } ?? .null)
            }
            snapper.begin(context, excluding: Set(drag.originals), near: down.location)
            mode = .moving(drag, bounds: bounds)
            pointerDragged(e, context)
            return
        case .moving(let drag, let bounds):
            var delta = e.location - down.location
            if shift {
                delta = ToolMath.constrain(delta, from: .zero, stepDegrees: ToolMath.constrainStep(context.options))
            } else {
                delta = snapper.snapMove(bounds: bounds, grab: down.location, delta: delta)
            }
            drag.setCopying(option, context)
            drag.update(CGAffineTransform(translationX: delta.x, y: delta.y), context)
            label = (ToolMath.offsetLabel(delta, context.document.settings.units), e.location)
        case .scaling(let existing, let handle, let frame):
            guard existing != nil || isDrag else { return }
            let drag = existing ?? startTransform(context, near: down.location)
            if existing == nil { mode = .scaling(drag, handle: handle, frame: frame) }
            let pointer = snapper.snap(e.location).point
            // Scale in the box's own upright space, then turn back.
            let local = handle.scale(box: frame.box, grab: down.location.applying(frame.toLocal),
                                     pointer: pointer.applying(frame.toLocal), proportional: shift, fromCenter: option)
            drag.update(frame.toLocal.concatenating(local).concatenating(frame.toDocument), context)
            label = (ToolMath.sizeLabel(frame.box.applying(local).size, context.document.settings.units), e.location)
        case .rotating(let existing, let frame):
            guard existing != nil || isDrag else { return }
            let drag = existing ?? startTransform(context, near: down.location)
            if existing == nil { mode = .rotating(drag, frame: frame) }
            let c = frame.center
            var angle = ToolMath.angle(of: e.location - c) - ToolMath.angle(of: down.location - c)
            if shift { angle = ToolMath.snapAngle(angle, stepDegrees: 45) }
            drag.update(CGAffineTransform(rotationAngle: angle).around(c), context)
            label = (ToolMath.degreesLabel(-angle), e.location)
        case .marquee:
            mode = .marquee(CGRect(from: down.location, to: e.location))
        }
        context.invalidateOverlay()
    }

    func pointerUp(_ e: ToolEvent, _ context: any ToolContext) {
        defer {
            mode = .idle; down = nil; lastDrag = nil; label = nil
            snapper.end()
            context.invalidateOverlay()
        }
        guard let down else { return }
        switch mode {
        case .moving(let drag, _):
            let copying = drag.isCopying
            let t = drag.transform
            if drag.bake(context, scaleStrokes: context.options.scaleStrokes) {
                keepFrame(frameAtPress?.applying(t), context)
                context.commit(copying ? "Duplicate" : "Move")
            }
        case .scaling(let drag?, _, let frame):
            let t = drag.transform
            if drag.bake(context, scaleStrokes: context.options.scaleStrokes) {
                keepFrame(frame.applying(t), context)
                context.commit("Scale")
            }
        case .rotating(let drag?, let frame):
            let t = drag.transform
            if drag.bake(context, scaleStrokes: context.options.scaleStrokes) {
                keepFrame(frame.applying(t), context)
                context.commit("Rotate")
            }
        case .marquee(let rect):
            guard ToolMath.isDrag(from: down.viewLocation, to: e.viewLocation) else { return }
            let found = SceneIndex.shared(for: context).nodes(in: rect, deep: false, in: context.document)
            if e.modifiers.contains(.shift) {
                var selection = selectionAtPress
                for id in found { selection.toggle(id) }
                context.selection = selection
            } else {
                context.selection.set(found)
            }
        default:
            break
        }
    }

    /// After the tool moved, scaled or rotated the selection, its box keeps the angle it now stands at.
    private func keepFrame(_ frame: SelectionFrame?, _ context: any ToolContext) {
        if let frame, frame.isRotated { SelectionFrame.remember(angle: frame.angle, for: context) } else { SelectionFrame.forget(context) }
    }

    func pointerMoved(_ e: ToolEvent, _ context: any ToolContext) {
        var cursor = ToolCursor.arrow
        var hover: NodeID?
        let frame = context.options.showBoundingBox ? SelectionFrame.current(context) : nil
        if let frame, let handle = BoxHandle.hit(e.viewLocation, frame: frame, context: context) {
            cursor = handle.cursor
        } else if let frame, BoxHandle.isRotateZone(e.viewLocation, frame: frame, context: context) {
            cursor = .rotate
        } else {
            hover = SceneIndex.shared(for: context).pick(at: e.location, tolerance: ToolSupport.hitTolerance(context),
                                                         deep: e.modifiers.contains(.command), in: context.document)
            if let h = hover, context.selection.contains(h) { hover = nil; cursor = .move }
        }
        if hover != hovered || cursor != hoverCursor {
            hovered = hover
            hoverCursor = cursor
            context.invalidateOverlay()
        }
    }

    func modifiersChanged(_ modifiers: ToolModifiers, _ context: any ToolContext) {
        if let last = lastDrag { pointerDragged(ToolSupport.event(last, modifiers: modifiers), context) }
    }

    // MARK: Double-click and isolation

    private func doubleClick(_ e: ToolEvent, _ context: any ToolContext) {
        mode = .idle
        down = nil
        let tolerance = ToolSupport.hitTolerance(context)
        let hit = SceneIndex.shared(for: context).pick(at: e.location, tolerance: tolerance, deep: false, in: context.document)
        guard let hit, let node = context.document.node(hit) else {
            if context.isolatedGroup != nil { exitIsolation(context) }
            return
        }
        switch node.content {
        case .group:
            context.isolatedGroup = hit
            let inner = SceneIndex.shared(for: context).pick(at: e.location, tolerance: tolerance, deep: false, in: context.document)
            context.selection.set(inner.map { [$0] } ?? [])
        case .text(let t):
            context.selection.set([hit])
            context.beginTextEditing(hit, at: TextLayout.cached(for: t).characterIndex(at: e.location))
        default:
            break
        }
        context.invalidateOverlay()
    }

    private func exitIsolation(_ context: any ToolContext) {
        guard let group = context.isolatedGroup else { return }
        context.isolatedGroup = nil
        context.selection.set(context.document.contains(group) ? [group] : [])
        context.invalidateOverlay()
    }

    private func startTransform(_ context: any ToolContext, near point: CGPoint) -> TransformDrag {
        let drag = TransformDrag(selection: context.selection.nodes, in: context.document)
        snapper.begin(context, excluding: Set(drag.originals), near: point)
        return drag
    }

    // MARK: Keys

    func keyDown(_ key: ToolKey, modifiers: ToolModifiers, _ context: any ToolContext) -> Bool {
        switch key {
        case .up, .down, .left, .right:
            guard case .idle = mode, !context.selection.isEmpty else { return false }
            nudge(key, modifiers: modifiers, context)
            return true
        case .escape:
            if case .idle = mode {
                guard context.isolatedGroup != nil else { return false }
                exitIsolation(context)
                return true
            }
            cancel(context)
            return true
        default:
            return false
        }
    }

    /// Arrow keys move the selection by the keyboard increment (Shift: ten times), Option moves a copy.
    private func nudge(_ key: ToolKey, modifiers: ToolModifiers, _ context: any ToolContext) {
        let step = context.options.keyboardIncrement * (modifiers.contains(.shift) ? 10 : 1)
        let delta: CGPoint = switch key {
        case .up: CGPoint(x: 0, y: -step)
        case .down: CGPoint(x: 0, y: step)
        case .left: CGPoint(x: -step, y: 0)
        default: CGPoint(x: step, y: 0)
        }
        let copy = modifiers.contains(.option)
        if copy {
            var document = context.document, selection = context.selection
            guard DocumentCommands.perform(.duplicate, document: &document, selection: &selection) != nil else { return }
            context.document = document
            context.selection = selection
        }
        let ids = context.document.topLevel(context.selection.nodes).filter { context.document.isEditable($0) }
        guard !ids.isEmpty else { return }
        context.document.updateNodes(ids) { $0.apply(CGAffineTransform(translationX: delta.x, y: delta.y)) }
        context.commit(copy ? "Duplicate" : "Move")
        context.invalidateOverlay()
    }

    func cancel(_ context: any ToolContext) {
        switch mode {
        case .moving(let drag, _), .scaling(let drag?, _, _), .rotating(let drag?, _):
            drag.discard(context)
            ToolSupport.revert(context, keeping: selectionAtPress)
        case .marquee:
            context.selection = selectionAtPress
        default:
            break
        }
        mode = .idle; down = nil; lastDrag = nil; label = nil
        snapper.end()
        context.invalidateOverlay()
    }

    func deactivate(_ context: any ToolContext) {
        if case .idle = mode {} else { cancel(context) }
        hovered = nil
    }

    // MARK: Feedback

    func overlay(_ context: any ToolContext) -> [OverlayItem] {
        let document = context.document
        var items: [OverlayItem] = []
        if case .idle = mode { items += OverlayKit.hover(hovered, in: document) }

        var drag: TransformDrag?
        switch mode {
        case .moving(let d, _), .scaling(let d?, _, _), .rotating(let d?, _): drag = d
        default: break
        }
        let selected = context.document.topLevel(context.selection.nodes)
        if let drag {
            let t = drag.transform
            items += OverlayKit.selectionOutlines(drag.targets, in: document) { _ in t }
        } else {
            items += OverlayKit.selectionOutlines(selected, in: document)
        }
        if context.options.showBoundingBox, let key = selected.last {
            var frame: SelectionFrame?
            switch mode {
            case .scaling(_, _, let f), .rotating(_, let f): frame = f
            case .moving: frame = frameAtPress
            default: frame = SelectionFrame.current(context)
            }
            if let frame {
                let color = OverlayKit.layerColor(of: key, in: document)
                let t = drag?.transform ?? .identity
                if frame.isRotated || !t.isIdentity {
                    items.append(.path(frame.outline.applying(t), OverlayStyle(.selection, color: color)))
                    items.append(.handles(BoxHandle.allCases.map { frame.point($0).applying(t) }, .bounds, color: color))
                } else {
                    items += OverlayKit.boundingBox(frame.box, color: color)
                }
            }
        }
        if case .marquee(let rect) = mode, rect.width > 0 || rect.height > 0 { items.append(.rect(rect, .marquee)) }
        items += snapper.overlay
        if let label { items.append(.label(label.text, at: label.at)) }
        return items
    }

    func cursor(_ context: any ToolContext) -> ToolCursor {
        switch mode {
        case .scaling(_, let handle, _): handle.cursor
        case .rotating: .rotate
        case .moving: .move
        default: hoverCursor
        }
    }
}
