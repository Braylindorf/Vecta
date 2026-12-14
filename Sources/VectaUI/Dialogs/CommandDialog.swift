import SwiftUI
import VectaCore
import VectaTools

enum CommandDialogKind {
    case move, rotate, scale, reflect, shear, offsetPath, simplify

    var title: String {
        switch self {
        case .move: "Move"
        case .rotate: "Rotate"
        case .scale: "Scale"
        case .reflect: "Reflect"
        case .shear: "Shear"
        case .offsetPath: "Offset Path"
        case .simplify: "Simplify"
        }
    }

    var supportsCopy: Bool { self != .offsetPath && self != .simplify }
}

struct CommandDialogValues: Equatable {
    var x = 10.0
    var y = 0.0
    var angle = 45.0
    var horizontalScale = 1.25
    var verticalScale = 1.25
    var uniform = true
    var distance = 10.0
    var tolerance = 1.0
    var miterLimit = 4.0
    var axis = ReflectAxis.horizontal
    var join = LineJoin.miter

    func command(for kind: CommandDialogKind, copy: Bool = false, pivot: CGPoint? = nil) -> EditCommand {
        switch kind {
        case .move: .move(dx: x, dy: y, copy: copy)
        case .rotate: .rotate(degrees: angle, pivot: pivot, copy: copy)
        case .scale: .scale(x: horizontalScale, y: uniform ? horizontalScale : verticalScale, pivot: pivot, copy: copy)
        case .reflect: .reflect(axis, pivot: pivot, copy: copy)
        case .shear: .shear(degrees: angle, axis: axis, pivot: pivot, copy: copy)
        case .offsetPath: .offsetPath(distance: distance, join: join, miterLimit: miterLimit)
        case .simplify: .simplify(tolerance: tolerance)
        }
    }
}

@Observable
final class CommandDialogPreview {
    private var original: Document?
    private var originalSelection = Selection()
    private var entry: UUID?
    private var changed = false
    private(set) var initialAnchors: Int?
    private(set) var previewAnchors: Int?

    func open(_ session: EditorSession, countAnchors: Bool) {
        session.endPendingToolEdits()
        original = session.document
        originalSelection = session.selection
        entry = session.history.current.id
        if countAnchors { initialAnchors = anchors(session.document, selection: originalSelection) }
    }

    func update(_ session: EditorSession, command: EditCommand, enabled: Bool) {
        guard let original, entry == session.history.current.id else { return }
        guard enabled else { reset(session); return }
        guard let (document, selection) = session.previewPanelCommand(command, in: original, selection: originalSelection) else {
            reset(session)
            return
        }
        changed = true
        if initialAnchors != nil { previewAnchors = anchors(document, selection: selection) }
    }

    func reset(_ session: EditorSession) {
        if changed, entry == session.history.current.id {
            session.revert()
            session.selection = originalSelection
        }
        changed = false
        previewAnchors = nil
    }

    func apply(_ session: EditorSession, command: EditCommand) {
        reset(session)
        original = nil
        session.run(command)
    }

    private func anchors(_ document: Document, selection: Selection) -> Int {
        var total = 0
        for id in document.topLevel(selection.nodes) {
            document.node(id)?.forEachDescendant { node in
                if let path = node.path {
                    total += path.subpaths.reduce(0) { $0 + $1.anchors.count }
                }
            }
        }
        return total
    }
}

struct CommandDialog: View {
    @Environment(EditorSession.self) private var session
    let kind: CommandDialogKind
    let close: () -> Void
    @State private var values = CommandDialogValues()
    @State private var showPreview = true
    @State private var preview = CommandDialogPreview()
    @State private var ready = false
    @State private var unavailable: String?
    @State private var copyUnavailable: String?

    var body: some View {
        let _ = session.commitRevision
        let command = values.command(for: kind, pivot: session.dialogAnchor)
        let unit = FieldUnit.length(session.document.settings.units)
        SheetFrame(title: kind.title, unavailable: ready ? unavailable : "Preparing the selection…",
                   secondaryUnavailable: ready ? copyUnavailable : "Preparing the selection…",
                   secondaryTitle: kind.supportsCopy ? "Copy" : nil, secondary: { apply(copy: true) },
                   close: { preview.reset(session); close() }, confirm: { apply(copy: false) }) {
            fields(unit: unit)
            if kind == .simplify, let initial = preview.initialAnchors {
                Text("\(initial) anchors → \(preview.previewAnchors ?? initial) anchors")
                    .font(Theme.textData).foregroundStyle(Theme.muted)
                    .accessibilityLabel("\(initial) anchors before, \(preview.previewAnchors ?? initial) after")
            }
            Toggle("Preview", isOn: $showPreview)
                .disabled(unavailable != nil)
                .help(unavailable ?? "Show changes on the canvas before applying them")
        }
        .onAppear {
            preview.open(session, countAnchors: kind == .simplify)
            ready = true
            update(command)
        }
        .onChange(of: values) { _, next in update(next.command(for: kind, pivot: session.dialogAnchor)) }
        .onChange(of: showPreview) { _, _ in update(command) }
        .onDisappear { preview.reset(session) }
    }

    @ViewBuilder private func fields(unit: FieldUnit) -> some View {
        switch kind {
        case .move:
            NumberRow(title: "Horizontal", value: values.x, unit: unit) { values.x = $0 }
            NumberRow(title: "Vertical", value: values.y, unit: unit) { values.y = $0 }
        case .rotate, .shear:
            NumberRow(title: "Angle", value: values.angle, range: kind == .shear ? -89...89 : -360...360, unit: .degrees) { values.angle = $0 }
            if kind == .shear { axis }
        case .reflect:
            axis
        case .scale:
            Toggle("Uniform", isOn: $values.uniform)
            NumberRow(title: values.uniform ? "Scale" : "Horizontal", value: values.horizontalScale,
                      range: 0.001...100, unit: .percent) { values.horizontalScale = $0 }
            NumberRow(title: "Vertical", value: values.uniform ? values.horizontalScale : values.verticalScale,
                      range: 0.001...100, unit: .percent) { values.verticalScale = $0 }
                .disabled(values.uniform)
                .help(values.uniform ? "Turn off Uniform to scale the axes independently." : "Vertical scale")
        case .offsetPath:
            NumberRow(title: "Offset", value: values.distance, range: -10_000...10_000, unit: unit) { values.distance = $0 }
            EnumPicker(title: "Join", values: LineJoin.allCases, value: $values.join)
            NumberRow(title: "Miter Limit", value: values.miterLimit, range: 1...1000) { values.miterLimit = $0 }
                .disabled(values.join != .miter)
                .help(values.join == .miter ? "Maximum miter length relative to the offset" : "Choose Miter join to set a limit.")
        case .simplify:
            NumberRow(title: "Tolerance", value: values.tolerance, range: 0.001...1000, unit: unit, precision: 3) { values.tolerance = $0 }
        }
    }

    private var axis: some View {
        EnumPicker(title: "Axis", values: ReflectAxis.allCases, value: $values.axis)
    }

    private func update(_ command: EditCommand) {
        preview.reset(session)
        let availability = session.availability(of: command)
        unavailable = availability.enabled ? nil : availability.reason ?? "This action is unavailable for the selection."
        if kind.supportsCopy {
            let copy = session.availability(of: values.command(for: kind, copy: true, pivot: session.dialogAnchor))
            copyUnavailable = copy.enabled ? nil : copy.reason ?? "This selection cannot be copied."
        }
        preview.update(session, command: command, enabled: showPreview && availability.enabled)
    }

    private func apply(copy: Bool) {
        preview.apply(session, command: values.command(for: kind, copy: copy, pivot: session.dialogAnchor))
        close()
    }
}
