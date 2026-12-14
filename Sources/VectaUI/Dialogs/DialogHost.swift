// OWNER: lead (contract) for the signatures. Presents the sheet for EditorSession.dialog.
import SwiftUI
import VectaCore
import VectaIO

/// Attach to a document window's root view: shows the sheet for the session's current dialog request.
public struct DialogHost: ViewModifier {
    @Environment(EditorSession.self) private var session
    @State private var pendingExport: (DocumentFormat, ExportOptions)?
    public init() {}

    public func body(content: Content) -> some View {
        @Bindable var session = session
        content.sheet(item: $session.dialog, onDismiss: didDismiss) { request in
            DialogContent(request: request, close: close) { format, options in
                pendingExport = (format, options)
                close()
            }
            .environment(session)
            .id(request.id)
        }
    }

    private func close() {
        session.dialog = nil
        session.dialogAnchor = nil
    }

    private func didDismiss() {
        if session.dialog == nil { session.dialogAnchor = nil }
        if let (format, options) = pendingExport {
            pendingExport = nil
            DocumentActions.export(session, format: format, options: options)
        }
    }
}

struct DialogContent: View {
    @Environment(EditorSession.self) private var session
    let request: DialogRequest
    let close: () -> Void
    let export: (DocumentFormat, ExportOptions) -> Void

    var body: some View {
        let _ = session.commitRevision
        switch request {
        case .move: CommandDialog(kind: .move, close: close)
        case .rotate: CommandDialog(kind: .rotate, close: close)
        case .scale: CommandDialog(kind: .scale, close: close)
        case .reflect: CommandDialog(kind: .reflect, close: close)
        case .shear: CommandDialog(kind: .shear, close: close)
        case .offsetPath: CommandDialog(kind: .offsetPath, close: close)
        case .simplify: CommandDialog(kind: .simplify, close: close)
        case .export(let format):
            ExportDialog(format: format, mode: session.colorMode, close: close) { options in
                export(format, options)
            }
        case .documentSetup: DocumentSetupDialog(settings: session.document.settings, close: close)
        case .artboardOptions(let id):
            if let board = session.document.artboards.first(where: { $0.id == id }) {
                ArtboardOptionsDialog(board: board, units: session.document.settings.units, close: close)
            } else { unavailable("Artboard Options", message: "This artboard was removed.", close: close) }
        case .layerOptions(let id):
            if let layer = session.document.layer(id) {
                LayerOptionsDialog(layer: layer, close: close)
            } else { unavailable("Layer Options", message: "This layer was removed.", close: close) }
        case .polygonOptions: ShapeOptionsDialog(kind: .polygon, options: session.options, close: close)
        case .starOptions: ShapeOptionsDialog(kind: .star, options: session.options, close: close)
        case .roundedRectangleOptions: ShapeOptionsDialog(kind: .roundedRectangle, options: session.options, close: close)
        case .preferences: PreferencesDialog(options: session.options, settings: session.document.settings, close: close)
        }
    }

    private func unavailable(_ title: String, message: String, close: @escaping () -> Void) -> some View {
        SheetFrame(title: title, confirmTitle: "Close", close: close, confirm: close) { Text(message) }
    }
}

struct SheetFrame<Content: View>: View {
    let title: String
    var confirmTitle = "OK"
    var unavailable: String?
    var secondaryUnavailable: String?
    var secondaryTitle: String?
    var secondary: (() -> Void)?
    let close: () -> Void
    let confirm: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.space4) {
            Text(title).font(Theme.textTitle).accessibilityAddTraits(.isHeader)
            ViewThatFits(in: .vertical) {
                fields.fixedSize(horizontal: false, vertical: true)
                ScrollView { fields }
            }
            HStack(spacing: Theme.space2) {
                Spacer()
                Button("Cancel", action: close)
                    .buttonStyle(VectaButtonStyle())
                    .keyboardShortcut(.cancelAction)
                if let secondary, let secondaryTitle {
                    Button(secondaryTitle, action: secondary)
                        .buttonStyle(VectaButtonStyle())
                        .disabled(secondaryUnavailable != nil)
                        .help(secondaryUnavailable ?? secondaryTitle)
                }
                Button(confirmTitle, action: confirm)
                    .buttonStyle(VectaButtonStyle(.primary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(unavailable != nil)
                    .help(unavailable ?? confirmTitle)
            }
        }
        .padding(Theme.space5)
        .frame(width: Theme.sheetWidth)
        .background(Theme.surface)
        .foregroundStyle(Theme.fg)
        .font(Theme.textBody)
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: Theme.space2) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
