import SwiftUI
import VectaCore
import VectaIO

struct ExportDialogSettings {
    enum Scope: String, CaseIterable { case artboards, artwork, selection }
    var scope = Scope.artboards
    var artboards = IndexSet(integer: 0)
    var scale = 1.0
    var usesBackground = false
    var background = RGBAColor.white
    var quality = 0.9
    var outlineText = false
    var precision = 3
    var colorConversion: ExportOptions.ColorConversion = .preserve
    var embedProfiles = true
    var includeOutputIntent = false
    var bitsPerComponent = 8

    static func defaults(for format: DocumentFormat, mode: DocumentColorMode) -> Self {
        var settings = Self()
        if format == .pdf {
            settings.includeOutputIntent = mode == .cmyk
        } else if [.tiff, .jpeg].contains(format) {
            settings.colorConversion = mode == .cmyk ? .toCMYK : .toRGB
        }
        return settings
    }

    func options(in document: Document, selection: Selection, format: DocumentFormat = .png) -> ExportOptions? {
        let exportScope: ExportOptions.Scope
        switch scope {
        case .artboards:
            let indices = artboards.filter { document.artboards.indices.contains($0) }
            guard !indices.isEmpty else { return nil }
            exportScope = .artboards(Array(indices))
        case .artwork:
            guard !document.artworkBounds.isEmpty else { return nil }
            exportScope = .artwork
        case .selection:
            let ids = Set(document.topLevel(selection.nodes))
            guard !ids.isEmpty, !document.visualBounds(of: ids).isEmpty else { return nil }
            exportScope = .selection(ids)
        }
        var options = ExportOptions(scope: exportScope, scale: scale, background: usesBackground ? background : nil,
                                    quality: quality, outlineText: outlineText, precision: precision)
        if [.pdf, .tiff, .jpeg].contains(format) {
            options.colorConversion = colorConversion
            options.embedProfiles = embedProfiles
        }
        if format == .pdf { options.includeOutputIntent = includeOutputIntent }
        if format == .tiff { options.bitsPerComponent = bitsPerComponent }
        return options
    }

    func pixelRegion(in document: Document, selection: Selection) -> CGRect? {
        switch scope {
        case .artboards:
            guard artboards.count == 1, let index = artboards.first, document.artboards.indices.contains(index) else { return nil }
            return document.artboards[index].frame
        case .artwork: return document.artworkBounds
        case .selection: return document.visualBounds(of: selection.nodes)
        }
    }
}

struct ExportDialog: View {
    @Environment(EditorSession.self) private var session
    let format: DocumentFormat
    let close: () -> Void
    let export: (ExportOptions) -> Void
    @State private var settings: ExportDialogSettings

    init(format: DocumentFormat, mode: DocumentColorMode, close: @escaping () -> Void,
         export: @escaping (ExportOptions) -> Void) {
        self.format = format
        self.close = close
        self.export = export
        _settings = State(initialValue: .defaults(for: format, mode: mode))
    }

    private var raster: Bool { [.png, .jpeg, .tiff].contains(format) }

    var body: some View {
        let _ = session.commitRevision
        let _ = session.selectionRevision
        let document = session.document
        let selection = session.selection
        let options = settings.options(in: document, selection: selection, format: format)
        let reason: String? = options == nil ? unavailableReason() : nil
        SheetFrame(title: "Export \(format.title)", confirmTitle: "Export…", unavailable: reason, close: close, confirm: {
            guard let options else { return }
            export(options)
        }) {
            EnumPicker(title: "Scope", values: ExportDialogSettings.Scope.allCases, value: $settings.scope)
            if settings.scope == .artboards {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: Theme.space1) {
                        ForEach(Array(document.artboards.enumerated()), id: \.element.id) { index, board in
                            Toggle(board.name, isOn: Binding(get: { settings.artboards.contains(index) }, set: { on in
                                if on { settings.artboards.insert(index) } else { settings.artboards.remove(index) }
                            }))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: min(Theme.space7 * 2, CGFloat(document.artboards.count) * Theme.rowHeight))
            }
            if raster {
                NumberRow(title: "Scale", value: settings.scale, range: 0.001...100, unit: .percent, precision: 1) { settings.scale = $0 }
                if let rect = settings.pixelRegion(in: document, selection: selection), !rect.isEmpty {
                    pixelSize("Pixel Width", dimension: rect.width)
                    pixelSize("Pixel Height", dimension: rect.height)
                }
                Toggle("Custom Background", isOn: $settings.usesBackground)
                    .onChange(of: settings.usesBackground) { _, enabled in
                        if enabled, settings.background == .white, let paper = session.panelStandardColor(white: true) {
                            settings.background = paper
                        }
                    }
                    .help(format == .jpeg ? "JPEG uses white when a custom background is off." : "Use a solid color behind the artwork.")
                if settings.usesBackground {
                    LabeledContent("Background") {
                        SolidColorWell(title: "Background", color: settings.background, apply: { settings.background = $0 })
                    }
                }
            }
            if format == .jpeg {
                NumberRow(title: "JPEG Quality", value: settings.quality, range: 0...1, unit: .percent, precision: 0) { settings.quality = $0 }
            }
            if [.pdf, .tiff, .jpeg].contains(format) {
                Picker("Color Conversion", selection: $settings.colorConversion) {
                    Text("Preserve Document Colors").tag(ExportOptions.ColorConversion.preserve)
                    Text("Convert to CMYK").tag(ExportOptions.ColorConversion.toCMYK)
                    Text("Convert to RGB").tag(ExportOptions.ColorConversion.toRGB)
                }
                Toggle("Embed ICC Profiles", isOn: $settings.embedProfiles)
            }
            if format == .pdf {
                Toggle("Include PDF/X Output Intent", isOn: $settings.includeOutputIntent)
                    .help("Declare the document’s CMYK profile as the intended printing condition.")
            }
            if format == .tiff {
                Picker("Bits per Channel", selection: $settings.bitsPerComponent) {
                    Text("8 bits").tag(8)
                    Text("16 bits").tag(16)
                }
            }
            if format == .svg || format == .pdf { Toggle("Outline Text", isOn: $settings.outlineText) }
            if format == .svg {
                NumberRow(title: "Decimal Places", value: Double(settings.precision), range: 0...12, precision: 0) { settings.precision = Int($0.rounded()) }
            }
        }
    }

    private func pixelSize(_ title: String, dimension: Double) -> some View {
        NumberRow(title: title, value: ceil(dimension * settings.scale), range: 1...100_000,
                  unit: .length(.pixels), precision: 0) { settings.scale = clamp($0.rounded() / dimension, 0.001, 100) }
    }

    private func unavailableReason() -> String {
        switch settings.scope {
        case .artboards: "Choose at least one artboard."
        case .artwork: "The document has no visible artwork."
        case .selection: "Select artwork to export."
        }
    }
}
