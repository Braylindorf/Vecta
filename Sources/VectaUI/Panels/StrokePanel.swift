import SwiftUI
import VectaCore

struct StrokePanel: View {
    @Environment(EditorSession.self) private var session

    var body: some View {
        let _ = session.selectionSummary
        PanelForm {
            LabeledContent("Stroke") { SessionPaintWell(target: .stroke) }
            if let stroke = session.panelPaintAppearance.stroke {
                StrokeControls(stroke: stroke, unit: .length(session.document.settings.units), edit: session.editPanelStroke)
            }
        }
    }
}

private enum WidthProfilePreset: String, CaseIterable {
    case uniform, tapered, pointed, bulge, custom

    var stops: [WidthStop] {
        switch self {
        case .uniform, .custom: []
        case .tapered: [stop(0, 1), stop(1, 0)]
        case .pointed: [stop(0, 0), stop(0.5, 1), stop(1, 0)]
        case .bulge: [stop(0, 0.4), stop(0.5, 1.4), stop(1, 0.4)]
        }
    }

    private func stop(_ position: Double, _ width: Double) -> WidthStop {
        WidthStop(position: position, left: width, right: width)
    }
}

struct StrokeControls: View {
    let stroke: Stroke
    let unit: FieldUnit
    let edit: (String, (inout Stroke) -> Void) -> Void

    var body: some View {
        NumberRow(title: "Weight", value: stroke.width, range: 0...10_000, unit: unit) {
            set("Stroke Weight", \.width, $0)
        }
        EnumPicker(title: "Cap", values: LineCap.allCases, value: binding("Stroke Cap", \.cap))
        EnumPicker(title: "Join", values: LineJoin.allCases, value: binding("Stroke Join", \.join))
        NumberRow(title: "Miter Limit", value: stroke.miterLimit, range: 1...1000) { set("Miter Limit", \.miterLimit, $0) }
            .disabled(stroke.join != .miter)
            .help(stroke.join == .miter ? "Maximum miter length relative to weight" : "Choose Miter join to set a limit.")
        EnumPicker(title: "Alignment", values: StrokeAlignment.allCases, value: binding("Stroke Alignment", \.alignment))
        Divider()
        Toggle("Dashed Line", isOn: Binding(get: { !stroke.dashes.isEmpty }, set: { on in
            set("Dashed Line", \.dashes, on ? [6, 3] : [])
        }))
        if !stroke.dashes.isEmpty {
            ForEach(0..<3) { pair in
                HStack(spacing: Theme.space1) {
                    Text("\(pair + 1)").foregroundStyle(Theme.muted)
                    Spacer(minLength: Theme.space1)
                    dashField("Dash", pair * 2)
                    dashField("Gap", pair * 2 + 1)
                }
            }
            NumberRow(title: "Dash Offset", value: stroke.dashPhase, unit: unit) { set("Dash Offset", \.dashPhase, $0) }
        }
        Divider()
        HStack {
            Text("Arrowheads").font(Theme.textHeading)
            Spacer()
            PanelIcon(symbol: "arrow.left.arrow.right", label: "Swap Arrowheads",
                      unavailable: stroke.startArrow == stroke.endArrow ? "Choose different start and end arrowheads." : nil) {
                edit("Swap Arrowheads") {
                    let start = $0.startArrow
                    $0.startArrow = $0.endArrow
                    $0.endArrow = start
                }
            }
        }
        EnumPicker(title: "Start", values: Arrowhead.allCases, value: binding("Start Arrowhead", \.startArrow))
        EnumPicker(title: "End", values: Arrowhead.allCases, value: binding("End Arrowhead", \.endArrow))
        NumberRow(title: "Arrowhead Scale", value: stroke.arrowScale, range: 0.01...20, unit: .percent) {
            set("Arrowhead Scale", \.arrowScale, $0)
        }
        .disabled(stroke.startArrow == .none && stroke.endArrow == .none)
        .help(stroke.startArrow == .none && stroke.endArrow == .none ? "Choose an arrowhead first." : "Scale both arrowheads")
        let presets = WidthProfilePreset.allCases.filter { $0 != .custom }
        let profile = presets.first { $0.stops == stroke.widthProfile } ?? .custom
        EnumPicker(title: "Width Profile", values: profile == .custom ? presets + [.custom] : presets,
                   value: Binding(get: { profile }, set: { if $0 != .custom { set("Width Profile", \.widthProfile, $0.stops) } }))
    }

    private func binding<Value>(_ name: String, _ key: WritableKeyPath<Stroke, Value>) -> Binding<Value> {
        Binding(get: { stroke[keyPath: key] }, set: { set(name, key, $0) })
    }

    private func set<Value>(_ name: String, _ key: WritableKeyPath<Stroke, Value>, _ value: Value) {
        edit(name) { $0[keyPath: key] = value }
    }

    private func dashField(_ title: String, _ index: Int) -> some View {
        let value = stroke.dashes.indices.contains(index) ? stroke.dashes[index] : 0
        return VStack(alignment: .trailing, spacing: 0) {
            Text(title).font(Theme.textCaption).foregroundStyle(Theme.muted)
            NumberField(title: title, value: value, range: 0...10_000, unit: unit) { next in
                edit("Change Dash Pattern") { stroke in
                    var pattern = stroke.dashes
                    while pattern.count <= index { pattern.append(0) }
                    pattern[index] = next
                    if !pattern.count.isMultiple(of: 2) { pattern.append(0) }
                    while pattern.count > 2 && pattern.suffix(2).allSatisfy({ $0 == 0 }) { pattern.removeLast(2) }
                    if pattern.prefix(2).allSatisfy({ $0 == 0 }) && pattern.count == 2 { pattern = [] }
                    stroke.dashes = pattern
                }
            }
        }
    }
}
