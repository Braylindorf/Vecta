// The Artboard tool (Shift-O): drag on the pasteboard to make an artboard, drag an artboard to move it with its
// artwork (Option duplicates both), drag its handles to resize it, Delete removes the active one (never the
// last). Every action is one history step.
import VectaCore

@MainActor
final class ArtboardTool: Tool {
    let id = ToolID.artboard

    private enum Mode {
        case idle
        case creating(CGRect?)
        case moving(index: Int, original: CGRect, artwork: TransformDrag?, copyIndex: Int?, dragged: Bool)
        case resizing(index: Int, handle: BoxHandle, original: CGRect)
    }

    private var mode = Mode.idle
    private var down: ToolEvent?
    private var lastDrag: ToolEvent?
    /// The artboard Delete and the handles act on.
    private(set) var active: NodeID?
    private var hoverCursor = ToolCursor.crosshair
    private let snapper = Snapper()

    func activate(_ context: any ToolContext) {
        if active.flatMap({ id in context.document.artboards.first { $0.id == id } }) == nil { active = context.document.artboards.first?.id }
        context.invalidateOverlay()
    }

    private func activeIndex(_ context: any ToolContext) -> Int? {
        guard let active else { return nil }
        return context.document.artboards.firstIndex { $0.id == active }
    }

    // MARK: Pointer

    func pointerDown(_ e: ToolEvent, _ context: any ToolContext) {
        down = e
        lastDrag = nil
        if let i = activeIndex(context), let handle = BoxHandle.hit(e.viewLocation, box: context.document.artboards[i].frame, context: context) {
            mode = .resizing(index: i, handle: handle, original: context.document.artboards[i].frame)
            snapper.begin(context, excludingArtboards: [context.document.artboards[i].id], near: e.location)
            return
        }
        if let i = context.document.artboards.lastIndex(where: { $0.frame.contains(e.location) }) {
            active = context.document.artboards[i].id
            mode = .moving(index: i, original: context.document.artboards[i].frame, artwork: nil, copyIndex: nil, dragged: false)
            context.invalidateOverlay()
            return
        }
        snapper.begin(context, near: e.location)
        mode = .creating(nil)
    }

    func pointerDragged(_ e: ToolEvent, _ context: any ToolContext) {
        guard let down else { return }
        lastDrag = e
        let isDrag = ToolMath.isDrag(from: down.viewLocation, to: e.viewLocation)
        let shift = e.modifiers.contains(.shift), option = e.modifiers.contains(.option)
        switch mode {
        case .idle:
            return
        case .creating(let rect):
            guard rect != nil || isDrag else { return }
            let start = snapper.snap(down.location).point
            let end = snapper.snap(e.location).point
            mode = .creating(ToolMath.dragRect(from: start, to: end, square: shift, fromCenter: option))
        case .moving(let index, let original, var artwork, var copyIndex, let dragged):
            guard dragged || isDrag else { return }
            if !dragged {
                artwork = TransformDrag(selection: artworkIDs(on: original, context), in: context.document)
                snapper.begin(context, excluding: Set(artwork?.originals ?? []),
                              excludingArtboards: [context.document.artboards[index].id], near: down.location)
            }
            // Option moves a duplicate of the artboard and its artwork.
            if option, copyIndex == nil {
                var copy = context.document.artboards[index]
                copy.id = .make()
                copy.name = "\(copy.name) copy"
                context.document.artboards.append(copy)
                copyIndex = context.document.artboards.count - 1
            } else if !option, let c = copyIndex {
                context.document.artboards.remove(at: c)
                copyIndex = nil
            }
            artwork?.setCopying(option, context)
            var delta = e.location - down.location
            if shift { delta = ToolMath.constrain(delta, from: .zero, stepDegrees: ToolMath.constrainStep(context.options)) } else {
                delta = snapper.snapMove(bounds: original, grab: down.location, delta: delta)
            }
            let moved = original.offsetBy(dx: delta.x, dy: delta.y)
            context.document.artboards[index].frame = copyIndex == nil ? moved : original
            if let c = copyIndex { context.document.artboards[c].frame = moved }
            artwork?.update(CGAffineTransform(translationX: delta.x, y: delta.y), context)
            mode = .moving(index: index, original: original, artwork: artwork, copyIndex: copyIndex, dragged: true)
        case .resizing(let index, let handle, let original):
            let p = snapper.snap(e.location).point
            let t = handle.scale(box: original, grab: down.location, pointer: p, proportional: shift, fromCenter: option)
            context.document.artboards[index].frame = original.applying(t).standardized
        }
        context.invalidateOverlay()
    }

    func pointerUp(_ e: ToolEvent, _ context: any ToolContext) {
        defer { mode = .idle; down = nil; lastDrag = nil; snapper.end(); context.invalidateOverlay() }
        switch mode {
        case .creating(let rect?) where rect.width >= 1 && rect.height >= 1:
            let board = Artboard(name: nextName(context.document), frame: rect)
            context.document.artboards.append(board)
            active = board.id
            context.commit("New Artboard")
        case .moving(let index, let original, let artwork, let copyIndex, true):
            artwork?.bake(context, scaleStrokes: false)
            if let c = copyIndex {
                active = context.document.artboards[c].id
                context.commit("Duplicate Artboard")
            } else if context.document.artboards[index].frame != original {
                context.commit("Move Artboard")
            }
        case .resizing(let index, _, let original):
            if context.document.artboards[index].frame != original { context.commit("Resize Artboard") }
        default:
            break
        }
    }

    /// Top-level objects whose centre lies on the artboard: what moves with it.
    private func artworkIDs(on frame: CGRect, _ context: any ToolContext) -> [NodeID] {
        let index = SceneIndex.shared(for: context)
        return index.candidates(in: frame).map { index.entries[$0] }
            .filter { frame.contains($0.geometry.center) && context.document.isEditable($0.id) }
            .map(\.id)
    }

    private func nextName(_ document: Document) -> String {
        let used = Set(document.artboards.map(\.name))
        var n = document.artboards.count + 1
        while used.contains("Artboard \(n)") { n += 1 }
        return "Artboard \(n)"
    }

    func pointerMoved(_ e: ToolEvent, _ context: any ToolContext) {
        var cursor = ToolCursor.crosshair
        if let i = activeIndex(context), let handle = BoxHandle.hit(e.viewLocation, box: context.document.artboards[i].frame, context: context) {
            cursor = handle.cursor
        } else if context.document.artboards.contains(where: { $0.frame.contains(e.location) }) {
            cursor = .move
        }
        if cursor != hoverCursor { hoverCursor = cursor; context.invalidateOverlay() }
    }

    func modifiersChanged(_ modifiers: ToolModifiers, _ context: any ToolContext) {
        if let last = lastDrag { pointerDragged(ToolSupport.event(last, modifiers: modifiers), context) }
    }

    // MARK: Keys

    func keyDown(_ key: ToolKey, modifiers: ToolModifiers, _ context: any ToolContext) -> Bool {
        switch key {
        case .delete:
            guard case .idle = mode, let i = activeIndex(context) else { return false }
            guard context.document.artboards.count > 1 else {
                context.showMessage("A document needs at least one artboard.")
                return true
            }
            context.document.artboards.remove(at: i)
            active = context.document.artboards[min(i, context.document.artboards.count - 1)].id
            context.commit("Delete Artboard")
            context.invalidateOverlay()
            return true
        case .escape:
            if case .idle = mode { return false }
            cancel(context)
            return true
        default:
            return false
        }
    }

    func cancel(_ context: any ToolContext) {
        switch mode {
        case .moving(_, _, let artwork, _, true):
            artwork?.discard(context)
            ToolSupport.revert(context, keeping: context.selection)
        case .resizing:
            ToolSupport.revert(context, keeping: context.selection)
        default:
            break
        }
        mode = .idle; down = nil; lastDrag = nil
        snapper.end()
        context.invalidateOverlay()
    }

    func deactivate(_ context: any ToolContext) {
        if case .idle = mode {} else { cancel(context) }
    }

    // MARK: Feedback

    func overlay(_ context: any ToolContext) -> [OverlayItem] {
        var items: [OverlayItem] = []
        let labelOffset = 4 * context.pointsPerPixel
        for board in context.document.artboards {
            let isActive = board.id == active
            items.append(.rect(board.frame, OverlayStyle(.artboard, width: isActive ? 2 : 1)))
            items.append(.label(board.name, at: CGPoint(x: board.frame.minX, y: board.frame.minY - labelOffset)))
            if isActive { items.append(.handles(BoxHandle.allCases.map { $0.point(in: board.frame) }, .bounds, color: nil)) }
        }
        if case .creating(let rect?) = mode {
            items.append(.rect(rect, OverlayStyle(.artboard, width: 2, isDashed: true)))
            if let e = lastDrag { items.append(.label(ToolMath.sizeLabel(rect.size, context.document.settings.units), at: e.location)) }
        }
        if case .resizing(let i, _, _) = mode, let e = lastDrag, i < context.document.artboards.count {
            items.append(.label(ToolMath.sizeLabel(context.document.artboards[i].frame.size, context.document.settings.units), at: e.location))
        }
        items += snapper.overlay
        return items
    }

    func cursor(_ context: any ToolContext) -> ToolCursor {
        switch mode {
        case .resizing(_, let handle, _): handle.cursor
        case .moving(_, _, _, _, true): .move
        default: hoverCursor
        }
    }
}
