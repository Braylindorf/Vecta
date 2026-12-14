// Rectangle (M), Rounded Rectangle, Ellipse (L), Polygon, Star and Line Segment (\). Drag to draw a live shape;
// Shift squares, circles and constrains angles; Option draws from the centre; Space moves the shape while
// drawing; Up and Down change the side count, point count or corner radius; a click opens the tool's options dialog
// (`ToolContext.requestOptions`), or makes a default-sized shape when there is none.
import VectaCore

@MainActor
final class ShapeTool: Tool {
    let id: ToolID

    private var down: ToolEvent?
    private var start = CGPoint.zero
    private var last: ToolEvent?
    private var previousPointer = CGPoint.zero
    private var node: NodeID?
    private var shape: LiveShape?
    private var spaceDown = false
    /// Star inner radius held fixed while Command is down.
    private var heldInnerRadius: Double?
    private let snapper = Snapper()

    /// Size of the shape a plain click makes, in points.
    static let defaultSize = 100.0

    init(_ id: ToolID) { self.id = id }

    // MARK: Pointer

    func pointerDown(_ e: ToolEvent, _ context: any ToolContext) {
        down = e
        last = nil
        node = nil
        shape = nil
        heldInnerRadius = nil
        snapper.begin(context, near: e.location)
        start = snapper.snap(e.location).point
        previousPointer = e.location
    }

    func pointerDragged(_ e: ToolEvent, _ context: any ToolContext) {
        guard let down else { return }
        defer { previousPointer = e.location }
        if node == nil, !ToolMath.isDrag(from: down.viewLocation, to: e.viewLocation) { return }
        last = e
        if spaceDown { start = start + (e.location - previousPointer) }
        let constrained = e.modifiers.contains(.shift) && (id == .line || id == .polygon || id == .star)
        let current = constrained || spaceDown ? e.location : snapper.snap(e.location, from: id == .line ? start : nil).point
        apply(shape(from: start, to: current, e.modifiers, context), context)
    }

    func pointerUp(_ e: ToolEvent, _ context: any ToolContext) {
        defer { down = nil; last = nil; spaceDown = false; snapper.end(); context.invalidateOverlay() }
        guard down != nil else { return }
        if node == nil {
            // A click asks for exact dimensions; without a dialog it makes a default-sized shape at the pointer.
            if context.requestOptions(for: id, at: start) { return }
            apply(defaultShape(at: start, fromCenter: e.modifiers.contains(.option), options: context.options), context)
        }
        if case .star(_, let outer, let inner, _, _)? = shape, outer > 0 {
            context.options.starInnerRatio = inner / outer
        }
        guard node != nil else { return }
        context.commit(ToolSupport.shapeName(shape))
        node = nil
    }

    func modifiersChanged(_ modifiers: ToolModifiers, _ context: any ToolContext) {
        if let last { pointerDragged(ToolSupport.event(last, modifiers: modifiers), context) }
    }

    // MARK: Keys

    func keyDown(_ key: ToolKey, modifiers: ToolModifiers, _ context: any ToolContext) -> Bool {
        guard down != nil else { return false }
        switch key {
        case .space:
            spaceDown = true
            return true
        case .up, .down:
            let step = key == .up ? 1 : -1
            switch id {
            case .polygon: context.options.polygonSides = clamp(context.options.polygonSides + step, 3, 1000)
            case .star: context.options.starPoints = clamp(context.options.starPoints + step, 3, 1000)
            case .roundedRectangle: context.options.cornerRadius = max(0, context.options.cornerRadius + Double(step))
            default: return false
            }
            if let last { pointerDragged(last, context) }
            return true
        case .escape:
            cancel(context)
            return true
        default:
            return false
        }
    }

    func keyUp(_ key: ToolKey, modifiers: ToolModifiers, _ context: any ToolContext) -> Bool {
        guard key == .space, spaceDown else { return false }
        spaceDown = false
        return true
    }

    func cancel(_ context: any ToolContext) {
        guard down != nil else { return }
        let created = node != nil
        down = nil; last = nil; node = nil; shape = nil; spaceDown = false
        snapper.end()
        if created { ToolSupport.revert(context, keeping: context.selection) }
        context.invalidateOverlay()
    }

    // MARK: Shapes

    private func shape(from a: CGPoint, to b: CGPoint, _ modifiers: ToolModifiers, _ context: any ToolContext) -> LiveShape {
        let shift = modifiers.contains(.shift), option = modifiers.contains(.option)
        let options = context.options
        switch id {
        case .ellipse:
            return .ellipse(frame: ToolMath.dragRect(from: a, to: b, square: shift, fromCenter: option), rotation: 0)
        case .polygon, .star:
            let radius = ToolMath.distance(a, b)
            let rotation = shift ? 0 : ToolMath.angle(of: b - a) + .pi / 2
            if id == .polygon {
                return .polygon(center: a, radius: radius, sides: options.polygonSides, rotation: rotation)
            }
            var inner = radius * options.starInnerRatio
            if modifiers.contains(.command) {
                if heldInnerRadius == nil, case .star(_, _, let current, _, _)? = shape { heldInnerRadius = current }
                inner = min(heldInnerRadius ?? inner, radius)
            } else {
                heldInnerRadius = nil
            }
            return .star(center: a, outerRadius: radius, innerRadius: inner, points: options.starPoints, rotation: rotation)
        case .line:
            var end = b
            if shift { end = ToolMath.constrain(b, from: a, stepDegrees: ToolMath.constrainStep(options)) }
            let from = option ? ToolMath.mirror(end, through: a) : a
            return .line(from: from, to: end)
        default:
            let r = id == .roundedRectangle ? options.cornerRadius : 0
            return .rectangle(frame: ToolMath.dragRect(from: a, to: b, square: shift, fromCenter: option), cornerRadii: [r, r, r, r], rotation: 0)
        }
    }

    private func defaultShape(at p: CGPoint, fromCenter: Bool, options: ToolOptions) -> LiveShape {
        let s = Self.defaultSize
        let frame = fromCenter ? CGRect(x: p.x - s / 2, y: p.y - s / 2, width: s, height: s) : CGRect(x: p.x, y: p.y, width: s, height: s)
        switch id {
        case .ellipse: return .ellipse(frame: frame, rotation: 0)
        case .polygon: return .polygon(center: p, radius: s / 2, sides: options.polygonSides, rotation: 0)
        case .star: return .star(center: p, outerRadius: s / 2, innerRadius: s / 2 * options.starInnerRatio, points: options.starPoints, rotation: 0)
        case .line: return .line(from: p, to: CGPoint(x: p.x + s, y: p.y))
        default:
            let r = id == .roundedRectangle ? options.cornerRadius : 0
            return .rectangle(frame: frame, cornerRadii: [r, r, r, r], rotation: 0)
        }
    }

    /// Inserts the node on the first call, then reshapes it.
    private func apply(_ newShape: LiveShape, _ context: any ToolContext) {
        let shape = newShape
        self.shape = shape
        if let node {
            context.document.updateNode(node) { n in
                n.pathContent?.path = shape.path
                n.pathContent?.liveShape = shape
            }
        } else {
            let appearance = id == .line ? ToolSupport.lineAppearance(context) : context.currentAppearance
            let new = Node.shape(shape, appearance: appearance)
            guard context.insertOnTop(new) else { return }
            node = new.id
        }
        context.invalidateOverlay()
    }

    // MARK: Feedback

    func overlay(_ context: any ToolContext) -> [OverlayItem] {
        var items: [OverlayItem] = []
        if let node, let n = context.document.node(node) {
            items.append(.path(n.path ?? VectorPath(), OverlayKit.selectionStyle(for: node, in: context.document)))
            let bounds = n.path?.bounds ?? .null
            if let e = last, !bounds.isNull {
                let text: String
                if case .line(let a, let b)? = shape {
                    let angle = -ToolMath.angle(of: b - a)
                    text = "D: \(ToolMath.format(ToolMath.distance(a, b), context.document.settings.units))  \(ToolMath.degreesLabel(angle))"
                } else {
                    text = ToolMath.sizeLabel(bounds.size, context.document.settings.units)
                }
                items.append(.label(text, at: e.location))
            }
        } else {
            for id in context.selection.nodes.prefix(OverlayKit.outlineLimit) {
                guard let n = context.document.node(id) else { continue }
                items.append(.path(OverlayKit.outline(of: n), OverlayKit.selectionStyle(for: id, in: context.document)))
            }
        }
        items += snapper.overlay
        return items
    }

    func pointerMoved(_ e: ToolEvent, _ context: any ToolContext) {
        if !snapper.isActive { snapper.begin(context, near: e.location) }
        snapper.snap(e.location)
        context.invalidateOverlay()
    }

    func deactivate(_ context: any ToolContext) {
        if down != nil { cancel(context) }
        snapper.end()
    }

    func cursor(_ context: any ToolContext) -> ToolCursor { .crosshair }
}
