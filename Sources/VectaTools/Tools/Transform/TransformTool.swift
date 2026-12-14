// Rotate (R), Scale (S), Reflect (O) and Shear. A click sets the pivot (the selection's centre until then) and opens
// the tool's options dialog for an exact transform about it when the UI has one; a
// drag transforms about it with a live transform; Shift constrains; Option leaves the original and transforms
// a copy. Stroke widths scale when the Scale Strokes option is on.
import VectaCore

@MainActor
final class TransformTool: Tool {
    let id: ToolID

    private var down: ToolEvent?
    private var lastDrag: ToolEvent?
    private var drag: TransformDrag?
    private var movingPivot = false
    /// A pivot the user placed, valid while the selection it was placed for stays selected.
    private var customPivot: (point: CGPoint, selection: [NodeID])?
    private var shearAxis: ReflectAxis?
    private var label: (text: String, at: CGPoint)?
    private var selectionAtPress = Selection()
    private let snapper = Snapper()

    init(_ id: ToolID) { self.id = id }

    private var actionName: String {
        switch id {
        case .rotate: "Rotate"
        case .scale: "Scale"
        case .reflect: "Reflect"
        default: "Shear"
        }
    }

    /// The point transforms happen about.
    func pivot(_ context: any ToolContext) -> CGPoint? {
        if let custom = customPivot, custom.selection == context.selection.nodes { return custom.point }
        let bounds = ToolSupport.selectionBounds(context)
        return bounds.isNull ? nil : bounds.center
    }

    // MARK: Pointer

    func pointerDown(_ e: ToolEvent, _ context: any ToolContext) {
        guard !context.selection.isEmpty, let pivot = pivot(context) else { down = nil; return }
        down = e
        lastDrag = nil
        shearAxis = nil
        selectionAtPress = context.selection
        let viewPivot = context.viewport.documentToView(pivot, viewSize: context.viewSize)
        movingPivot = ToolMath.distance(viewPivot, e.viewLocation) <= ToolMath.handleRadius + 2
        snapper.begin(context, excluding: Set(context.document.topLevel(context.selection.nodes)), near: e.location)
    }

    func pointerDragged(_ e: ToolEvent, _ context: any ToolContext) {
        guard let down, let pivot = pivot(context) else { return }
        lastDrag = e
        if movingPivot {
            customPivot = (snapper.snap(e.location).point, context.selection.nodes)
            context.invalidateOverlay()
            return
        }
        guard drag != nil || ToolMath.isDrag(from: down.viewLocation, to: e.viewLocation) else { return }
        if drag == nil { drag = TransformDrag(selection: context.selection.nodes, in: context.document) }
        guard let drag else { return }
        let p = e.modifiers.contains(.shift) ? e.location : snapper.snap(e.location).point
        let t = transform(from: down.location, to: p, pivot: pivot, shift: e.modifiers.contains(.shift), context)
        drag.setCopying(e.modifiers.contains(.option), context)
        drag.update(t.transform, context)
        label = (t.label, e.location)
        context.invalidateOverlay()
    }

    func pointerUp(_ e: ToolEvent, _ context: any ToolContext) {
        defer { down = nil; lastDrag = nil; drag = nil; movingPivot = false; label = nil; snapper.end(); context.invalidateOverlay() }
        guard let down else { return }
        if let drag {
            let before = SelectionFrame.current(context), t = drag.transform
            if drag.bake(context, scaleStrokes: context.options.scaleStrokes) {
                // The Selection tool's box keeps the angle a rotation left the objects at.
                if let after = before?.applying(t), after.isRotated {
                    SelectionFrame.remember(angle: after.angle, for: context)
                } else {
                    SelectionFrame.forget(context)
                }
                context.commit(actionName)
            }
            return
        }
        if !movingPivot, !ToolMath.isDrag(from: down.viewLocation, to: e.viewLocation) {
            // A click sets the pivot there and asks for an exact transform about it.
            let point = snapper.snap(e.location).point
            customPivot = (point, context.selection.nodes)
            _ = context.requestOptions(for: id, at: point)
        }
    }

    /// The transform for a drag from `a` to `b` about `pivot`, and its read-out.
    private func transform(from a: CGPoint, to b: CGPoint, pivot c: CGPoint, shift: Bool,
                           _ context: any ToolContext) -> (transform: CGAffineTransform, label: String) {
        switch id {
        case .rotate:
            var angle = ToolMath.angle(of: b - c) - ToolMath.angle(of: a - c)
            if shift { angle = ToolMath.snapAngle(angle, stepDegrees: 45) }
            return (CGAffineTransform(rotationAngle: angle).around(c), ToolMath.degreesLabel(-angle))
        case .scale:
            let v0 = a - c, v = b - c
            var sx = abs(v0.x) > 1e-9 ? Double(v.x / v0.x) : 1
            var sy = abs(v0.y) > 1e-9 ? Double(v.y / v0.y) : 1
            if shift {
                let len2 = Double(v0.x * v0.x + v0.y * v0.y)
                let s = len2 > 1e-12 ? Double(v.x * v0.x + v.y * v0.y) / len2 : 1
                sx = s; sy = s
            }
            if abs(sx) < 1e-4 { sx = sx < 0 ? -1e-4 : 1e-4 }
            if abs(sy) < 1e-4 { sy = sy < 0 ? -1e-4 : 1e-4 }
            return (CGAffineTransform(scaleX: sx, y: sy).around(c), String(format: "W: %.0f%%  H: %.0f%%", sx * 100, sy * 100))
        case .reflect:
            var axis = ToolMath.angle(of: b - c)
            if shift { axis = ToolMath.snapAngle(axis, stepDegrees: ToolMath.constrainStep(context.options)) }
            return (ToolMath.reflection(axisAngle: axis).around(c), ToolMath.degreesLabel(-axis))
        default:
            let d = b - a
            let axis: ReflectAxis = shearAxis ?? (abs(d.x) >= abs(d.y) ? .horizontal : .vertical)
            if shift { shearAxis = axis }
            if axis == .horizontal {
                let arm = Double(a.y - c.y)
                let k = abs(arm) > 1e-9 ? Double(d.x) / arm : 0
                return (CGAffineTransform(a: 1, b: 0, c: k, d: 1, tx: 0, ty: 0).around(c), ToolMath.degreesLabel(atan(k)))
            } else {
                let arm = Double(a.x - c.x)
                let k = abs(arm) > 1e-9 ? Double(d.y) / arm : 0
                return (CGAffineTransform(a: 1, b: k, c: 0, d: 1, tx: 0, ty: 0).around(c), ToolMath.degreesLabel(atan(k)))
            }
        }
    }

    func modifiersChanged(_ modifiers: ToolModifiers, _ context: any ToolContext) {
        if let last = lastDrag { pointerDragged(ToolSupport.event(last, modifiers: modifiers), context) }
    }

    // MARK: Keys

    func keyDown(_ key: ToolKey, modifiers: ToolModifiers, _ context: any ToolContext) -> Bool {
        guard key == .escape, down != nil else { return false }
        cancel(context)
        return true
    }

    func cancel(_ context: any ToolContext) {
        if let drag {
            drag.discard(context)
            ToolSupport.revert(context, keeping: selectionAtPress)
        }
        drag = nil; down = nil; lastDrag = nil; movingPivot = false; label = nil
        snapper.end()
        context.invalidateOverlay()
    }

    func deactivate(_ context: any ToolContext) {
        if down != nil { cancel(context) }
    }

    // MARK: Feedback

    func overlay(_ context: any ToolContext) -> [OverlayItem] {
        let document = context.document
        var items: [OverlayItem]
        if let drag {
            let t = drag.transform
            items = OverlayKit.selectionOutlines(drag.targets, in: document) { _ in t }
        } else {
            items = OverlayKit.selectionOutlines(document.topLevel(context.selection.nodes), in: document)
        }
        if let p = pivot(context) { items.append(.handles([p], .pivot, color: nil)) }
        items += snapper.overlay
        if let label { items.append(.label(label.text, at: label.at)) }
        return items
    }

    func cursor(_ context: any ToolContext) -> ToolCursor {
        if movingPivot { return .move }
        if drag != nil, id == .rotate { return .rotate }
        return .crosshair
    }
}
