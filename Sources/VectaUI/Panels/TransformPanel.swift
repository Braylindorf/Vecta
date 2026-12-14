import SwiftUI
import VectaCore
import VectaTools

struct TransformPanel: View {
    var body: some View { PanelForm { TransformControls() } }
}

struct TransformControls: View {
    @Environment(EditorSession.self) private var session
    @State private var reference: ReferencePoint = .center
    @State private var constrained = false

    var body: some View {
        let summary = session.selectionSummary
        let _ = session.commitRevision
        let _ = session.selectionRevision
        let bounds = summary.bounds ?? .zero
        let pivot = reference.point(in: bounds)
        let units = session.document.settings.units
        let reason = summary.bounds == nil ? "Select an object with geometry." : nil
        let rotation = selectionRotation()
        VStack(spacing: Theme.space2) {
            HStack(alignment: .center, spacing: Theme.space3) {
                ReferencePicker(value: $reference)
                VStack(spacing: Theme.space1) {
                    NumberRow(title: "X", value: pivot.x, unit: .length(units)) {
                        session.run(.move(dx: $0 - pivot.x, dy: 0, copy: false))
                    }
                    NumberRow(title: "Y", value: pivot.y, unit: .length(units)) {
                        session.run(.move(dx: 0, dy: $0 - pivot.y, copy: false))
                    }
                }
            }
            HStack(spacing: Theme.space3) {
                PanelIcon(symbol: constrained ? "link" : "link.badge.plus", label: "Constrain Proportions", selected: constrained) {
                    constrained.toggle()
                }
                .frame(width: Theme.space5 * 3)
                VStack(spacing: Theme.space1) {
                    dimension("W", size: bounds.width, unit: units) { factor in
                        session.run(.scale(x: factor, y: constrained ? factor : 1, pivot: pivot, copy: false))
                    }
                    dimension("H", size: bounds.height, unit: units) { factor in
                        session.run(.scale(x: constrained ? factor : 1, y: factor, pivot: pivot, copy: false))
                    }
                }
            }
            NumberRow(title: rotation == nil ? "Rotate By" : "Rotation", value: rotation ?? 0,
                      range: -360...360, unit: .degrees, resetsAfterApply: rotation == nil) {
                session.run(.rotate(degrees: $0 - (rotation ?? 0), pivot: pivot, copy: false))
            }
            .disabled(!session.availability(of: .rotate(degrees: 1, pivot: pivot, copy: false)).enabled)
            .help(session.availability(of: .rotate(degrees: 1, pivot: pivot, copy: false)).reason ?? "Clockwise rotation")
            HStack {
                flip("Flip Horizontally", axis: .vertical, pivot: pivot,
                     symbol: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                flip("Flip Vertically", axis: .horizontal, pivot: pivot,
                     symbol: "arrow.up.and.down.righttriangle.up.righttriangle.down")
                Spacer()
                Menu("Transform") {
                    Button("Move…") { session.dialog = .move }
                    Button("Rotate…") { session.dialog = .rotate }
                    Button("Scale…") { session.dialog = .scale }
                    Button("Reflect…") { session.dialog = .reflect }
                    Button("Shear…") { session.dialog = .shear }
                }
            }
        }
        .disabled(reason != nil)
        .help(reason ?? "Transform the selection")
    }

    private func flip(_ title: String, axis: ReflectAxis, pivot: CGPoint, symbol: String) -> some View {
        let command = EditCommand.reflect(axis, pivot: pivot, copy: false)
        let availability = session.availability(of: command)
        return PanelIcon(symbol: symbol, label: title,
                         unavailable: availability.enabled ? nil : availability.reason ?? "Select an object to flip.") {
            session.run(command)
        }
    }

    private func dimension(_ title: String, size: Double, unit: MeasurementUnit, apply: @escaping (Double) -> Void) -> some View {
        let reason = size == 0 ? "This dimension is zero." :
            session.availability(of: .scale(x: 2, y: 2, pivot: nil, copy: false)).reason
        return NumberRow(title: title, value: size, range: 0.001...1_000_000, unit: .length(unit, reference: size)) { apply($0 / size) }
            .disabled(reason != nil)
            .help(reason ?? "Scale selection in document units")
    }

    private func selectionRotation() -> Double? {
        guard session.selection.count == 1, let id = session.selection.nodes.first, let node = session.document.node(id) else { return nil }
        if let shape = node.pathContent?.liveShape {
            let angle: Double = switch shape {
            case .rectangle(_, _, let rotation), .ellipse(_, let rotation), .polygon(_, _, _, let rotation),
                 .star(_, _, _, _, let rotation): rotation
            case .line(let a, let b): atan2(b.y - a.y, b.x - a.x)
            }
            return angle.truncatingRemainder(dividingBy: 2 * .pi) * 180 / .pi
        }
        if let t = node.text?.transform ?? node.image?.transform { return atan2(t.b, t.a) * 180 / .pi }
        return nil
    }
}
