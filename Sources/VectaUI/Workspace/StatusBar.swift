// The bottom status bar: zoom (type a percentage or pick a preset), artboard navigation, the active tool's hint,
// the pointer position, and the app's single place for transient messages (they clear after a few seconds).
//
// Observation: each part reads only what it shows. The zoom field reads `session.zoom` (not the viewport, so
// panning doesn't re-render it); the pointer readout is an AppKit view fed by `shell.pointerFeed`.
import AppKit
import SwiftUI
import VectaCore
import VectaTools

struct StatusBar: View {
    var body: some View {
        HStack(spacing: Theme.space3) {
            ZoomControl()
            StatusDivider()
            ArtboardNavigator()
            StatusDivider()
            PointerReadout()
            StatusDivider()
            ToolHint()
            Spacer(minLength: Theme.space2)
            StatusMessage()
        }
        .padding(.horizontal, Theme.space3)
        .frame(height: StatusBarLayout.height)
        .background(Theme.surface)
    }
}

enum StatusBarLayout {
    static let height: CGFloat = 26
    static let fieldHeight: CGFloat = 20
    /// How long a status message stays.
    static let messageDuration: Duration = .seconds(4)
}

private struct StatusDivider: View {
    var body: some View { Rectangle().fill(Theme.line).frame(width: 1, height: 14) }
}

/// Zoom as the status bar shows it.
enum ZoomFormat {
    static func percent(_ zoom: Double) -> String {
        let pct = zoom * 100
        return pct >= 10 ? "\(Int(pct.rounded()))%" : String(format: "%.1f%%", pct)
    }

    /// Parses "150", "150%" or " 75 % " into a zoom factor within the viewport's limits.
    static func parse(_ text: String) -> Double? {
        let digits = text.replacingOccurrences(of: "%", with: "").trimmingCharacters(in: .whitespaces)
        guard let value = Double(digits), value > 0 else { return nil }
        return clamp(value / 100, Viewport.minZoom, Viewport.maxZoom)
    }

    static let presets: [Double] = [0.25, 0.5, 0.6667, 1, 1.5, 2, 3, 4, 8, 16]
}

private struct ZoomControl: View {
    @Environment(EditorSession.self) private var session
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        let zoom = session.zoom
        HStack(spacing: 0) {
            TextField("Zoom", text: $text)
                .labelsHidden()
                .textFieldStyle(.plain)
                .font(Theme.textData)
                .multilineTextAlignment(.trailing)
                .focused($focused)
                .frame(width: 52, height: StatusBarLayout.fieldHeight)
                .padding(.horizontal, Theme.space1)
                .onAppear { text = ZoomFormat.percent(zoom) }
                .onChange(of: zoom) { _, z in if !focused { text = ZoomFormat.percent(z) } }
                .onChange(of: focused) { _, f in if !f { text = ZoomFormat.percent(session.zoom) } }
                .onSubmit {
                    if let z = ZoomFormat.parse(text) { session.setZoom(z, animated: true) }
                    text = ZoomFormat.percent(session.zoom)
                    CanvasFocus.restore()
                }
            Menu {
                ForEach(ZoomFormat.presets, id: \.self) { z in
                    Button(ZoomFormat.percent(z)) { session.setZoom(z, animated: true) }
                }
                Divider()
                Button("Fit Artboard in Window") { session.fitArtboardInWindow() }
                Button("Fit All in Window") { session.fitAllInWindow() }
            } label: {
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .padding(.trailing, Theme.space1)
            .help("Zoom presets")
        }
        .background(RoundedRectangle(cornerRadius: Theme.radiusSmall).fill(focused ? Theme.stage : .clear))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusSmall)
            .strokeBorder(focused ? Theme.accent : Theme.line, lineWidth: focused ? 2 : 1))
        .help("Zoom — type a percentage and press Return")
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Zoom")
        .accessibilityValue(ZoomFormat.percent(zoom))
    }
}

/// Previous / next artboard and a menu of all artboards. Choosing one fits it in the window.
private struct ArtboardNavigator: View {
    @Environment(EditorSession.self) private var session

    var body: some View {
        let _ = session.commitRevision
        let names = session.document.artboards.map(\.name)
        let current = min(session.shell.currentArtboard, max(names.count - 1, 0))
        HStack(spacing: 2) {
            Button { session.goToPreviousArtboard() } label: { Image(systemName: "chevron.left").font(.system(size: 10, weight: .semibold)) }
                .buttonStyle(VectaIconButtonStyle(size: 20))
                .unavailable(because: current > 0 ? nil : "This is the first artboard.")
                .accessibilityLabel("Previous artboard")
            Menu {
                ForEach(Array(names.enumerated()), id: \.offset) { i, name in
                    Button("\(i + 1)  \(name)") { session.goToArtboard(i) }
                }
            } label: {
                Text(names.isEmpty ? "No artboards" : names[current])
                    .font(Theme.textLabel)
                    .foregroundStyle(Theme.fg)
                    .lineLimit(1)
                    .frame(maxWidth: 140)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(names.isEmpty)
            .help("Go to an artboard")
            Button { session.goToNextArtboard() } label: { Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)) }
                .buttonStyle(VectaIconButtonStyle(size: 20))
                .unavailable(because: current < names.count - 1 ? nil : "This is the last artboard.")
                .accessibilityLabel("Next artboard")
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Artboard \(names.isEmpty ? 0 : current + 1) of \(names.count)")
    }
}

/// What the active tool does, in one line.
private struct ToolHint: View {
    @Environment(EditorSession.self) private var session

    var body: some View {
        let tool = session.activeToolID
        Text(ToolHints.hint(for: tool))
            .font(Theme.textLabel)
            .foregroundStyle(Theme.muted)
            .lineLimit(1)
            .truncationMode(.tail)
            .help(tool.title)
    }
}

enum ToolHints {
    static func hint(for tool: ToolID) -> String {
        switch tool {
        case .selection: "Selection: click to select, drag to move; Shift adds, Option-drag copies"
        case .directSelection: "Direct Selection: select anchors and handles; drag to reshape"
        case .pen: "Pen: click for corners, drag for curves; click the first anchor to close"
        case .addAnchor: "Add Anchor Point: click a path segment"
        case .deleteAnchor: "Delete Anchor Point: click an anchor"
        case .anchorPoint: "Anchor Point: click to make a corner, drag to make it smooth"
        case .curvature: "Curvature: click to place smooth points; double-click for a corner"
        case .type: "Type: click for point type, drag for area type"
        case .line: "Line Segment: drag; Shift constrains the angle"
        case .rectangle, .roundedRectangle, .ellipse: "\(tool.title): drag; Shift constrains, Option draws from the centre"
        case .polygon, .star: "\(tool.title): drag from the centre; Shift keeps it upright"
        case .pencil: "Pencil: drag to draw a smoothed path"
        case .brush: "Paintbrush: drag to paint; pressure varies the width"
        case .eraser: "Eraser: drag across artwork to erase"
        case .scissors: "Scissors: click a path to cut it"
        case .knife: "Knife: drag across shapes to slice them"
        case .rotate, .reflect, .scale, .shear: "\(tool.title): click to set the origin, drag to transform"
        case .shapeBuilder: "Shape Builder: drag across regions to merge; Option removes"
        case .gradient: "Gradient: drag to set the gradient's direction and length"
        case .eyedropper: "Eyedropper: click artwork to copy its appearance"
        case .artboard: "Artboard: drag to create or move artboards"
        case .hand: "Hand: drag to move the view (hold Space with any tool)"
        case .zoom: "Zoom: click to zoom in, Option-click to zoom out, drag to zoom to an area"
        }
    }
}

/// "X 123  Y 456" in the document's units, from the pointer feed. AppKit-drawn, so pointer moves cost no
/// SwiftUI work.
private struct PointerReadout: NSViewRepresentable {
    @Environment(EditorSession.self) private var session

    func makeNSView(context: Context) -> PointerReadoutView { PointerReadoutView(session: session) }
    func updateNSView(_ v: PointerReadoutView, context: Context) {}
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: PointerReadoutView, context: Context) -> CGSize? {
        PointerReadoutView.size
    }
}

final class PointerReadoutView: NSView {
    static let size = CGSize(width: 150, height: 18)
    private weak var session: EditorSession?
    private var shown: String?
    private var pending = false

    init(session: EditorSession) {
        self.session = session
        super.init(frame: CGRect(origin: .zero, size: Self.size))
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel("Pointer position")
        session.shell.pointerFeed.onChange = { [weak self] in self?.feedChanged() }
        feedChanged()
    }
    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: NSSize { Self.size }
    override var isFlipped: Bool { true }

    /// Coalesces to one redraw per run-loop turn.
    private func feedChanged() {
        guard !pending else { return }
        pending = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.pending = false
                let text = self.formatted()
                guard text != self.shown else { return }
                self.shown = text
                self.needsDisplay = true
                self.setAccessibilityValue(text)
            }
        }
    }

    private func formatted() -> String {
        guard let session, let p = session.shell.pointerFeed.location else { return "X –   Y –" }
        let unit = session.document.settings.units
        let origin = session.currentArtboardFrame?.origin ?? .zero
        let x = (Double(p.x) - Double(origin.x)) / unit.pointsPerUnit
        let y = (Double(p.y) - Double(origin.y)) / unit.pointsPerUnit
        let decimals = unit.pointsPerUnit >= 10 ? 2 : 0
        return String(format: "X %.\(decimals)f   Y %.\(decimals)f %@", x, y, unit.abbreviation)
    }

    override func draw(_ dirtyRect: NSRect) {
        let font = Theme.NS.textData
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: Theme.NS.muted]
        let lineHeight = ceil(font.ascender - font.descender)
        NSAttributedString(string: shown ?? formatted(), attributes: attrs)
            .draw(at: NSPoint(x: 0, y: ((bounds.height - lineHeight) / 2).rounded()))
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// The transient message (`session.message`), cleared a few seconds after it appears; otherwise Proof Colors
/// progress while the canvas shows a temporary picture, or why the proof could not be shown.
private struct StatusMessage: View {
    @Environment(EditorSession.self) private var session
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let message = session.message
        let proof = message == nil ? ColorStatusText.proof(session.shell.canvasColor.proof) : nil
        HStack(spacing: Theme.space1) {
            if session.shell.isSaving { ProgressView().controlSize(.mini) }
            Text(message ?? proof?.text ?? "")
                .font(Theme.textLabel)
                .foregroundStyle(message == nil ? Theme.muted : Theme.fg)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(proof?.help ?? "")
        }
        .animation(reduceMotion ? nil : Theme.ease(Theme.dur2), value: message ?? proof?.text)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
        .task(id: message) {
            guard let message else { return }
            try? await Task.sleep(for: StatusBarLayout.messageDuration)
            if !Task.isCancelled, session.message == message { session.message = nil }
        }
    }
}
