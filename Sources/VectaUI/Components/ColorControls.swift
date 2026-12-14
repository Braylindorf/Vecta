import AppKit
import Observation
import SwiftUI
import VectaCore

extension RGBAColor {
    var panelColor: Color { Color(red: r, green: g, blue: b, opacity: a) }

    /// The colour painted for a working-space value of `profile`, agreeing with the canvas (see `displayColor`).
    func panelColor(in profile: ResolvedProfile?) -> Color {
        guard let profile, let shown = profile.displayColor(self) else { return panelColor }
        return Color(cgColor: shown)
    }

    init?(panelColor color: NSColor) {
        guard let rgb = color.usingColorSpace(.sRGB) else { return nil }
        self.init(r: rgb.redComponent, g: rgb.greenComponent, b: rgb.blueComponent, a: rgb.alphaComponent)
    }

    init?(hexText: String, alpha: Double) {
        var text = hexText.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6 || text.count == 8, let number = UInt32(text, radix: 16) else { return nil }
        if text.count == 6 { self.init(hex: number, a: alpha) }
        else { self.init(hex: number >> 8, a: Double(number & 255) / 255) }
    }
}

struct HueChannels {
    var hue: Double
    var saturation: Double
    var brightness: Double
    var alpha: Double

    init(_ color: RGBAColor, fallbackHue: Double) {
        let ns = NSColor(srgbRed: color.r, green: color.g, blue: color.b, alpha: color.a)
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ns.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        hue = s > 0 ? h : fallbackHue
        saturation = s; brightness = b; alpha = a
    }

    var rgba: RGBAColor {
        let color = NSColor(calibratedHue: hue.truncatingRemainder(dividingBy: 1), saturation: saturation,
                            brightness: brightness, alpha: alpha)
        // Use the RGB components of the same device-independent HSB recipe SwiftUI draws.
        return RGBAColor(r: color.redComponent, g: color.greenComponent, b: color.blueComponent, a: alpha)
    }
}

@Observable
final class RecentPaintColors {
    struct Entry: Hashable {
        var color: RGBAColor
        var rgbProfile: ColorProfile?
    }

    static let shared = RecentPaintColors()
    private(set) var colors: [Entry] = []

    func record(_ color: RGBAColor, profile: ColorProfile?) {
        let entry = Entry(color: color, rgbProfile: color.inks == nil ? profile : nil)
        colors.removeAll { $0 == entry }
        colors.insert(entry, at: 0)
        colors = Array(colors.prefix(8))
    }
}

struct ColorEditor: View {
    @Environment(EditorSession.self) private var session
    let color: RGBAColor
    let apply: (RGBAColor) -> Void
    var begin: (() -> Void)?
    var preview: ((RGBAColor) -> Void)?
    var finish: (() -> Void)?
    var cancel: (() -> Void)?
    var artwork = true
    var showsRecents = true

    @State private var lastHue = 0.0
    @State private var draft: RGBAColor?
    @State private var input: RGBAColor?
    @State private var lastRGBPick: RGBPick?
    @State private var hex = ""
    @State private var invalidHex = false
    @State private var space: Channels?
    @State private var sampler: NSColorSampler?
    @FocusState private var hexFocused: Bool

    private struct RGBPick {
        var input: RGBAColor
        var stored: RGBAColor
    }

    private var currentInput: RGBAColor? {
        input ?? (lastRGBPick?.stored == color ? lastRGBPick?.input : nil)
    }

    private enum Channels: String, CaseIterable {
        case cmyk = "CMYK", grayscale = "Grayscale", rgb = "RGB", hsb = "HSB", hex = "Hex"
    }

    private var channels: Channels {
        if let space { return space }
        if artwork, case .gray? = color.inks { return .grayscale }
        return artwork && session.colorMode == .cmyk ? .cmyk : .rgb
    }

    var body: some View {
        let _ = session.commitRevision
        let shown = draft ?? color
        let engine = artwork ? session.colorEngine() : nil
        let pressPreview = engine?.settings.mode == .cmyk && shown.inks == nil
            ? (try? engine?.proof(shown)) ?? shown : shown
        let hsb = HueChannels(pressPreview, fallbackHue: lastHue)
        let inputHSB = HueChannels(currentInput ?? shown, fallbackHue: lastHue)
        VStack(alignment: .leading, spacing: Theme.space1) {
            if artwork, case .spot(let name, let tint, _, _, _, _)? = shown.inks {
                Text(name).font(Theme.textHeading)
                if let inks = shown.inks {
                    Text(ProcessRecipe(inks).readout).font(Theme.textData).foregroundStyle(Theme.muted)
                }
                channel("Tint", value: tint) { try? engine?.spot(shown, tint: $0) }
            } else {
                colorPad(hsb, input: inputHSB, preview: pressPreview, profile: engine?.rgbProfile)
                huePad(hsb, input: inputHSB)
                HStack {
                    Picker("Channels", selection: Binding(get: { channels }, set: { space = $0 })) {
                        ForEach(artwork ? Channels.allCases : [.rgb, .hsb, .hex], id: \.self) {
                            Text($0.rawValue).tag($0)
                        }
                    }
                    PanelIcon(symbol: "eyedropper", label: "Sample Screen Color", action: sampleScreen)
                }
                channelFields(shown, hsb: inputHSB, engine: engine)
            }
            NumberRow(title: "Color Opacity", value: shown.a, range: 0...1, unit: .percent, precision: 0) {
                choose(shown.withAlpha($0))
            }
            if artwork {
                diagnostics(shown, engine: engine)
                if showsRecents { recentColors }
            }
        }
        .onAppear(perform: resetHex)
        .onChange(of: shown) { _, _ in if !hexFocused { resetHex() } }
        .onChange(of: channels) { _, _ in resetHex() }
        .onChange(of: color) { _, next in
            if lastRGBPick?.stored != next { lastRGBPick = nil }
        }
        .onChange(of: session.selectionRevision) { _, _ in lastRGBPick = nil }
        .onExitCommand(perform: cancelDrag)
        .onDisappear { if draft != nil { endDrag() } }
    }

    @ViewBuilder private func channelFields(_ shown: RGBAColor, hsb: HueChannels, engine: ColorEngine?) -> some View {
        switch channels {
        case .cmyk, .grayscale:
            if let engine, let inks = try? engine.separation(shown) {
                let recipe = ProcessRecipe(inks)
                if channels == .grayscale {
                    channel("Black", value: recipe.black) { try? engine.grayInk($0, alpha: shown.a) }
                } else {
                    ForEach(PanelInkChannel.allCases, id: \.self) { ink in
                        channel(ink.rawValue, value: recipe[keyPath: ink.key]) {
                            var next = recipe
                            next[keyPath: ink.key] = $0
                            return next.color(in: session, alpha: shown.a)
                        }
                    }
                }
            }
        case .rgb:
            let rgb = currentInput ?? shown
            rgbChannel("Red", rgb, \.r)
            rgbChannel("Green", rgb, \.g)
            rgbChannel("Blue", rgb, \.b)
        case .hsb:
            NumberRow(title: "Hue", value: hsb.hue * 360, range: 0...360, unit: .degrees, precision: 0) {
                var next = hsb
                next.hue = $0 / 360
                lastHue = next.hue
                choose(next.rgba)
            }
            channel("Saturation", value: hsb.saturation) {
                var next = hsb
                next.saturation = $0
                return next.rgba
            }
            channel("Brightness", value: hsb.brightness) {
                var next = hsb
                next.brightness = $0
                return next.rgba
            }
        case .hex:
            TextField("Hex", text: $hex)
                .textFieldStyle(.plain)
                .font(Theme.textData)
                .padding(.horizontal, Theme.space2)
                .frame(height: Theme.rowHeight)
                .background(Theme.stage, in: RoundedRectangle(cornerRadius: Theme.radiusSmall))
                .overlay(RoundedRectangle(cornerRadius: Theme.radiusSmall)
                    .strokeBorder(invalidHex ? Theme.danger : hexFocused ? Theme.accent : Theme.line))
                .focused($hexFocused)
                .onSubmit { commitHex() }
                .onExitCommand { resetHex(); hexFocused = false }
                .onChange(of: hexFocused) { _, active in if !active { commitHex() } }
                .help(invalidHex ? "Enter six RGB digits or eight RGBA digits." : "Hexadecimal RGB or RGBA")
        }
    }

    private func rgbChannel(_ title: String, _ color: RGBAColor, _ key: WritableKeyPath<RGBAColor, Double>) -> some View {
        channel(title, value: color[keyPath: key] * 255, range: 0...255, unit: .number, step: 1) {
            var next = color
            next.inks = nil
            next[keyPath: key] = $0 / 255
            return next
        }
    }

    private func channel(_ title: String, value: Double, range: ClosedRange<Double> = 0...1,
                         unit: FieldUnit = .percent, step: Double = 0.01,
                         make: @escaping (Double) -> RGBAColor?) -> some View {
        HStack(spacing: Theme.space2) {
            Text(title)
                .frame(width: Theme.space7, alignment: .leading)
                .accessibilityHidden(true)
            PanelSlider(title: title, value: value, range: range, step: step, discrete: {
                if let color = make($0) { choose(color) }
            }, preview: {
                if let color = make($0) { drag(color) }
            }, finish: endDrag, cancel: cancelDrag)
            NumberField(title: title, value: value, range: range, unit: unit, precision: unit == .percent ? 2 : 0,
                        commitsMatchingText: true) {
                if let color = make($0) { choose(color) }
            }
        }
    }

    @ViewBuilder private func diagnostics(_ shown: RGBAColor, engine: ColorEngine?) -> some View {
        let state = PanelColorDiagnostics(shown, engine: engine)
        let rgb = currentInput ?? shown
        if (currentInput.map { PanelColorDiagnostics($0, engine: engine).outOfGamut } ?? state.outOfGamut) {
            Button {
                if let proof = session.panelProof(rgb) { choose(proof) }
            } label: {
                Label("Outside Press Gamut · Use Proof", systemImage: "exclamationmark.triangle")
            }
            .buttonStyle(VectaButtonStyle())
            .help("Replace this RGB color with the press proof.")
        }
        if let coverage = state.coverage {
            Label("Total Ink \(coverage.formatted(.percent.precision(.fractionLength(0...1))))",
                  systemImage: state.excessiveCoverage ? "exclamationmark.triangle" : "drop")
                .font(Theme.textCaption)
                .foregroundStyle(state.excessiveCoverage ? Theme.danger : Theme.muted)
                .help(state.excessiveCoverage ? "Total ink coverage exceeds 300%." : "Combined process ink coverage")
        }
    }

    private var recentColors: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: Theme.hitMin), spacing: Theme.space1)], spacing: Theme.space1) {
            ForEach(RecentPaintColors.shared.colors, id: \.self) { entry in
                let value = recentColor(entry)
                Button { choose(value) } label: {
                    PaintChip(paint: .solid(value)).frame(width: Theme.space5, height: Theme.space5)
                }
                .buttonStyle(VectaIconButtonStyle(size: Theme.hitMin))
                .accessibilityLabel(value.hexString)
                .help("Recent color \(value.hexString)")
            }
        }
    }

    private func recentColor(_ entry: RecentPaintColors.Entry) -> RGBAColor {
        let color = entry.color
        guard let source = entry.rgbProfile, source != session.document.colorSettings.rgbProfile,
              let space = try? source.resolved(as: .rgb).colorSpace,
              let tagged = CGColor(colorSpace: space, components: [color.r, color.g, color.b, color.a]),
              let sample = NSColor(cgColor: tagged), let converted = session.panelSample(sample) else {
            return (try? session.colorEngine()?.refreshed(color)) ?? color
        }
        return converted
    }

    private func colorPad(_ hsb: HueChannels, input: HueChannels, preview: RGBAColor, profile: ResolvedProfile?) -> some View {
        GeometryReader { geometry in
            let size = geometry.size
            let inset = Theme.space3 / 2
            let width = max(1, size.width - 2 * inset)
            let height = max(1, size.height - 2 * inset)
            ZStack {
                Color(hue: hsb.hue, saturation: 1, brightness: 1)
                LinearGradient(colors: [RGBAColor.white.panelColor, .clear], startPoint: .leading, endPoint: .trailing)
                LinearGradient(colors: [.clear, RGBAColor.black.panelColor], startPoint: .top, endPoint: .bottom)
                Circle().fill(preview.panelColor(in: profile))
                    .overlay(Circle().strokeBorder(Theme.surface, lineWidth: Theme.controlLine))
                    .background(Circle().strokeBorder(Theme.fg, lineWidth: Theme.controlLine).padding(-Theme.controlLine))
                    .frame(width: Theme.space3, height: Theme.space3)
                    .position(x: inset + hsb.saturation * width, y: inset + (1 - hsb.brightness) * height)
            }
            .clipShape(RoundedRectangle(cornerRadius: Theme.radiusSmall))
            .gesture(DragGesture(minimumDistance: 0).onChanged { event in
                var next = input
                next.saturation = clamp((event.location.x - inset) / width, 0, 1)
                next.brightness = 1 - clamp((event.location.y - inset) / height, 0, 1)
                drag(next.rgba)
            }.onEnded { _ in endDrag() })
            .accessibilityHidden(true) // Accessible equivalents are the channel fields.
        }
        .frame(height: Theme.paintSquare)
    }

    private func huePad(_ hsb: HueChannels, input: HueChannels) -> some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                LinearGradient(colors: (0...6).map { Color(hue: Double($0) / 6, saturation: 1, brightness: 1) },
                               startPoint: .leading, endPoint: .trailing)
                Capsule().strokeBorder(Theme.surface, lineWidth: Theme.controlLine)
                    .frame(width: Theme.space2)
                    .offset(x: hsb.hue * max(0, geometry.size.width - Theme.space2))
            }
            .clipShape(RoundedRectangle(cornerRadius: Theme.radiusSmall))
            .gesture(DragGesture(minimumDistance: 0).onChanged { event in
                var next = input
                next.hue = clamp(event.location.x / max(1, geometry.size.width), 0, 1)
                lastHue = next.hue
                drag(next.rgba)
            }.onEnded { _ in endDrag() })
            .accessibilityHidden(true)
        }.frame(height: Theme.space4)
    }

    private func resetHex() {
        hex = (currentInput ?? draft ?? color).hexString
        invalidHex = false
    }

    private func commitHex() {
        guard hex != (currentInput ?? color).hexString else { invalidHex = false; return }
        guard let next = RGBAColor(hexText: hex, alpha: color.a) else { invalidHex = true; return }
        if let stored = storage(next) {
            applyChoice(stored, input: next)
            hex = (currentInput ?? stored).hexString
        }
        invalidHex = false
    }

    private func storage(_ value: RGBAColor) -> RGBAColor? {
        if !artwork || value.inks != nil { return value }
        return session.panelColorForStorage(value)
    }

    private func drag(_ next: RGBAColor) {
        guard let stored = storage(next) else { return }
        if draft == nil { begin?() }
        input = next.inks == nil ? next : nil
        draft = stored
        preview?(stored)
    }

    private func endDrag() {
        guard let next = draft else { return }
        let picked = input
        draft = nil
        input = nil
        if preview != nil {
            finish?()
            remember(picked, stored: next)
            record(next)
        } else {
            applyChoice(next, input: picked)
        }
    }

    private func cancelDrag() {
        guard draft != nil else { return }
        draft = nil
        input = nil
        cancel?()
    }

    private func choose(_ next: RGBAColor) {
        if let stored = storage(next) { applyChoice(stored, input: next) }
    }

    private func applyChoice(_ stored: RGBAColor, input: RGBAColor?) {
        remember(input, stored: stored)
        if stored != color { apply(stored) }
        record(stored)
    }

    private func remember(_ input: RGBAColor?, stored: RGBAColor) {
        if let input, input.inks == nil, stored.inks != nil {
            lastRGBPick = RGBPick(input: input, stored: stored)
        } else {
            lastRGBPick = nil
        }
    }

    private func record(_ stored: RGBAColor) {
        if artwork && showsRecents { RecentPaintColors.shared.record(stored, profile: session.document.colorSettings.rgbProfile) }
    }

    private func sampleScreen() {
        guard sampler == nil else { return }
        let picker = NSColorSampler()
        sampler = picker
        picker.show { sampled in
            MainActor.assumeIsolated {
                sampler = nil
                if let sampled, let value = artwork ? session.panelSample(sampled) : RGBAColor(panelColor: sampled) {
                    choose(value)
                }
            }
        }
    }
}
