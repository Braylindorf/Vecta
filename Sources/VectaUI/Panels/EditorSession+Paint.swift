import SwiftUI
import VectaCore

extension EditorSession {
    var panelAppearance: Appearance { selectionSummary.appearance ?? currentAppearance }

    var panelPaintAppearance: Appearance {
        let summary = selectionSummary
        if summary.kind == .mixed, let paintable = selection.nodes.reversed().lazy.compactMap({ self.document.node($0) })
            .first(where: \.supportsPanelPaint) { return paintable.appearance }
        return panelAppearance
    }

    var panelPaintUnavailable: String? {
        switch selectionSummary.kind {
        case .none, .path, .text: nil
        case .group, .clipGroup, .image: "Select a path or text object to edit its paint."
        case .mixed:
            selection.nodes.contains { document.node($0)?.supportsPanelPaint == true }
                ? nil : "Select a path or text object to edit its paint."
        }
    }

    var panelPaint: Paint? { panelPaint(for: paintTarget) }

    func panelPaint(for target: PaintTarget) -> Paint? {
        target == .fill ? panelPaintAppearance.fill?.paint : panelPaintAppearance.stroke?.paint
    }

    func editAppearance(_ name: String, paintsOnly: Bool = false, _ change: (inout Appearance) -> Void) {
        if selection.isEmpty {
            change(&currentAppearance)
        } else {
            perform(name) { document, selection in
                var changed = false
                for id in document.topLevel(selection.nodes) {
                    guard let node = document.node(id), !paintsOnly || node.supportsPanelPaint else { continue }
                    var appearance = node.appearance
                    change(&appearance)
                    guard appearance != node.appearance else { continue }
                    document.updateNode(id) { $0.appearance = appearance }
                    changed = true
                }
                return changed
            }
        }
    }

    func setPanelPaint(_ paint: Paint?, for target: PaintTarget? = nil, fitGradient: Bool = false) {
        let target = target ?? paintTarget
        let stored = paint.flatMap(panelPaintForStorage)
        guard paint == nil || stored != nil else {
            showMessage("The document profiles could not convert this paint.")
            return
        }
        let paint = fitGradient ? stored?.placed(in: selectionSummary.bounds) : stored
        editAppearance(target == .fill ? "Set Fill" : "Set Stroke", paintsOnly: true) {
            $0.setPanelPaint(paint, for: target)
        }
    }

    func editPanelStroke(_ name: String, _ change: (inout Stroke) -> Void) {
        editAppearance(name, paintsOnly: true) {
            guard var stroke = $0.stroke else { return }
            change(&stroke)
            $0.stroke = stroke
        }
    }

    /// Swaps paints while preserving stroke geometry and the attributes of existing paint items.
    public func swapPanelPaints() {
        editAppearance("Swap Fill and Stroke", paintsOnly: true) {
            let fill = $0.fill?.paint
            let stroke = $0.stroke?.paint
            let newFill = stroke.flatMap(panelPaintForStorage)
            let newStroke = fill.flatMap(panelPaintForStorage)
            guard (stroke == nil || newFill != nil), (fill == nil || newStroke != nil) else { return }
            $0.setPanelPaint(newFill, for: .fill)
            $0.setPanelPaint(newStroke, for: .stroke)
        }
    }

    /// Restores the standard white fill and black stroke.
    public func resetPanelPaints() {
        guard let white = panelStandardColor(white: true), let black = panelStandardColor(white: false) else { return }
        editAppearance("Default Fill and Stroke", paintsOnly: true) {
            $0.fills = [Fill(.solid(white))]
            $0.strokes = [Stroke(.solid(black))]
        }
    }

    /// Clears the fill or stroke selected by the paint target.
    public func clearPanelPaint() { setPanelPaint(nil) }

    func editSelectedNodes(_ name: String, _ change: (inout Node) -> Void) {
        perform(name) { document, selection in
            var changed = false
            for id in document.topLevel(selection.nodes) {
                guard let previous = document.node(id) else { continue }
                var next = previous
                change(&next)
                guard !next.matchesPanelValue(previous) else { continue }
                document.updateNode(id) { $0 = next }
                changed = true
            }
            return changed
        }
    }
}

private extension Node {
    var supportsPanelPaint: Bool {
        switch content {
        case .path, .text: true
        case .group, .image: false
        }
    }

    func matchesPanelValue(_ other: Node) -> Bool {
        self == other || (
            id == other.id && name == other.name && isVisible == other.isVisible && isLocked == other.isLocked
                && opacity == other.opacity && blendMode == other.blendMode
                && appearance == other.appearance && content == other.content
        )
    }
}

extension Appearance {
    mutating func setPanelPaint(_ paint: Paint?, for target: EditorSession.PaintTarget) {
        switch target {
        case .fill:
            guard let paint else { fill = nil; return }
            var item = fill ?? Fill(paint)
            item.paint = paint
            fill = item
        case .stroke:
            guard let paint else { stroke = nil; return }
            var item = stroke ?? Stroke(paint)
            item.paint = paint
            stroke = item
        }
    }
}

extension Paint {
    func placed(in bounds: CGRect?) -> Paint {
        guard case .gradient(var gradient) = self, let bounds, !bounds.isNull else { return self }
        let vector = CGPoint(x: gradient.end.x - gradient.start.x, y: gradient.end.y - gradient.start.y)
        let angle = atan2(vector.y, vector.x)
        let length = max(1, hypot(bounds.width * cos(angle), bounds.height * sin(angle)))
        let size = gradient.kind == .radial ? length / 2 : length
        let dx = cos(angle) * size
        let dy = sin(angle) * size
        gradient.start = gradient.kind == .radial ? bounds.center : CGPoint(x: bounds.midX - dx / 2, y: bounds.midY - dy / 2)
        gradient.end = CGPoint(x: gradient.start.x + dx, y: gradient.start.y + dy)
        return .gradient(gradient)
    }

    static func panelGradient(in bounds: CGRect?) -> Paint {
        let seed = Gradient.blackToWhite(from: .zero, to: CGPoint(x: 72, y: 0))
        return Paint.gradient(seed).placed(in: bounds)
    }
}

/// Owns one control gesture. A selection edit uses the existing session preview and history entry points.
final class AppearanceGesture {
    private var baseline: Appearance?
    private var entry: UUID?
    private var selected: Selection?
    private var targets: Set<NodeID> = []
    private var changed = false

    func begin(_ session: EditorSession) {
        session.endPendingToolEdits()
        entry = session.history.current.id
        selected = session.selection
        targets = Set(session.document.topLevel(session.selection.nodes))
        baseline = session.selection.isEmpty ? session.currentAppearance : nil
        changed = false
    }

    func preview(_ session: EditorSession, paintsOnly: Bool = false, change: (inout Node) -> Void, defaults: (inout Appearance) -> Void = { _ in }) {
        guard entry == session.history.current.id, selected == session.selection else { return }
        if baseline != nil {
            defaults(&session.currentAppearance)
        } else {
            session.previewSelection { node in
                guard targets.contains(node.id), !paintsOnly || node.supportsPanelPaint else { return }
                var next = node
                change(&next)
                if !next.matchesPanelValue(node) {
                    node = next
                    changed = true
                }
            }
        }
    }

    func finish(_ session: EditorSession, _ name: String) {
        if entry == session.history.current.id, changed {
            let original = session.committedDocument
            let differs = targets.contains { id in
                guard let before = original.node(id), let after = session.document.node(id) else { return true }
                return !after.matchesPanelValue(before)
            }
            if differs { session.commit(name) }
            else { restoreSelectionAfterRevert(session) }
        }
        clear()
    }

    func cancel(_ session: EditorSession) {
        if entry == session.history.current.id {
            if let baseline { session.currentAppearance = baseline }
            else if changed { restoreSelectionAfterRevert(session) }
        }
        clear()
    }

    private func restoreSelectionAfterRevert(_ session: EditorSession) {
        let current = session.selection
        session.revert()
        session.selection = current
    }

    private func clear() {
        baseline = nil
        entry = nil
        selected = nil
        targets.removeAll()
        changed = false
    }
}
