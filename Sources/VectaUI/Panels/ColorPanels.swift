import SwiftUI
import VectaCore

struct PaintTargetControls: View {
    @Environment(EditorSession.self) private var session
    var body: some View {
        @Bindable var session = session
        HStack(spacing: Theme.space1) {
            Picker("Paint Target", selection: $session.paintTarget) {
                Text("Fill").tag(EditorSession.PaintTarget.fill)
                Text("Stroke").tag(EditorSession.PaintTarget.stroke)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            PanelIcon(symbol: "slash.circle", label: "No Paint",
                      unavailable: session.panelPaintUnavailable ?? (session.panelPaint == nil ? "This target has no paint." : nil), action: session.clearPanelPaint)
            PanelIcon(symbol: "arrow.left.arrow.right", label: "Swap Fill and Stroke", unavailable: session.panelPaintUnavailable, action: session.swapPanelPaints)
        }
    }
}

struct ColorPanel: View {
    @Environment(EditorSession.self) private var session
    @State private var gesture = AppearanceGesture()

    var body: some View {
        let _ = session.selectionSummary
        let paint = session.panelPaint
        let target = session.paintTarget
        PanelForm {
            PaintTargetControls()
            if paint?.solidColor == nil {
                Button("Apply Solid Color") {
                    session.setPanelPaint(.solid(paint?.gradient?.color(at: 0.5) ?? .black), for: target)
                }
                .buttonStyle(VectaButtonStyle())
                .disabled(session.panelPaintUnavailable != nil)
                .help(session.panelPaintUnavailable ?? "Apply Solid Color")
            }
            ColorEditor(color: paint?.solidColor ?? paint?.gradient?.color(at: 0.5) ?? .black,
                        apply: { session.setPanelPaint(.solid($0), for: target) },
                        begin: { gesture.begin(session) },
                        preview: { color in
                            gesture.preview(session, paintsOnly: true, change: { $0.appearance.setPanelPaint(.solid(color), for: target) },
                                            defaults: { $0.setPanelPaint(.solid(color), for: target) })
                        }, finish: { gesture.finish(session, "Set Color") }, cancel: { gesture.cancel(session) })
                .disabled(session.panelPaintUnavailable != nil)
                .help(session.panelPaintUnavailable ?? "Edit Color")
                .id(target)
        }
    }
}

struct GradientPanel: View {
    @Environment(EditorSession.self) private var session
    @State private var gesture = AppearanceGesture()

    var body: some View {
        let summary = session.selectionSummary
        let target = session.paintTarget
        let gradient = session.panelPaint?.gradient
        PanelForm {
            PaintTargetControls()
            if let gradient {
                GradientEditor(gradient: gradient, apply: { session.setPanelPaint(.gradient($0), for: target) },
                               begin: { gesture.begin(session) }, preview: { value in
                                   gesture.preview(session, paintsOnly: true, change: { $0.appearance.setPanelPaint(.gradient(value), for: target) },
                                                   defaults: { $0.setPanelPaint(.gradient(value), for: target) })
                               }, finish: { gesture.finish(session, "Edit Gradient") }, cancel: { gesture.cancel(session) })
                    .disabled(session.panelPaintUnavailable != nil)
                    .help(session.panelPaintUnavailable ?? "Edit Gradient")
                    .id(target)
            } else {
                Button("Apply Gradient") { session.setPanelPaint(.panelGradient(in: summary.bounds), for: target) }
                    .buttonStyle(VectaButtonStyle())
                    .disabled(session.panelPaintUnavailable != nil)
                    .help(session.panelPaintUnavailable ?? "Apply Gradient")
            }
        }
    }
}
