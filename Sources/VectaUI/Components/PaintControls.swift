import SwiftUI
import VectaCore

extension Gradient {
    func panelStops(in profile: ResolvedProfile?) -> [SwiftUI.Gradient.Stop] {
        guard !stops.isEmpty else { return [.init(color: .clear, location: 0), .init(color: .clear, location: 1)] }
        var result: [SwiftUI.Gradient.Stop] = []
        for i in stops.indices {
            let stop = stops[i]
            result.append(.init(color: stop.color.panelColor(in: profile), location: stop.offset))
            if i + 1 < stops.count {
                let next = stops[i + 1]
                let middle = stop.offset + (next.offset - stop.offset) * clamp(stop.midpoint, 0.01, 0.99)
                result.append(.init(color: stop.color.mixed(with: next.color, 0.5).panelColor(in: profile), location: middle))
            }
        }
        return result
    }

    mutating func reverseStops() {
        let original = stops
        stops = original.indices.reversed().map { index in
            let stop = original[index]
            return GradientStop(offset: 1 - stop.offset, color: stop.color,
                                midpoint: index > 0 ? 1 - original[index - 1].midpoint : 0.5)
        }
    }
}

struct PaintChip: View {
    @Environment(EditorSession.self) private var session: EditorSession?
    let paint: Paint?
    var artwork = true

    var body: some View {
        let _ = session?.commitRevision
        let profile = artwork ? try? session?.document.colorSettings.rgbProfile.resolved(as: .rgb) : nil
        GeometryReader { size in
            ZStack {
                Canvas { context, dimensions in
                    let tile = Theme.space1
                    let columns = Int(ceil(dimensions.width / tile))
                    let rows = Int(ceil(dimensions.height / tile))
                    for row in 0..<rows {
                        for column in 0..<columns {
                            let rect = CGRect(x: CGFloat(column) * tile, y: CGFloat(row) * tile, width: tile, height: tile)
                            context.fill(Path(rect), with: .color((row + column).isMultiple(of: 2) ? Theme.surface : Theme.lineStrong))
                        }
                    }
                }
                switch paint {
                case .solid(let color):
                    color.panelColor(in: profile)
                case .gradient(let gradient):
                    LinearGradient(stops: gradient.panelStops(in: profile), startPoint: .leading, endPoint: .trailing)
                case nil:
                    Path { path in
                        path.move(to: CGPoint(x: 0, y: size.size.height))
                        path.addLine(to: CGPoint(x: size.size.width, y: 0))
                    }
                    .stroke(Theme.danger, lineWidth: Theme.controlLine * 2)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Theme.radiusSmall))
            .overlay(RoundedRectangle(cornerRadius: Theme.radiusSmall).strokeBorder(Theme.lineStrong))
        }
        .accessibilityHidden(true)
    }
}

struct PaintWell: View {
    @Environment(EditorSession.self) private var session
    let title: String
    let paint: Paint?
    var bounds: CGRect?
    var nilTitle = "None"
    var selected = false
    var ring = false
    var edge: Edge = .bottom
    var activate: () -> Void = {}
    let apply: (Paint?) -> Void
    var begin: (() -> Void)?
    var preview: ((Paint) -> Void)?
    var finish: (() -> Void)?
    var cancel: (() -> Void)?

    @State private var open = false

    var body: some View {
        Button {
            activate()
            open = true
        } label: {
            PaintChip(paint: paint)
                .overlay {
                    if ring {
                        RoundedRectangle(cornerRadius: Theme.radiusSmall)
                            .fill(Theme.surface)
                            .overlay(RoundedRectangle(cornerRadius: Theme.radiusSmall).strokeBorder(Theme.lineStrong))
                            .padding(Theme.space2)
                    }
                }
                .frame(width: Theme.space5, height: Theme.space5)
        }
        .buttonStyle(VectaIconButtonStyle(isSelected: selected))
        .accessibilityLabel(title)
        .accessibilityValue(paint == nil ? nilTitle : paint?.solidColor?.hexString ?? "Gradient")
        .help(title)
        .vectaPopover(isPresented: $open, edge: edge) {
            VStack(alignment: .leading, spacing: Theme.space2) {
                HStack(spacing: Theme.space1) {
                    Button { apply(nil) } label: {
                        Text(nilTitle).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(VectaButtonStyle(paint == nil ? .primary : .secondary))
                    Button {
                        guard paint?.solidColor == nil else { return }
                        let color = if let gradient = paint?.gradient {
                            session.panelColorForStorage(gradient.color(at: 0.5))
                        } else {
                            session.panelStandardColor(white: false)
                        }
                        if let color { apply(.solid(color)) }
                    } label: {
                        Text("Solid").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(VectaButtonStyle(paint?.solidColor != nil ? .primary : .secondary))
                    Button {
                        if paint?.gradient == nil, let seed = session.panelPaintForStorage(.panelGradient(in: bounds)) {
                            apply(seed)
                        }
                    } label: {
                        Text("Gradient").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(VectaButtonStyle(paint?.gradient != nil ? .primary : .secondary))
                }
                if let color = paint?.solidColor {
                    ColorEditor(color: color, apply: { apply(.solid($0)) }, begin: begin,
                                preview: preview.map { handler in { handler(.solid($0)) } }, finish: finish, cancel: cancel)
                } else if let gradient = paint?.gradient {
                    GradientEditor(gradient: gradient, apply: { apply(.gradient($0)) }, begin: begin,
                                   preview: preview.map { handler in { handler(.gradient($0)) } }, finish: finish, cancel: cancel)
                }
            }
            .padding(Theme.space3)
            .frame(width: Theme.panelWidth)
        }
    }
}

struct SessionPaintWell: View {
    @Environment(EditorSession.self) private var session
    let target: EditorSession.PaintTarget
    var selectsTarget = false
    var ring = false
    var edge: Edge = .bottom
    @State private var gesture = AppearanceGesture()

    private var title: String { target == .fill ? "Fill" : "Stroke" }

    var body: some View {
        let summary = session.selectionSummary
        PaintWell(title: title, paint: session.panelPaint(for: target), bounds: summary.bounds,
                  selected: selectsTarget && target == session.paintTarget, ring: ring, edge: edge,
                  activate: { session.paintTarget = target }, apply: { session.setPanelPaint($0, for: target) },
                  begin: { gesture.begin(session) }, preview: { paint in
                      gesture.preview(session, paintsOnly: true, change: { $0.appearance.setPanelPaint(paint, for: target) },
                                      defaults: { $0.setPanelPaint(paint, for: target) })
                  }, finish: { gesture.finish(session, "Set \(title)") }, cancel: { gesture.cancel(session) })
        .disabled(session.panelPaintUnavailable != nil)
        .help(session.panelPaintUnavailable ?? title)
    }
}


struct SolidColorWell: View {
    let title: String
    let color: RGBAColor
    let apply: (RGBAColor) -> Void
    var begin: (() -> Void)?
    var preview: ((RGBAColor) -> Void)?
    var finish: (() -> Void)?
    var cancel: (() -> Void)?
    var artwork = true
    var edge: Edge = .bottom
    @State private var open = false

    var body: some View {
        Button { open = true } label: {
            PaintChip(paint: .solid(color), artwork: artwork).frame(width: Theme.space5, height: Theme.space5)
        }
        .buttonStyle(VectaIconButtonStyle())
        .accessibilityLabel(title)
        .accessibilityValue(color.hexString)
        .help(title)
        .vectaPopover(isPresented: $open, edge: edge) {
            ColorEditor(color: color, apply: apply, begin: begin, preview: preview, finish: finish, cancel: cancel,
                        artwork: artwork)
                .padding(Theme.space3)
                .frame(width: Theme.panelWidth)
        }
    }
}
