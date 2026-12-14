import SwiftUI
import VectaCore
import VectaTools

struct DocumentSetupDialog: View {
    @Environment(EditorSession.self) private var session
    @State var settings: DocumentSettings
    let close: () -> Void

    var body: some View {
        SheetFrame(title: "Document Setup", close: close, confirm: apply) {
            UnitPicker(value: $settings.units)
            NumberRow(title: "Grid Spacing", value: settings.gridSpacing, range: 0.1...10_000, unit: .length(settings.units)) {
                settings.gridSpacing = $0
            }
            NumberRow(title: "Grid Subdivisions", value: Double(settings.gridSubdivisions), range: 1...100, precision: 0) {
                settings.gridSubdivisions = Int($0.rounded())
            }
            Toggle("Scale Strokes and Effects", isOn: $settings.scaleStrokes)
            Divider()
            DocumentColorSetup()
        }
    }

    private func apply() {
        session.editPanelSettings("Document Setup") { $0 = settings }
        close()
    }
}

struct ArtboardOptionsDialog: View {
    @Environment(EditorSession.self) private var session
    @State var board: Artboard
    let units: MeasurementUnit
    let close: () -> Void

    private var name: String { board.name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        let unit = FieldUnit.length(units)
        SheetFrame(title: "Artboard Options", unavailable: name.isEmpty ? "Enter an artboard name." : nil, close: close, confirm: apply) {
            TextField("Name", text: $board.name)
            Menu("Preset") {
                ForEach(BoardPreset.allCases) { preset in
                    Button(preset.rawValue) { board.frame.size = preset.size }
                }
            }
            NumberRow(title: "X", value: board.frame.origin.x, unit: unit) { board.frame.origin.x = $0 }
            NumberRow(title: "Y", value: board.frame.origin.y, unit: unit) { board.frame.origin.y = $0 }
            NumberRow(title: "Width", value: board.frame.width, range: 0.1...1_000_000, unit: unit) { board.frame.size.width = $0 }
            NumberRow(title: "Height", value: board.frame.height, range: 0.1...1_000_000, unit: unit) { board.frame.size.height = $0 }
            Toggle("Custom Background", isOn: Binding(get: { board.background != nil }, set: { board.background = $0 ? session.panelStandardColor(white: true) : nil }))
            if let color = board.background {
                LabeledContent("Background") { SolidColorWell(title: "Artboard Background", color: color, apply: { board.background = $0 }) }
            }
        }
    }

    private func apply() {
        var updated = board
        updated.name = name
        session.editPanelArtboard(board.id, "Artboard Options") { $0 = updated }
        close()
    }
}

struct LayerOptionsDialog: View {
    @Environment(EditorSession.self) private var session
    @State var layer: Layer
    let close: () -> Void

    private var name: String { layer.name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        SheetFrame(title: "Layer Options", unavailable: name.isEmpty ? "Enter a layer name." : nil, close: close, confirm: apply) {
            TextField("Name", text: $layer.name)
            PanelSection("Selection Color") {
                HStack(spacing: Theme.space1) {
                    ForEach(Layer.palette, id: \.self) { color in
                        Button { layer.color = color } label: {
                            PaintChip(paint: .solid(color), artwork: false).frame(width: Theme.space4, height: Theme.space4)
                        }
                        .buttonStyle(VectaIconButtonStyle(isSelected: layer.color == color))
                        .accessibilityLabel("Layer Color \(color.hexString)")
                        .help(color.hexString)
                    }
                    SolidColorWell(title: "Custom Layer Color", color: layer.color, apply: { layer.color = $0 }, artwork: false)
                }
            }
            Toggle("Visible", isOn: $layer.isVisible)
            Toggle("Locked", isOn: $layer.isLocked)
            NumberRow(title: "Opacity", value: layer.opacity, range: 0...1, unit: .percent, precision: 0) { layer.opacity = $0 }
        }
    }

    private func apply() {
        session.editPanelLayer(layer.id, "Layer Options") { next in
            next.name = name
            next.color = layer.color
            next.isVisible = layer.isVisible
            next.isLocked = layer.isLocked
            next.opacity = layer.opacity
        }
        close()
    }
}

struct ShapeDialogSize {
    var radius = 50.0
    var width = 100.0
    var height = 100.0

    func shape(kind: ToolID, at point: CGPoint, options: ToolOptions) -> LiveShape? {
        switch kind {
        case .polygon:
            return .polygon(center: point, radius: radius, sides: options.polygonSides, rotation: 0)
        case .star:
            return .star(center: point, outerRadius: radius, innerRadius: radius * options.starInnerRatio,
                         points: options.starPoints, rotation: 0)
        case .roundedRectangle:
            return .rectangle(frame: CGRect(origin: point, size: CGSize(width: width, height: height)),
                              cornerRadii: Array(repeating: options.cornerRadius, count: 4), rotation: 0)
        default: return nil
        }
    }
}

extension EditorSession {
    @discardableResult
    func createPanelShape(kind: ToolID, size: ShapeDialogSize, options: ToolOptions, at anchor: CGPoint) -> Bool {
        guard let shape = size.shape(kind: kind, at: anchor, options: options) else { return false }
        var appearance = currentAppearance
        for index in appearance.fills.indices {
            guard let paint = panelPaintForStorage(appearance.fills[index].paint) else { return false }
            appearance.fills[index].paint = paint
        }
        for index in appearance.strokes.indices {
            guard let paint = panelPaintForStorage(appearance.strokes[index].paint) else { return false }
            appearance.strokes[index].paint = paint
        }
        endPendingToolEdits()
        guard insertOnTop(Node.shape(shape, appearance: appearance)) else { return false }
        commit("Draw \(kind.title)")
        return true
    }
}

struct ShapeOptionsDialog: View {
    @Environment(EditorSession.self) private var session
    let kind: ToolID
    @State var options: ToolOptions
    let close: () -> Void
    @State private var size = ShapeDialogSize()
    @State private var failure: String?

    var body: some View {
        let _ = session.commitRevision
        let unit = FieldUnit.length(session.document.settings.units)
        let createsShape = session.dialogAnchor != nil
        SheetFrame(title: "\(kind.title) Options", confirmTitle: createsShape ? "Create" : "OK", close: close, confirm: apply) {
            if createsShape {
                if kind == .roundedRectangle {
                    NumberRow(title: "Width", value: size.width, range: 0.1...1_000_000, unit: unit) { size.width = $0 }
                    NumberRow(title: "Height", value: size.height, range: 0.1...1_000_000, unit: unit) { size.height = $0 }
                } else {
                    NumberRow(title: kind == .star ? "Outer Radius" : "Radius",
                              value: size.radius, range: 0.1...1_000_000, unit: unit) { size.radius = $0 }
                }
            }
            if kind == .polygon {
                NumberRow(title: "Sides", value: Double(options.polygonSides), range: 3...1000, precision: 0) {
                    options.polygonSides = Int($0.rounded())
                }
            } else if kind == .star {
                NumberRow(title: "Points", value: Double(options.starPoints), range: 3...1000, precision: 0) {
                    options.starPoints = Int($0.rounded())
                }
                NumberRow(title: "Inner Radius", value: options.starInnerRatio, range: 0.01...1, unit: .percent) {
                    options.starInnerRatio = $0
                }
            } else if kind == .roundedRectangle {
                NumberRow(title: "Corner Radius", value: options.cornerRadius, range: 0...100_000, unit: unit) {
                    options.cornerRadius = $0
                }
            }
            if let failure { Text(failure).font(Theme.textCaption).foregroundStyle(Theme.danger) }
        }
    }

    private func apply() {
        if let anchor = session.dialogAnchor, !session.createPanelShape(kind: kind, size: size, options: options, at: anchor) {
            failure = "Could not create the shape. Check the active layer and document profiles."
            return
        }
        switch kind {
        case .polygon: session.options.polygonSides = options.polygonSides
        case .star:
            session.options.starPoints = options.starPoints
            session.options.starInnerRatio = options.starInnerRatio
        case .roundedRectangle: session.options.cornerRadius = options.cornerRadius
        default: break
        }
        close()
    }
}

struct PreferencesDialog: View {
    @Environment(EditorSession.self) private var session
    @State var options: ToolOptions
    @State var settings: DocumentSettings
    let close: () -> Void

    var body: some View {
        SheetFrame(title: "Preferences", close: close, confirm: apply) {
            UnitPicker(value: $settings.units)
            NumberRow(title: "Keyboard Increment", value: options.keyboardIncrement, range: 0.01...10_000, unit: .length(settings.units)) {
                options.keyboardIncrement = $0
            }
            NumberRow(title: "Constrain Angle", value: options.constrainAngle, range: 0.1...180, unit: .degrees) {
                options.constrainAngle = $0
            }
            Toggle("Scale Strokes and Effects", isOn: $settings.scaleStrokes)
            Divider()
            PanelSection("Snapping") {
                SnapControls(options: $options)
                NumberRow(title: "Snap Tolerance", value: options.snapTolerance, range: 0.1...100, unit: .length(.points)) {
                    options.snapTolerance = $0
                }
            }
        }
    }

    private func apply() {
        options.scaleStrokes = settings.scaleStrokes
        session.options = options
        session.editPanelSettings("Document Preferences") {
            $0.units = settings.units
            $0.scaleStrokes = settings.scaleStrokes
        }
        close()
    }
}
