// The Eyedropper (I): click an object to copy its appearance to the selection and to the toolbar's current
// appearance. Shift takes only the fill colour; Option applies the selection's appearance to the clicked object.
// Copied colours are made native to the document (an RGB colour pasted into a CMYK document is separated through
// its press profile; process inks become RGB in an RGB document).
import VectaCore

@MainActor
final class EyedropperTool: Tool {
    let id = ToolID.eyedropper
    private var modifiers: ToolModifiers = []

    func pointerDown(_ e: ToolEvent, _ context: any ToolContext) {
        modifiers = e.modifiers
        let index = SceneIndex.shared(for: context)
        guard let sourceID = index.pick(at: e.location, tolerance: ToolSupport.hitTolerance(context), deep: true, in: context.document),
              let source = context.document.node(sourceID) else { return }

        if e.modifiers.contains(.option) {
            // Apply the key object's appearance to the clicked one.
            guard let key = context.selection.nodes.last, key != sourceID,
                  let appearance = context.document.node(key).map({ ToolSupport.conformed($0.appearance, context) }),
                  appearance != source.appearance else { return }
            context.document.updateNode(sourceID) { $0.appearance = appearance }
            context.commit("Eyedropper")
            return
        }

        let fillOnly = e.modifiers.contains(.shift)
        let sampled = ToolSupport.conformed(source.appearance, context)
        let sampledFill = sampled.fill?.paint
        if fillOnly {
            if let paint = sampledFill {
                var current = context.currentAppearance
                var fill = current.fill ?? Fill(paint)
                fill.paint = paint
                current.fill = fill
                context.currentAppearance = current
            }
        } else {
            context.currentAppearance = sampled
        }

        var targets: [NodeID] = []
        func visit(_ node: Node) {
            switch node.content {
            case .group(let g): g.children.forEach(visit)
            case .path, .text: if node.id != sourceID { targets.append(node.id) }
            case .image: break
            }
        }
        for id in context.selection.nodes where context.document.isEditable(id) {
            if let node = context.document.node(id) { visit(node) }
        }
        var changed = false
        for id in targets {
            guard let before = context.document.node(id)?.appearance else { continue }
            var after = before
            if fillOnly {
                guard let paint = sampledFill else { continue }
                var fill = after.fill ?? Fill(paint)
                fill.paint = paint
                after.fill = fill
            } else {
                after = sampled
            }
            guard after != before else { continue }
            context.document.updateNode(id) { $0.appearance = after }
            changed = true
        }
        if changed { context.commit("Eyedropper") }
        context.invalidateOverlay()
    }

    func modifiersChanged(_ modifiers: ToolModifiers, _ context: any ToolContext) { self.modifiers = modifiers }

    func overlay(_ context: any ToolContext) -> [OverlayItem] {
        OverlayKit.selectionOutlines(context.document.topLevel(context.selection.nodes), in: context.document)
    }

    func cursor(_ context: any ToolContext) -> ToolCursor { .eyedropper }
}
