import SwiftUI
import VectaCore
import VectaTools

/// Contextual controls shared by the active tool and selected artwork.
public struct ControlBar: View {
    @Environment(EditorSession.self) private var session
    public init() {}

    public var body: some View {
        let summary = session.selectionSummary
        let _ = session.selectionRevision
        let _ = session.commitRevision
        ScrollView(.horizontal) {
            HStack(spacing: Theme.space2) {
                HStack(spacing: Theme.space1) {
                    Text("Fill").font(Theme.textLabel)
                    SessionPaintWell(target: .fill)
                    Text("Stroke").font(Theme.textLabel)
                    SessionPaintWell(target: .stroke)
                    StrokeWeightField()
                }
                Divider()
                HStack(spacing: Theme.space1) {
                    Text("Opacity").font(Theme.textLabel)
                    NumberField(title: "Opacity", value: summary.opacity, range: 0...1, unit: .percent, precision: 0) { value in
                        session.editSelectedNodes("Object Opacity") { $0.opacity = value }
                    }
                    .disabled(summary.count == 0)
                    .help(summary.count == 0 ? "Select an object to edit opacity." : "Object opacity")
                }
                if summary.count > 1 {
                    Divider()
                    AlignButtons()
                }
                if summary.kind == .text || session.activeTextEditor != nil || session.activeToolID == .type {
                    Divider()
                    CharacterBasics(style: session.panelCharacterStyle)
                }
                toolControls()
            }
            .padding(.horizontal, Theme.space2)
            .frame(height: Theme.toolButton)
        }
        .scrollIndicators(.hidden)
        .foregroundStyle(Theme.fg)
        .background(Theme.surface)
    }

    @ViewBuilder private func toolControls() -> some View {
        let tool = session.activeToolID
        let _ = session.commitRevision
        let unit = FieldUnit.length(session.document.settings.units)
        switch tool {
        case .polygon, .star, .roundedRectangle, .pencil, .brush, .eraser:
            Divider()
            switch tool {
            case .polygon:
                toolField("Sides", value: Double(session.options.polygonSides), range: 3...1000) { session.options.polygonSides = Int($0.rounded()) }
            case .star:
                toolField("Points", value: Double(session.options.starPoints), range: 3...1000) { session.options.starPoints = Int($0.rounded()) }
                toolField("Inner Radius", value: session.options.starInnerRatio, range: 0.01...1, unit: .percent) { session.options.starInnerRatio = $0 }
            case .roundedRectangle:
                toolField("Corner Radius", value: session.options.cornerRadius, range: 0...100_000, unit: unit, precision: 2) { session.options.cornerRadius = $0 }
            case .pencil:
                toolField("Smoothing", value: session.options.pencilFidelity, range: 0.1...100, unit: .length(.points), precision: 1) { session.options.pencilFidelity = $0 }
            case .brush:
                toolField("Brush Width", value: session.options.brushWidth, range: 0.1...1000, unit: unit, precision: 2) { session.options.brushWidth = $0 }
            case .eraser:
                toolField("Eraser Width", value: session.options.eraserWidth, range: 0.1...1000, unit: unit, precision: 2) { session.options.eraserWidth = $0 }
            default:
                EmptyView()
            }
        default:
            EmptyView()
        }
    }

    private func toolField(_ title: String, value: Double, range: ClosedRange<Double>, unit: FieldUnit = .number,
                           precision: Int = 0, apply: @escaping (Double) -> Void) -> some View {
        HStack(spacing: Theme.space1) {
            Text(title).font(Theme.textLabel)
            NumberField(title: title, value: value, range: range, unit: unit, precision: precision, apply: apply)
        }
    }
}

struct StrokeWeightField: View {
    @Environment(EditorSession.self) private var session
    var body: some View {
        let _ = session.commitRevision
        let _ = session.selectionSummary
        let stroke = session.panelPaintAppearance.stroke
        NumberField(title: "Stroke Weight", value: stroke?.width ?? 0, range: 0...10_000,
                    unit: .length(session.document.settings.units)) { width in
            session.editPanelStroke("Stroke Weight") { $0.width = width }
        }
        .disabled(stroke == nil)
        .help(stroke == nil ? "Set a stroke paint first." : "Stroke weight")
    }
}

/// Overlapping fill and stroke wells with the palette's three paint actions.
public struct FillStrokeWells: View {
    @Environment(EditorSession.self) private var session
    public init() {}

    public var body: some View {
        let _ = session.selectionSummary
        let fillInFront = session.paintTarget == .fill
        VStack(spacing: Theme.space1) {
            ZStack {
                SessionPaintWell(target: .fill, selectsTarget: true, edge: .trailing)
                    .offset(x: -Theme.space1, y: -Theme.space1)
                    .zIndex(fillInFront ? 1 : 0)
                SessionPaintWell(target: .stroke, selectsTarget: true, ring: true, edge: .trailing)
                    .offset(x: Theme.space1, y: Theme.space1)
                    .zIndex(fillInFront ? 0 : 1)
            }
            .frame(width: Theme.toolButton, height: Theme.toolButton)
            PanelIcon(symbol: "arrow.left.arrow.right", label: "Swap Fill and Stroke", unavailable: session.panelPaintUnavailable, action: session.swapPanelPaints)
                .keyboardShortcut("x", modifiers: .shift)
            PanelIcon(symbol: "square.on.square", label: "Default Fill and Stroke", unavailable: session.panelPaintUnavailable, action: session.resetPanelPaints)
                .keyboardShortcut("d", modifiers: [])
            PanelIcon(symbol: "slash.circle", label: "No Paint", unavailable: session.panelPaintUnavailable ?? (session.panelPaint == nil ? "The current target has no paint." : nil),
                      action: session.clearPanelPaint)
                .keyboardShortcut("/", modifiers: [])
            Button("Toggle Fill or Stroke") { session.paintTarget = fillInFront ? .stroke : .fill }
                .keyboardShortcut("x", modifiers: [])
                .hidden()
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
    }
}
