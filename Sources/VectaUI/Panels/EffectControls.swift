import SwiftUI
import VectaCore

struct EffectSettings {
    enum Kind: String, CaseIterable { case dropShadow, innerShadow, outerGlow, gaussianBlur, feather }
    let kind: Kind
    var offset = CGPoint(x: 4, y: 4)
    var radius = 6.0
    var color = RGBAColor.black.withAlpha(0.4)

    init(kind: Kind) {
        self.kind = kind
        if kind == .outerGlow { color = .white }
    }

    init(_ effect: Effect) {
        switch effect {
        case .dropShadow(let offset, let blur, let color):
            kind = .dropShadow; self.offset = offset; radius = blur; self.color = color
        case .innerShadow(let offset, let blur, let color):
            kind = .innerShadow; self.offset = offset; radius = blur; self.color = color
        case .outerGlow(let blur, let color):
            kind = .outerGlow; radius = blur; self.color = color
        case .gaussianBlur(let radius):
            kind = .gaussianBlur; self.radius = radius
        case .feather(let radius):
            kind = .feather; self.radius = radius
        }
    }

    var effect: Effect {
        switch kind {
        case .dropShadow: .dropShadow(offset: offset, blur: radius, color: color)
        case .innerShadow: .innerShadow(offset: offset, blur: radius, color: color)
        case .outerGlow: .outerGlow(blur: radius, color: color)
        case .gaussianBlur: .gaussianBlur(radius: radius)
        case .feather: .feather(radius: radius)
        }
    }
}

struct EffectControls: View {
    @Environment(EditorSession.self) private var session
    let settings: EffectSettings
    let apply: (EffectSettings) -> Void

    var body: some View {
        let _ = session.commitRevision
        let unit = FieldUnit.length(session.document.settings.units)
        NumberRow(title: "Radius", value: settings.radius, range: 0...1000, unit: unit) { set(\.radius, $0) }
        if settings.kind == .dropShadow || settings.kind == .innerShadow {
            NumberRow(title: "X Offset", value: settings.offset.x, unit: unit) { set(\.offset.x, $0) }
            NumberRow(title: "Y Offset", value: settings.offset.y, unit: unit) { set(\.offset.y, $0) }
        }
        if settings.kind != .gaussianBlur && settings.kind != .feather {
            LabeledContent("Color") {
                SolidColorWell(title: "Effect Color", color: settings.color, apply: { set(\.color, $0) })
            }
        }
    }

    private func set<Value>(_ key: WritableKeyPath<EffectSettings, Value>, _ value: Value) {
        var next = settings
        next[keyPath: key] = value
        apply(next)
    }
}
