// File ▸ New: a template gallery (saved templates and built-in categories) beside the new document's settings.
// Picking a tile fills the settings; editing a value by hand leaves the template, and a tile stays highlighted
// only while the settings still match it. Double-click a tile to create right away.
import SwiftUI
import VectaCore

struct NewDocumentSettings {
    enum BoardLayout: String, CaseIterable, Identifiable, Sendable, Hashable, Codable {
        case row, column, grid
        var id: String { rawValue }
        var label: String {
            switch self {
            case .row: "Row"
            case .column: "Column"
            case .grid: "Grid"
            }
        }
    }
    enum Orientation: String, CaseIterable { case portrait, landscape }

    var name = "Untitled"
    var width = BoardPreset.hd.size.width
    var height = BoardPreset.hd.size.height
    var units = MeasurementUnit.pixels
    var count = 1
    var layout = BoardLayout.row
    var spacing = 40.0
    var colorSettings = ColorSettings()

    var orientation: Orientation {
        get { width >= height ? .landscape : .portrait }
        set { if newValue != orientation { swap(&width, &height) } }
    }

    var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var valid: Bool {
        !trimmedName.isEmpty && (0.1...1_000_000).contains(width) && (0.1...1_000_000).contains(height)
            && (1...100).contains(count) && (0...100_000).contains(spacing)
    }

    /// The current settings represented as a template (for Save as Template, footer summary and matching).
    var template: DocumentTemplate {
        DocumentTemplate(
            name: trimmedName,
            width: width,
            height: height,
            units: units,
            artboardCount: count,
            artboardLayout: layout,
            artboardSpacing: spacing,
            colorSettings: colorSettings
        )
    }

    mutating func apply(_ preset: BoardPreset) {
        width = preset.size.width
        height = preset.size.height
        units = preset.units
        colorSettings.mode = preset.units == .pixels ? .rgb : .cmyk
    }

    mutating func apply(_ template: DocumentTemplate, saved: Bool) {
        width = template.width
        height = template.height
        units = template.units
        if saved {
            count = template.artboardCount
            layout = template.artboardLayout
            spacing = template.artboardSpacing
            colorSettings = template.colorSettings
        } else {
            colorSettings.mode = template.colorSettings.mode
        }
    }

    func document() -> Document? {
        guard valid else { return nil }
        let columns: Int = switch layout {
        case .row: count
        case .column: 1
        case .grid: Int(ceil(sqrt(Double(count))))
        }
        let boards = (0..<count).map { index in
            let x = Double(index % columns) * (width + spacing)
            let y = Double(index / columns) * (height + spacing)
            return Artboard(name: "Artboard \(index + 1)", frame: CGRect(x: x, y: y, width: width, height: height))
        }
        guard let engine = try? ColorEngine(settings: colorSettings) else { return nil }
        let swatches: [Swatch]
        if colorSettings.mode == .cmyk {
            guard let inks = try? Self.printSwatches(engine: engine) else { return nil }
            swatches = inks
        } else {
            swatches = Document.defaultSwatches
        }
        return Document(artboards: boards, swatches: swatches, settings: DocumentSettings(units: units),
                        colorSettings: colorSettings)
    }

    private static func printSwatches(engine: ColorEngine) throws -> [Swatch] {
        let recipes: [(String, Double, Double, Double, Double)] = [
            ("Paper White", 0, 0, 0, 0),
            ("Black (100 K)", 0, 0, 0, 1),
            ("Rich Black", 0.6, 0.4, 0.4, 1),
            ("Registration (All Plates)", 1, 1, 1, 1),
            ("Cyan", 1, 0, 0, 0),
            ("Magenta", 0, 1, 0, 0),
            ("Yellow", 0, 0, 1, 0),
            ("Cyan 50%", 0.5, 0, 0, 0),
            ("Magenta 50%", 0, 0.5, 0, 0),
            ("Yellow 50%", 0, 0, 0.5, 0),
            ("Black 50%", 0, 0, 0, 0.5),
        ]
        return try recipes.map { name, c, m, y, k in
            Swatch(name: name, paint: .solid(try engine.cmyk(cyan: c, magenta: m, yellow: y, black: k)))
        }
    }
}

/// The New Document footer line and template matching, kept out of the view so they can be tested.
struct NewDocumentSummary {
    let text: String
    let spoken: String

    init(_ t: DocumentTemplate) {
        let profile = t.colorSettings.mode == .cmyk ? t.colorSettings.cmykProfile.name : t.colorSettings.rgbProfile.name
        var parts = [t.sizeSummary]
        if t.units != .pixels && t.units != .points { parts.append(t.pointSummary) }
        if t.artboardCount > 1 {
            parts.append("\(t.artboardCount) artboards (\(t.artboardLayout.label))")
        }
        parts.append(t.colorModeLabel)
        parts.append(profile)
        text = parts.joined(separator: " · ")

        let w = t.units.formatPoints(t.width)
        let h = t.units.formatPoints(t.height)
        let boards = t.artboardCount == 1 ? "1 artboard" : "\(t.artboardCount) artboards"
        spoken = "Document size \(w) by \(h) \(t.units.displayName.lowercased()), \(boards), \(t.colorModeLabel), \(profile)"
    }

    /// Whether the settings `a` match template `t` (built-ins: size within 0.5 pt; saved: every setting).
    static func matches(_ a: DocumentTemplate, _ t: DocumentTemplate, everySetting: Bool) -> Bool {
        guard abs(a.width - t.width) < 0.5, abs(a.height - t.height) < 0.5 else { return false }
        guard everySetting else { return true }
        guard a.artboardCount == t.artboardCount, a.colorSettings == t.colorSettings else { return false }
        if a.artboardCount > 1 {
            guard a.artboardLayout == t.artboardLayout, abs(a.artboardSpacing - t.artboardSpacing) < 0.5 else { return false }
        }
        return true
    }
}

/// Creates a named document from a template gallery or custom artboard settings.
public struct NewDocumentView: View {
    let onCreate: (Document, String) -> Void
    let onCancel: () -> Void
    /// A template to start from (applied once when the sheet appears); nil starts from the defaults.
    var startingTemplate: DocumentTemplate? = nil
    /// Whether `startingTemplate` is applied in full like a saved one, not just its size and mode.
    var startingTemplateIsSaved = false

    private let templates: DocumentTemplates
    private let defaults: any ShellSettingsStore
    private static let categoryKey = "vecta.newDocument.category"
    private static let unitKey = "vecta.newDocument.unit"

    @State private var storedCategory: String
    @State private var settings = NewDocumentSettings()
    @State private var appliedStartingTemplate = false
    @State private var creationError: String?
    @State private var savingTemplate = false
    @State private var templateName = ""
    @State private var renamingID: UUID?
    @State private var renameText = ""

    /// The sheet's size. The start window is sized to hold it.
    static let size = CGSize(width: 900, height: 600)
    private static let sidebarWidth: CGFloat = 172
    private static let detailsWidth: CGFloat = 300
    private static let labelWidth: CGFloat = 84
    /// Every settings control is this wide, so the column reads as one aligned edge.
    private static let controlWidth: CGFloat = detailsWidth - Theme.space4 * 2 - labelWidth - Theme.space2
    /// The compact menu beside the artboard count field.
    private static let sideMenuWidth: CGFloat = 84
    private static let fieldHeight: CGFloat = 22

    public init(onCreate: @escaping (Document, String) -> Void, onCancel: @escaping () -> Void) {
        self.init(startingTemplate: nil, startingTemplateIsSaved: false, startingCategory: nil,
                  templates: .shared, defaults: ShellDefaults.store, onCreate: onCreate, onCancel: onCancel)
    }

    init(startingTemplate: DocumentTemplate?, startingTemplateIsSaved: Bool = false,
         startingCategory: TemplateCategory? = nil,
         templates: DocumentTemplates = .shared,
         defaults: any ShellSettingsStore = ShellDefaults.store,
         onCreate: @escaping (Document, String) -> Void, onCancel: @escaping () -> Void) {
        self.onCreate = onCreate
        self.onCancel = onCancel
        self.startingTemplate = startingTemplate
        self.startingTemplateIsSaved = startingTemplateIsSaved
        self.templates = templates
        self.defaults = defaults
        let initialCategory = startingCategory?.rawValue ?? defaults.string(forKey: Self.categoryKey) ?? ""
        _storedCategory = State(initialValue: initialCategory)
    }

    private var category: TemplateCategory {
        TemplateCategory(rawValue: storedCategory) ?? (templates.saved.isEmpty ? .web : .saved)
    }

    private var items: [DocumentTemplate] {
        category == .saved ? templates.saved : category.builtIns
    }

    private var current: DocumentTemplate { settings.template }

    private var currentTemplateName: String? {
        items.first { matches($0, saved: category == .saved) }?.name
    }

    private var unavailableReason: String? {
        if settings.trimmedName.isEmpty { return "Name the document first." }
        if !settings.valid { return "Enter valid artboard dimensions." }
        return nil
    }

    public var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(Theme.line).frame(height: 1)
            HStack(spacing: 0) {
                sidebar.frame(width: Self.sidebarWidth).frame(maxHeight: .infinity)
                Rectangle().fill(Theme.line).frame(width: 1)
                gallery.frame(maxWidth: .infinity, maxHeight: .infinity)
                Rectangle().fill(Theme.line).frame(width: 1)
                details.frame(width: Self.detailsWidth)
            }
            .frame(maxHeight: .infinity)
            Rectangle().fill(Theme.line).frame(height: 1)
            footer
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .background(Theme.surface)
        .ignoresSafeArea()
        .alert("Unable to create document",
               isPresented: Binding(get: { creationError != nil }, set: { if !$0 { creationError = nil } })) {
            Button("OK") { creationError = nil }
        } message: { Text(creationError ?? "") }
        .onAppear {
            if !appliedStartingTemplate {
                appliedStartingTemplate = true
                if let t = startingTemplate {
                    apply(t, saved: startingTemplateIsSaved)
                } else if let raw = defaults.string(forKey: Self.unitKey),
                          let remembered = MeasurementUnit(rawValue: raw) {
                    settings.units = remembered
                }
            }
        }
        .onChange(of: storedCategory) { _, next in
            defaults.set(next, forKey: Self.categoryKey)
        }
        .onChange(of: settings.units) { _, next in
            defaults.set(next.rawValue, forKey: Self.unitKey)
        }
    }

    // MARK: Header and footer

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("New Document").font(Theme.textTitle).foregroundStyle(Theme.fg)
                .accessibilityAddTraits(.isHeader)
            Text("Start from a template, or set your own size on the right.")
                .font(Theme.textLabel).foregroundStyle(Theme.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Theme.space5)
        .padding(.vertical, Theme.space4)
    }

    private var footer: some View {
        let summary = NewDocumentSummary(current)
        return HStack(spacing: Theme.space2) {
            Image(systemName: "info.circle").foregroundStyle(Theme.muted)
            Text(verbatim: summary.text)
                .font(Theme.textLabel).foregroundStyle(Theme.muted).monospacedDigit()
                .lineLimit(1).truncationMode(.middle)
                .accessibilityLabel(summary.spoken)
            Spacer()
            Button("Cancel", action: onCancel)
                .buttonStyle(VectaButtonStyle(.secondary))
                .keyboardShortcut(.cancelAction)
            Button("Create", action: create)
                .buttonStyle(VectaButtonStyle(.primary))
                .keyboardShortcut(.defaultAction)
                .unavailable(because: unavailableReason)
        }
        .padding(.horizontal, Theme.space5)
        .padding(.vertical, Theme.space3)
    }

    // MARK: Sidebar

    private var sidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(TemplateCategory.allCases) { c in
                    CategoryRow(category: c, count: c == .saved ? templates.saved.count : nil, isSelected: c == category) {
                        storedCategory = c.rawValue
                    }
                    if c == .saved {
                        Rectangle().fill(Theme.line).frame(height: 1)
                            .padding(.vertical, Theme.space2).padding(.horizontal, Theme.space2)
                    }
                }
            }
            .padding(Theme.space2)
        }
        .background(Theme.bg)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Template categories")
    }

    // MARK: Gallery

    private var gallery: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.space2) {
                Text(category.title).font(Theme.textHeading).foregroundStyle(Theme.fg)
                    .accessibilityAddTraits(.isHeader)
                if !items.isEmpty {
                    Text(category == .saved ? "\(items.count) saved" : "\(items.count) templates")
                        .font(Theme.textLabel).foregroundStyle(Theme.muted)
                }
                Spacer()
            }
            .padding(.horizontal, Theme.space4)
            .padding(.top, Theme.space4)
            .padding(.bottom, Theme.space3)
            if items.isEmpty {
                savedEmptyState
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 120, maximum: 168), spacing: Theme.space2)],
                              alignment: .leading, spacing: Theme.space2) {
                        ForEach(items) { t in tile(t) }
                    }
                    .padding(.horizontal, Theme.space3)
                    .padding(.bottom, Theme.space3)
                }
            }
        }
        .background(Theme.surface)
    }

    private func tile(_ t: DocumentTemplate) -> some View {
        let saved = category == .saved
        return TemplateTile(
            template: t, isSaved: saved, isSelected: matches(t, saved: saved),
            select: { apply(t, saved: saved) },
            create: { apply(t, saved: saved); create() },
            rename: { renameText = t.name; renamingID = t.id },
            delete: { templates.remove(t.id) }
        )
        .vectaPopover(isPresented: Binding(get: { renamingID == t.id }, set: { if !$0 { renamingID = nil } }), edge: .bottom) {
            NamePrompt(title: "Rename Template", fieldLabel: "Template name", text: $renameText, actionTitle: "Rename",
                       note: nil, onCancel: { renamingID = nil }) {
                templates.rename(t.id, to: renameText)
                renamingID = nil
            }
        }
    }

    private var savedEmptyState: some View {
        VStack(spacing: Theme.space3) {
            Image(systemName: "bookmark").font(.system(size: 28, weight: .light)).foregroundStyle(Theme.muted)
            Text("No saved templates yet").font(Theme.textHeading).foregroundStyle(Theme.fg)
            Text("Set up a document on the right, then choose Save as Template to keep it here for next time.")
                .font(Theme.textBody).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
                .frame(maxWidth: 260)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(Theme.space4)
    }

    // MARK: Details

    private var details: some View {
        let lengthUnit = FieldUnit.length(settings.units)
        let precision = settings.units.fieldPrecision
        let lengthPerPoint = settings.units == .pixels ? 1.0 : lengthUnit.step / 10
        return VStack(alignment: .leading, spacing: Theme.space1) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Document").font(Theme.textLabel).foregroundStyle(Theme.muted)
                Text(currentTemplateName ?? "Custom").font(Theme.textHeading).foregroundStyle(Theme.fg)
                    .lineLimit(1).truncationMode(.tail)
            }
            .padding(.bottom, Theme.space1)

            row("Name") {
                TextField("Name", text: $settings.name)
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                    .frame(width: Self.controlWidth)
            }
            scrubRow("Width", value: settings.width, range: 0.1...1_000_000, unit: lengthUnit,
                     precision: precision, perPoint: lengthPerPoint, apply: { settings.width = $0 }) {
                NumberField(title: "Width", value: settings.width, range: 0.1...1_000_000, unit: lengthUnit,
                            precision: precision, width: Self.controlWidth, height: Self.fieldHeight,
                            alignment: .leading) { settings.width = $0 }
            }
            scrubRow("Height", value: settings.height, range: 0.1...1_000_000, unit: lengthUnit,
                     precision: precision, perPoint: lengthPerPoint, apply: { settings.height = $0 }) {
                NumberField(title: "Height", value: settings.height, range: 0.1...1_000_000, unit: lengthUnit,
                            precision: precision, width: Self.controlWidth, height: Self.fieldHeight,
                            alignment: .leading) { settings.height = $0 }
            }
            row("Units") {
                Picker("Units", selection: $settings.units) {
                    ForEach(MeasurementUnit.documentOrder, id: \.self) { Text($0.displayName).tag($0) }
                }
                .labelsHidden().pickerStyle(.menu).buttonSizing(.flexible).frame(width: Self.controlWidth)
            }
            row("Orientation") {
                HStack(spacing: Theme.space1) {
                    orientationButton(portrait: true)
                    orientationButton(portrait: false)
                }
            }

            Rectangle().fill(Theme.line).frame(height: 1).padding(.vertical, Theme.space1)

            scrubRow("Artboards", value: Double(settings.count), range: 1...100, unit: .number,
                     precision: 0, perPoint: 0.2, apply: { settings.count = Int($0.rounded()) }) {
                HStack(spacing: Theme.space1) {
                    NumberField(title: "Artboards", value: Double(settings.count), range: 1...100, precision: 0,
                                width: Self.controlWidth - Self.sideMenuWidth - Theme.space1,
                                height: Self.fieldHeight, alignment: .leading, showsEmptyUnitIcon: false) {
                        settings.count = Int($0.rounded())
                    }
                    Picker("Layout", selection: $settings.layout) {
                        ForEach(NewDocumentSettings.BoardLayout.allCases) { Text($0.label).tag($0) }
                    }
                    .labelsHidden().pickerStyle(.menu).buttonSizing(.flexible).frame(width: Self.sideMenuWidth)
                    .unavailable(because: settings.count == 1 ? "Add another artboard to choose a layout." : nil)
                    .help(settings.count == 1 ? "Add another artboard to choose a layout." : "Artboard arrangement")
                }
            }
            scrubRow("Spacing", value: settings.spacing, range: 0...100_000, unit: lengthUnit,
                     precision: precision, perPoint: lengthPerPoint, apply: { settings.spacing = $0 }) {
                NumberField(title: "Spacing", value: settings.spacing, range: 0...100_000, unit: lengthUnit,
                            precision: precision, width: Self.controlWidth, height: Self.fieldHeight,
                            alignment: .leading) { settings.spacing = $0 }
            }
            .disabled(settings.count == 1)
            .help(settings.count == 1 ? "Add another artboard to set spacing." : "Gap between artboards")

            Rectangle().fill(Theme.line).frame(height: 1).padding(.vertical, Theme.space1)

            row("Color mode") {
                Picker("Color mode", selection: $settings.colorSettings.mode) {
                    Text("RGB").tag(DocumentColorMode.rgb)
                    Text("CMYK").tag(DocumentColorMode.cmyk)
                }
                .labelsHidden().pickerStyle(.menu).buttonSizing(.flexible).frame(width: Self.controlWidth)
            }
            row("RGB profile") {
                ColorProfilePicker(model: .rgb, profile: $settings.colorSettings.rgbProfile,
                                   labeled: false, width: Self.controlWidth)
            }
            row("CMYK profile") {
                ColorProfilePicker(model: .cmyk, profile: $settings.colorSettings.cmykProfile,
                                   labeled: false, width: Self.controlWidth)
            }

            Spacer(minLength: Theme.space2)

            Button {
                templateName = suggestedTemplateName
                savingTemplate = true
            } label: {
                Label("Save as Template…", systemImage: "bookmark").frame(maxWidth: .infinity)
            }
            .buttonStyle(VectaButtonStyle(.secondary))
            .help("Keep these settings as a template in Saved")
            .vectaPopover(isPresented: $savingTemplate, edge: .top) {
                NamePrompt(title: "Save as Template", fieldLabel: "Template name", text: $templateName, actionTitle: "Save",
                           note: "Saves the size, units, artboards, color mode and profiles.",
                           onCancel: { savingTemplate = false }) {
                    saveTemplate()
                }
            }
        }
        .padding(Theme.space4)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.bg)
    }

    /// A settings row: a fixed label column, then the control filling the rest.
    private func row<Content: View>(_ label: String, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: Theme.space2) {
            Text(label).font(Theme.textLabel).foregroundStyle(Theme.muted)
                .frame(width: Self.labelWidth, alignment: .leading)
            content().frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: Theme.hitMin)
    }

    /// A row whose label scrubs its numeric value (drag left/right).
    private func scrubRow<Content: View>(_ label: String, value: Double, range: ClosedRange<Double>, unit: FieldUnit,
                                         precision: Int, perPoint: Double, apply: @escaping (Double) -> Void,
                                         @ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: Theme.space2) {
            ScrubLabel(title: label, value: value, range: range, unit: unit,
                       perPoint: perPoint, precision: precision, apply: apply)
                .frame(width: Self.labelWidth, alignment: .leading)
            content().frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: Theme.hitMin)
    }

    private func orientationButton(portrait: Bool) -> some View {
        let square = abs(settings.width - settings.height) < 0.001
        let on = !square && (portrait ? settings.height > settings.width : settings.width > settings.height)
        return Button {
            if !on, !square { settings.orientation = portrait ? .portrait : .landscape }
        } label: {
            Image(systemName: portrait ? "rectangle.portrait" : "rectangle")
        }
        .buttonStyle(VectaIconButtonStyle(isSelected: on))
        .disabled(square)
        .help(square ? "Square artboards have equal sides." : (portrait ? "Portrait" : "Landscape"))
        .accessibilityLabel(portrait ? "Portrait" : "Landscape")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    // MARK: Templates

    private func matches(_ t: DocumentTemplate, saved: Bool) -> Bool {
        NewDocumentSummary.matches(current, t, everySetting: saved)
    }

    private func apply(_ t: DocumentTemplate, saved: Bool) {
        settings.apply(t, saved: saved)
    }

    private var suggestedTemplateName: String {
        if let n = currentTemplateName, category != .saved { return n }
        let name = settings.trimmedName
        return name.hasPrefix("Untitled") || name.isEmpty ? current.sizeSummary : name
    }

    private func saveTemplate() {
        var t = current
        t.name = templateName
        templates.add(t)
        savingTemplate = false
        storedCategory = TemplateCategory.saved.rawValue
    }

    private func create() {
        guard settings.valid else { return }
        guard let document = settings.document() else {
            creationError = "The selected profiles could not initialize document color."
            return
        }
        onCreate(document, settings.trimmedName)
    }
}

// MARK: - Pieces

private struct CategoryRow: View {
    let category: TemplateCategory
    let count: Int?
    let isSelected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: Theme.space2) {
                Image(systemName: category.symbol)
                    .frame(width: 18)
                    .foregroundStyle(isSelected ? Theme.accent : Theme.muted)
                Text(category.title).font(Theme.textBody).foregroundStyle(Theme.fg).lineLimit(1)
                Spacer(minLength: 0)
                if let count, count > 0 {
                    Text("\(count)").font(Theme.textLabel).foregroundStyle(Theme.muted).monospacedDigit()
                }
            }
            .padding(.horizontal, Theme.space2)
            .frame(height: Theme.rowHeight)
            .background(RoundedRectangle(cornerRadius: Theme.radius)
                .fill(isSelected ? Theme.selectedTint : (hovering ? Theme.hoverTint : .clear)))
            .contentShape(RoundedRectangle(cornerRadius: Theme.radius))
        }
        .buttonStyle(TileButtonStyle())
        .onHover { hovering = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct TemplateTile: View {
    let template: DocumentTemplate
    let isSaved: Bool
    let isSelected: Bool
    let select: () -> Void
    let create: () -> Void
    let rename: () -> Void
    let delete: () -> Void
    @State private var hovering = false

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Button(action: select) {
                VStack(alignment: .leading, spacing: Theme.space2) {
                    ZStack {
                        RoundedRectangle(cornerRadius: Theme.radiusSmall).fill(Theme.stage)
                        PageGlyph(width: template.width, height: template.height,
                                  artboardCount: isSaved ? template.artboardCount : 1)
                    }
                    .frame(height: 76)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(template.name).font(Theme.textBody).foregroundStyle(Theme.fg)
                            .lineLimit(1).truncationMode(.tail)
                        Text(template.sizeSummary).font(Theme.textLabel).foregroundStyle(Theme.muted)
                            .monospacedDigit().lineLimit(1)
                        Text(template.secondaryDetail(isSaved: isSaved)).font(Theme.textLabel).foregroundStyle(Theme.muted)
                            .monospacedDigit().lineLimit(1)
                    }
                }
                .padding(Theme.space2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: Theme.radius)
                    .fill(isSelected ? Theme.selectedTint : (hovering ? Theme.hoverTint : .clear)))
                .overlay(RoundedRectangle(cornerRadius: Theme.radius)
                    .strokeBorder(isSelected ? Theme.accent : .clear, lineWidth: 1.5))
                .contentShape(RoundedRectangle(cornerRadius: Theme.radius))
            }
            .buttonStyle(TileButtonStyle())
            .simultaneousGesture(TapGesture(count: 2).onEnded { create() })
            .help("\(template.detail) — double-click to create")
            .accessibilityLabel("\(template.name), \(template.detail)")
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityAction(named: "Create document") { create() }

            if isSaved {
                Menu {
                    Button("Create Document", action: create)
                    Button("Rename…", action: rename)
                    Divider()
                    Button("Delete Template", role: .destructive, action: delete)
                } label: {
                    Image(systemName: "ellipsis")
                }
                .menuStyle(.button)
                .buttonStyle(VectaIconButtonStyle(size: 22))
                .menuIndicator(.hidden)
                .fixedSize()
                .background(Circle().fill(Theme.surface).opacity(0.9))
                .padding(Theme.space2 + 2)
                .opacity(hovering || isSelected ? 1 : 0)
                .allowsHitTesting(hovering || isSelected)
                .help("Template actions")
                .accessibilityLabel("Actions for \(template.name)")
            }
        }
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Create Document", action: create)
            if isSaved {
                Button("Rename…", action: rename)
                Divider()
                Button("Delete Template", role: .destructive, action: delete)
            }
        }
    }
}

/// The artboard's proportions, with a subtle stack cue when a saved template has multiple artboards.
private struct PageGlyph: View {
    let width: Double
    let height: Double
    var artboardCount: Int = 1

    var body: some View {
        let box = CGSize(width: 72, height: 56)
        let aspect = max(width, 0.1) / max(height, 0.1)
        let w = aspect >= box.width / box.height ? box.width : box.height * aspect
        let h = w / aspect
        let pw = max(w, 4), ph = max(h, 4)
        ZStack {
            if artboardCount > 1 {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Theme.surface.opacity(0.85))
                    .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(Theme.lineStrong, lineWidth: 1))
                    .frame(width: pw, height: ph)
                    .offset(x: 4, y: -3)
            }
            RoundedRectangle(cornerRadius: 2)
                .fill(Theme.surface)
                .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(Theme.lineStrong, lineWidth: 1))
                .frame(width: pw, height: ph)
                .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
        }
        .accessibilityHidden(true)
    }
}
