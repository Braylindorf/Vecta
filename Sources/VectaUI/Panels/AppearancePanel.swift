import SwiftUI
import VectaCore

struct ObjectOpacityControls: View {
    @Environment(EditorSession.self) private var session
    var showsSlider = true
    @State private var gesture = AppearanceGesture()

    var body: some View {
        let summary = session.selectionSummary
        NumberRow(title: "Opacity", value: summary.opacity, range: 0...1, unit: .percent, precision: 0, apply: setOpacity)
            .disabled(summary.count == 0)
            .help(summary.count == 0 ? "Select an object to edit its opacity." : "Object opacity")
        if showsSlider {
            PanelSlider(title: "Object Opacity", value: summary.opacity, discrete: setOpacity,
                        begin: { gesture.begin(session) },
                        preview: { value in gesture.preview(session, change: { $0.opacity = value }) },
                        finish: { gesture.finish(session, "Object Opacity") },
                        cancel: { gesture.cancel(session) })
                .disabled(summary.count == 0)
                .help(summary.count == 0 ? "Select an object to edit its opacity." : "Drag to adjust object opacity")
        }
    }

    private func setOpacity(_ value: Double) {
        session.editSelectedNodes("Object Opacity") { $0.opacity = value }
    }
}

struct AppearancePanel: View {
    @Environment(EditorSession.self) private var session

    var body: some View {
        let summary = session.selectionSummary
        let appearance = session.panelAppearance
        let paints = session.panelPaintAppearance
        PanelForm {
            if summary.isMixedAppearance {
                Text("Mixed appearances").font(Theme.textLabel).foregroundStyle(Theme.muted)
            }
            PanelSection("Object") {
                ObjectOpacityControls()
                BlendPicker(value: Binding(get: { summary.blendMode }, set: { mode in
                    session.editSelectedNodes("Object Blend Mode") { $0.blendMode = mode }
                }))
                .disabled(summary.count == 0)
                .help(summary.count == 0 ? "Select an object to edit its blend mode." : "Object blend mode")
            }
            Divider()
            itemSection("Fills", count: paints.fills.count, fills: true)
            Divider()
            itemSection("Strokes", count: paints.strokes.count, fills: false)
            Divider()
            PanelSection("Effects") {
                Menu("Add Effect") {
                    ForEach(EffectSettings.Kind.allCases, id: \.self) { kind in
                        Button(displayTitle(kind.rawValue)) {
                            var settings = EffectSettings(kind: kind)
                            if kind != .gaussianBlur && kind != .feather {
                                guard let color = session.panelStandardColor(white: kind == .outerGlow,
                                                                             alpha: settings.color.a) else { return }
                                settings.color = color
                            }
                            let effect = settings.effect
                            session.editAppearance("Add Effect") { $0.effects.append(effect) }
                        }
                    }
                }
                ForEach(appearance.effects.indices, id: \.self) { index in
                    let settings = EffectSettings(appearance.effects[index])
                    DisclosureGroup(displayTitle(settings.kind.rawValue)) {
                        EffectControls(settings: settings) { next in
                            session.editAppearance("Edit Effect") {
                                if $0.effects.indices.contains(index) { $0.effects[index] = next.effect }
                            }
                        }
                        Button("Remove Effect", role: .destructive) {
                            session.editAppearance("Remove Effect") {
                                if $0.effects.indices.contains(index) { $0.effects.remove(at: index) }
                            }
                        }
                        .buttonStyle(VectaButtonStyle())
                    }
                }
            }
        }
    }

    private func itemSection(_ title: String, count: Int, fills: Bool) -> some View {
        PanelSection(title) {
            HStack {
                Spacer()
                PanelIcon(symbol: "plus", label: fills ? "Add Fill" : "Add Stroke", unavailable: session.panelPaintUnavailable) {
                    guard let color = session.panelStandardColor(white: fills) else { return }
                    if fills { session.editAppearance("Add Fill", paintsOnly: true) { $0.fills.append(Fill(.solid(color))) } }
                    else { session.editAppearance("Add Stroke", paintsOnly: true) { $0.strokes.append(Stroke(.solid(color))) } }
                }
            }
            ForEach(Array((0..<count).reversed()), id: \.self) { index in
                if fills {
                    AppearanceItemRow(index: index, items: \.fills, paint: \.paint, opacity: \.opacity,
                                      blend: \.blendMode, visible: \.isVisible, title: "Fill")
                } else {
                    AppearanceItemRow(index: index, items: \.strokes, paint: \.paint, opacity: \.opacity,
                                      blend: \.blendMode, visible: \.isVisible, title: "Stroke")
                }
            }
        }
    }
}

private struct AppearanceItemRow<Item>: View {
    @Environment(EditorSession.self) private var session
    let index: Int
    let items: WritableKeyPath<Appearance, [Item]>
    let paint: WritableKeyPath<Item, Paint>
    let opacity: WritableKeyPath<Item, Double>
    let blend: WritableKeyPath<Item, BlendMode>
    let visible: WritableKeyPath<Item, Bool>
    let title: String
    @State private var gesture = AppearanceGesture()

    var body: some View {
        let summary = session.selectionSummary
        let values = session.panelPaintAppearance[keyPath: items]
        if values.indices.contains(index) {
            let item = values[index]
            DisclosureGroup("\(title) \(index + 1)") {
                HStack(spacing: Theme.space1) {
                    PanelIcon(symbol: item[keyPath: visible] ? "eye" : "eye.slash", label: item[keyPath: visible] ? "Hide \(title)" : "Show \(title)") {
                        change("Change \(title) Visibility") { $0[keyPath: visible].toggle() }
                    }
                    PaintWell(title: "\(title) Paint", paint: item[keyPath: paint], bounds: summary.bounds,
                              apply: { next in
                                  if let next { change("Set \(title) Paint") { $0[keyPath: paint] = next } }
                                  else { remove() }
                              }, begin: { gesture.begin(session) }, preview: { next in
                                  let update: (inout Appearance) -> Void = {
                                      guard $0[keyPath: items].indices.contains(index) else { return }
                                      $0[keyPath: items][index][keyPath: paint] = next
                                  }
                                  gesture.preview(session, paintsOnly: true, change: { update(&$0.appearance) }, defaults: update)
                              }, finish: { gesture.finish(session, "Set \(title) Paint") }, cancel: { gesture.cancel(session) })
                    Spacer(minLength: Theme.space1)
                    moveButton(1, count: values.count, symbol: "chevron.up", name: "Move \(title) Forward")
                    moveButton(-1, count: values.count, symbol: "chevron.down", name: "Move \(title) Back")
                    PanelIcon(symbol: "trash", label: "Remove \(title)", action: remove)
                }
                NumberRow(title: "Opacity", value: item[keyPath: opacity], range: 0...1, unit: .percent, precision: 0) { value in
                    change("\(title) Opacity") { $0[keyPath: opacity] = value }
                }
                BlendPicker(value: Binding(get: { item[keyPath: blend] }, set: { mode in
                    change("\(title) Blend Mode") { $0[keyPath: blend] = mode }
                }))
            }
        }
    }

    private func change(_ name: String, _ update: (inout Item) -> Void) {
        session.editAppearance(name, paintsOnly: true) { appearance in
            guard appearance[keyPath: items].indices.contains(index) else { return }
            update(&appearance[keyPath: items][index])
        }
    }

    private func remove() {
        session.editAppearance("Remove \(title)", paintsOnly: true) {
            if $0[keyPath: items].indices.contains(index) { $0[keyPath: items].remove(at: index) }
        }
    }

    private func moveButton(_ delta: Int, count: Int, symbol: String, name: String) -> some View {
        let other = index + delta
        return PanelIcon(symbol: symbol, label: name, unavailable: (0..<count).contains(other) ? nil : "Already at the end of the stack.") {
            session.editAppearance(name, paintsOnly: true) {
                let indices = $0[keyPath: items].indices
                if indices.contains(other), indices.contains(index) { $0[keyPath: items].swapAt(index, other) }
            }
        }
    }
}
