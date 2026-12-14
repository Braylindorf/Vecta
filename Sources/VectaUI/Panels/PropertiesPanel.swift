import SwiftUI
import VectaCore
import VectaTools

struct PropertiesPanel: View {
    @Environment(EditorSession.self) private var session

    var body: some View {
        let _ = session.commitRevision
        let _ = session.selectionRevision
        let summary = session.selectionSummary
        let liveShape = session.selection.count == 1
            ? session.selection.nodes.first.flatMap { session.document.node($0)?.pathContent?.liveShape } : nil
        PanelForm {
            if summary.count == 0 && session.activeTextEditor == nil {
                DocumentControls()
            } else {
                if summary.bounds != nil {
                    PanelSection("Transform") { TransformControls() }
                    Divider()
                }
                PanelSection("Appearance") {
                    HStack {
                        Text("Fill")
                        SessionPaintWell(target: .fill)
                        Spacer()
                        Text("Stroke")
                        SessionPaintWell(target: .stroke)
                        StrokeWeightField()
                    }
                    ObjectOpacityControls(showsSlider: false)
                }
                if let liveShape {
                    Divider()
                    LiveShapeControls(shape: liveShape)
                }
                if summary.kind == .text || session.activeTextEditor != nil {
                    Divider()
                    CharacterControls()
                }
                Divider()
                PanelSection("Quick Actions") {
                    HStack(spacing: Theme.space1) {
                        CommandButton(command: .group, symbol: "square.stack")
                        CommandButton(command: .ungroup, symbol: "square.on.square")
                        CommandButton(command: .expand, symbol: "arrow.up.left.and.arrow.down.right")
                        Spacer()
                        Menu("Arrange") {
                            commandMenu(.bringToFront)
                            commandMenu(.bringForward)
                            commandMenu(.sendBackward)
                            commandMenu(.sendToBack)
                        }
                    }
                    if summary.count > 1 {
                        Menu("Pathfinder") {
                            ForEach(PathfinderOperation.allCases, id: \.self) { commandMenu(.pathfinder($0)) }
                        }
                    }
                }
            }
        }
    }

    private func commandMenu(_ command: EditCommand) -> some View {
        let availability = session.availability(of: command)
        return Button(command.title) { session.run(command) }.disabled(!availability.enabled)
            .help(availability.reason ?? command.title)
    }
}

struct DocumentControls: View {
    @Environment(EditorSession.self) private var session

    var body: some View {
        let _ = session.commitRevision
        let _ = session.selectionSummary
        @Bindable var session = session
        let settings = session.document.settings
        PanelSection("Document") {
            UnitPicker(value: Binding(get: { settings.units }, set: { units in
                session.editPanelSettings("Document Units") { $0.units = units }
            }))
            if let artboard = session.panelArtboard {
                LabeledContent("Artboard") {
                    Button(artboard.name) { session.dialog = .artboardOptions(artboard.id) }
                        .buttonStyle(VectaButtonStyle())
                        .help("Edit artboard name, position and size")
                }
            }
            Button("Document Setup…") { session.dialog = .documentSetup }
                .buttonStyle(VectaButtonStyle())
        }
        Divider()
        PanelSection("Grid and Guides") {
            Toggle("Show Grid", isOn: $session.showGrid)
            Toggle("Show Guides", isOn: $session.showGuides)
            Toggle("Show Rulers", isOn: $session.showRulers)
            NumberRow(title: "Grid Spacing", value: settings.gridSpacing, range: 0.1...10_000, unit: .length(settings.units)) { value in
                session.editPanelSettings("Grid Spacing") { $0.gridSpacing = value }
            }
            NumberRow(title: "Subdivisions", value: Double(settings.gridSubdivisions), range: 1...100, precision: 0) { value in
                session.editPanelSettings("Grid Subdivisions") { $0.gridSubdivisions = Int(value.rounded()) }
            }
        }
        Divider()
        PanelSection("Snapping") { SnapControls(options: $session.options) }
    }
}

struct UnitPicker: View {
    @Binding var value: MeasurementUnit

    var body: some View {
        Picker("Units", selection: $value) {
            ForEach(MeasurementUnit.allCases, id: \.self) { unit in
                Text("\(displayTitle(unit.rawValue)) (\(unit.abbreviation))").tag(unit)
            }
        }
    }
}

struct SnapControls: View {
    @Binding var options: ToolOptions
    var body: some View {
        Toggle("Smart Guides", isOn: $options.smartGuides)
        Toggle("Snap to Grid", isOn: $options.snapToGrid)
        Toggle("Snap to Point", isOn: $options.snapToPoint)
        Toggle("Snap to Guides", isOn: $options.snapToGuides)
    }
}

extension EditorSession {
    func editPanelSettings(_ name: String, _ update: (inout DocumentSettings) -> Void) {
        perform(name) { document, _ in
            let before = document.settings
            update(&document.settings)
            return before != document.settings
        }
    }

    func setPanelShape(_ shape: LiveShape) {
        editSelectedNodes("Edit Live Shape") { node in
            guard var path = node.pathContent, path.liveShape != shape else { return }
            path.liveShape = shape
            path.path = shape.path
            node.pathContent = path
        }
    }
}

private struct LiveShapeControls: View {
    @Environment(EditorSession.self) private var session
    let shape: LiveShape

    var body: some View {
        let _ = session.commitRevision
        let units = session.document.settings.units
        switch shape {
        case .rectangle(let frame, let radii, let rotation):
            PanelSection("Corner Radii") {
                let corners = ["Top Left", "Top Right", "Bottom Right", "Bottom Left"]
                let values = (0..<4).map { radii.indices.contains($0) ? radii[$0] : radii.first ?? 0 }
                ForEach(corners.indices, id: \.self) { index in
                    NumberRow(title: corners[index], value: values[index], range: 0...max(0, min(frame.width, frame.height) / 2),
                              unit: .length(units)) {
                        var radii = values
                        radii[index] = $0
                        session.setPanelShape(.rectangle(frame: frame, cornerRadii: radii, rotation: rotation))
                    }
                }
            }
        case .polygon(let center, let radius, let sides, let rotation):
            PanelSection("Polygon") {
                NumberRow(title: "Sides", value: Double(sides), range: 3...1000, precision: 0) {
                    session.setPanelShape(.polygon(center: center, radius: radius, sides: Int($0.rounded()), rotation: rotation))
                }
            }
        case .star(let center, let outer, let inner, let points, let rotation):
            PanelSection("Star") {
                NumberRow(title: "Points", value: Double(points), range: 3...1000, precision: 0) {
                    session.setPanelShape(.star(center: center, outerRadius: outer, innerRadius: inner, points: Int($0.rounded()), rotation: rotation))
                }
                NumberRow(title: "Inner Radius", value: outer > 0 ? inner / outer : 0.5, range: 0.01...1, unit: .percent) {
                    session.setPanelShape(.star(center: center, outerRadius: outer, innerRadius: outer * $0, points: points, rotation: rotation))
                }
            }
        case .ellipse, .line:
            EmptyView()
        }
    }
}
