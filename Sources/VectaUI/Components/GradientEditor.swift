import SwiftUI
import VectaCore

struct GradientEditor: View {
    @Environment(EditorSession.self) private var session
    let gradient: Gradient
    let apply: (Gradient) -> Void
    var begin: (() -> Void)?
    var preview: ((Gradient) -> Void)?
    var finish: (() -> Void)?
    var cancel: (() -> Void)?

    @State private var selected = 0
    @State private var moving: Gradient?
    @State private var movingIndex = 0
    @State private var startOffset: Double?
    @State private var lastMove: Gradient?

    var body: some View {
        let _ = session.commitRevision
        let value = lastMove ?? gradient
        let index = min(selected, max(0, value.stops.count - 1))
        VStack(alignment: .leading, spacing: Theme.space1) {
            EnumPicker(title: "Type", values: Gradient.Kind.allCases, value: Binding(get: { value.kind }, set: { kind in
                var next = value
                guard next.kind != kind else { return }
                let center = CGPoint(x: (next.start.x + next.end.x) / 2, y: (next.start.y + next.end.y) / 2)
                if kind == .radial { next.start = center }
                else { next.start = CGPoint(x: next.start.x * 2 - next.end.x, y: next.start.y * 2 - next.end.y) }
                next.kind = kind
                apply(next)
            }))
            strip(value, index: index)
            HStack(spacing: Theme.space1) {
                PanelIcon(symbol: "plus", label: "Add Gradient Stop") { addStop(value, at: nextOffset(value, index: index)) }
                PanelIcon(symbol: "minus", label: "Remove Gradient Stop",
                          unavailable: value.stops.count > 2 ? nil : "A gradient needs at least two stops.") {
                    var next = value
                    next.stops.remove(at: index)
                    selected = min(index, next.stops.count - 1)
                    apply(next)
                }
                PanelIcon(symbol: "arrow.left.arrow.right", label: "Reverse Gradient") {
                    var next = value
                    next.reverseStops()
                    selected = max(0, next.stops.count - 1 - index)
                    apply(next)
                }
                Spacer()
                Menu("Stop \(index + 1)") {
                    ForEach(value.stops.indices, id: \.self) { i in
                        Button("\(i + 1) · \(value.stops[i].offset.formatted(.percent))") { selected = i }
                    }
                }
                .disabled(value.stops.isEmpty)
                .help(value.stops.isEmpty ? "Add a gradient stop first." : "Select Gradient Stop")
            }
            if value.stops.indices.contains(index) {
                let stop = value.stops[index]
                NumberRow(title: "Location", value: stop.offset, range: 0...1, unit: .percent) {
                    let (next, newIndex) = replacingOffset(value, index, $0)
                    selected = newIndex
                    apply(next)
                }
                NumberRow(title: "Midpoint", value: stop.midpoint, range: 0.01...0.99, unit: .percent) {
                    var next = value; next.stops[index].midpoint = $0; apply(next)
                }
                .disabled(index == value.stops.count - 1)
                .help(index == value.stops.count - 1 ? "The last stop has no following interval." : "Blend midpoint to the next stop")
                LabeledContent("Stop Color") {
                    SolidColorWell(title: "Stop Color", color: stop.color,
                                   apply: { changeColor(value, index: index, color: $0, action: apply) },
                                   begin: begin, preview: preview.map { handler in { color in
                        changeColor(value, index: index, color: color, action: handler)
                    } }, finish: finish, cancel: cancel)
                }
                NumberRow(title: "Stop Opacity", value: stop.color.a, range: 0...1, unit: .percent) {
                    changeColor(value, index: index, color: stop.color.withAlpha($0), action: apply)
                }
            }
            NumberRow(title: "Angle", value: atan2(value.end.y - value.start.y, value.end.x - value.start.x) * 180 / .pi,
                      range: -360...360, unit: .degrees) {
                var next = value
                let length = max(1, hypot(value.end.x - value.start.x, value.end.y - value.start.y))
                let angle = $0 * .pi / 180
                let delta = CGPoint(x: cos(angle) * length, y: sin(angle) * length)
                if value.kind == .linear {
                    let center = CGPoint(x: (value.start.x + value.end.x) / 2, y: (value.start.y + value.end.y) / 2)
                    next.start = CGPoint(x: center.x - delta.x / 2, y: center.y - delta.y / 2)
                }
                next.end = CGPoint(x: next.start.x + delta.x, y: next.start.y + delta.y)
                apply(next)
            }
            NumberRow(title: "Aspect Ratio", value: value.aspectRatio, range: 0.01...10, unit: .percent) {
                var next = value; next.aspectRatio = $0; apply(next)
            }
            .disabled(value.kind == .linear)
            .help(value.kind == .linear ? "Aspect ratio applies to radial gradients." : "Height relative to the radial gradient radius")
        }
        .onExitCommand {
            if moving != nil {
                clearDrag()
                cancel?()
            }
        }
        .onDisappear { if moving != nil { finishDrag() } }
    }

    private func strip(_ value: Gradient, index: Int) -> some View {
        let profile = try? session.document.colorSettings.rgbProfile.resolved(as: .rgb)
        return GeometryReader { geometry in
            let inset = Theme.space2
            let width = max(1, geometry.size.width - inset * 2)
            ZStack(alignment: .topLeading) {
                PaintChip(paint: .gradient(value))
                    .frame(height: Theme.space5)
                    .padding(.horizontal, inset)
                    .onTapGesture(count: 2, coordinateSpace: .local) { point in
                        addStop(value, at: clamp((point.x - inset) / width, 0, 1))
                    }
                ForEach(value.stops.indices, id: \.self) { i in
                    let stop = value.stops[i]
                    RoundedRectangle(cornerRadius: Theme.radiusSmall)
                        .fill(stop.color.panelColor(in: profile))
                        .overlay(RoundedRectangle(cornerRadius: Theme.radiusSmall)
                            .strokeBorder(i == index ? Theme.accent : Theme.lineStrong, lineWidth: Theme.controlLine * 2))
                        .frame(width: inset * 2, height: Theme.space4)
                        .offset(x: width * stop.offset, y: Theme.space4)
                }
                // One stationary drag surface keeps its gesture identity as stops cross each other.
                Color.clear.contentShape(Rectangle())
                    .frame(height: Theme.space4)
                    .offset(y: Theme.space4)
                    .gesture(DragGesture(minimumDistance: 0).onChanged { event in
                        if moving == nil {
                            let point = Double((event.startLocation.x - inset) / width)
                            guard let hit = value.stops.indices.min(by: {
                                abs(value.stops[$0].offset - point) < abs(value.stops[$1].offset - point)
                            }) else { return }
                            selected = hit
                            movingIndex = hit
                            moving = value
                            startOffset = value.stops[hit].offset
                            begin?()
                        }
                        guard let moving, let startOffset, abs(event.translation.width) > 0 else { return }
                        let offset = clamp(startOffset + event.translation.width / width, 0, 1)
                        let (changed, newIndex) = replacingOffset(moving, movingIndex, offset)
                        selected = newIndex
                        lastMove = changed
                        preview?(changed)
                    }.onEnded { _ in finishDrag() })
            }
        }
        .frame(height: Theme.paintPreview)
        .accessibilityHidden(true)
        .help("Drag a stop or double-click the ramp to add one.")
    }

    private func addStop(_ value: Gradient, at offset: Double) {
        guard let (next, index) = session.insertingPanelGradientStop(in: value, at: offset) else { return }
        selected = index
        apply(next)
    }

    private func nextOffset(_ value: Gradient, index: Int) -> Double {
        guard value.stops.indices.contains(index) else { return 0 }
        if index + 1 < value.stops.count { return (value.stops[index].offset + value.stops[index + 1].offset) / 2 }
        if index > 0 { return (value.stops[index - 1].offset + value.stops[index].offset) / 2 }
        return 1
    }

    private func replacingOffset(_ value: Gradient, _ index: Int, _ offset: Double) -> (Gradient, Int) {
        var next = value
        var stop = next.stops.remove(at: index)
        stop.offset = offset
        let position = next.stops.firstIndex { $0.offset > offset } ?? next.stops.count
        next.stops.insert(stop, at: position)
        return (next, position)
    }

    private func changeColor(_ value: Gradient, index: Int, color: RGBAColor, action: (Gradient) -> Void) {
        guard let color = session.panelColorForStorage(color) else { return }
        var next = value
        next.stops[index].color = color
        action(next)
    }

    private func finishDrag() {
        if let lastMove {
            if preview == nil { apply(lastMove) } else { finish?() }
        }
        clearDrag()
    }

    private func clearDrag() {
        moving = nil
        startOffset = nil
        lastMove = nil
    }
}

extension EditorSession {
    func insertingPanelGradientStop(in value: Gradient, at offset: Double) -> (Gradient, Int)? {
        guard let color = panelColorForStorage(value.color(at: offset)) else { return nil }
        var next = value
        let index = next.stops.firstIndex { $0.offset > offset } ?? next.stops.count
        next.stops.insert(GradientStop(offset: offset, color: color), at: index)
        if next.stops.count == 1 {
            guard let black = panelStandardColor(white: false) else { return nil }
            next.stops.append(GradientStop(offset: 1, color: black))
        }
        return (next, index)
    }
}
