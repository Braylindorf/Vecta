import SwiftUI
import VectaCore

extension EditorSession {
    @discardableResult
    func convertPanelProfile(_ profile: ColorProfile, model: ProfileColorModel, intent: RenderingIntent,
                             blackPointCompensation: Bool, preserving: InkPreservation) -> Bool {
        let settings = document.colorSettings
        guard profile != (model == .cmyk ? settings.cmykProfile : settings.rgbProfile) else { return false }
        return perform("Convert to Profile") { document, _ in
            do {
                document = try model == .cmyk
                    ? document.convertedToCMYKProfile(profile, intent: intent,
                                                      blackPointCompensation: blackPointCompensation, preserving: preserving)
                    : document.convertedToRGBProfile(profile, intent: intent, blackPointCompensation: blackPointCompensation)
                return true
            } catch {
                showMessage(error.localizedDescription)
                return false
            }
        }
    }
}

struct DocumentColorSetup: View {
    enum Action: String, CaseIterable {
        case mode = "Convert Color Mode", assign = "Assign Profile", convert = "Convert to Profile"
    }

    @Environment(EditorSession.self) private var session
    @State private var action = Action.mode
    @State private var model: ProfileColorModel?
    @State private var destination: ColorProfile?
    @State private var intent: RenderingIntent?
    @State private var blackPointCompensation: Bool?
    @State private var keepBlack = true
    @State private var keepPrimaries = false

    var body: some View {
        let _ = session.commitRevision
        let settings = session.document.colorSettings
        let mode: DocumentColorMode = settings.mode == .rgb ? .cmyk : .rgb
        let space = model ?? (settings.mode == .cmyk ? .cmyk : .rgb)
        let current = space == .cmyk ? settings.cmykProfile : settings.rgbProfile
        PanelSection("Document Color") {
            LabeledContent("Mode", value: settings.mode.rawValue.uppercased())
            LabeledContent("RGB Profile", value: settings.rgbProfile.name)
            LabeledContent("CMYK Profile", value: settings.cmykProfile.name)
            if let conversions = ConversionStatus.line(for: settings) { statusRow(conversions) }
            if let canvas = ColorStatusText.canvas(session.shell.canvasColor.display) { statusRow(canvas) }
            Picker("Action", selection: $action) {
                ForEach(Action.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            if action == .mode {
                Text(mode == .cmyk ? "Separate RGB colors into process inks using the document’s CMYK profile."
                     : "Use the RGB previews as color values. Process and spot ink values are removed.")
                    .font(Theme.textCaption).foregroundStyle(Theme.muted)
                Button("Convert to \(mode.rawValue.uppercased())") {
                    finishEditing()
                    session.convertColorMode(to: mode)
                }
                    .buttonStyle(VectaButtonStyle())
            } else {
                Picker("Profile Model", selection: Binding(get: { space }, set: { model = $0; destination = nil })) {
                    Text("RGB").tag(ProfileColorModel.rgb)
                    Text("CMYK").tag(ProfileColorModel.cmyk)
                }
                ColorProfilePicker(model: space, profile: Binding(get: { destination ?? current }, set: { destination = $0 }))
                    .id(space)
                if action == .convert {
                    EnumPicker(title: "Rendering Intent", values: RenderingIntent.allCases,
                               value: Binding(get: { intent ?? settings.intent }, set: { intent = $0 }))
                    Toggle("Black Point Compensation", isOn: Binding(get: { blackPointCompensation ?? settings.blackPointCompensation },
                                                                      set: { blackPointCompensation = $0 }))
                    if space == .cmyk {
                        Toggle("Preserve K-only Colors", isOn: $keepBlack)
                        Toggle("Preserve Pure Primaries", isOn: $keepPrimaries)
                    }
                }
                Text(action == .assign
                     ? "Keep the color numbers. The new profile changes how those numbers look."
                     : "Change color numbers to preserve their appearance as closely as the new profile allows.")
                    .font(Theme.textCaption).foregroundStyle(Theme.muted)
                Button(action.rawValue) {
                    guard let destination else { return }
                    finishEditing()
                    if action == .assign {
                        var assigned = settings
                        if space == .cmyk { assigned.cmykProfile = destination }
                        else { assigned.rgbProfile = destination }
                        if session.assignColorSettings(assigned) { self.destination = nil }
                    } else {
                        var preservation: InkPreservation = []
                        if keepBlack { preservation.insert(.blackOnly) }
                        if keepPrimaries { preservation.insert(.purePrimaries) }
                        if session.convertPanelProfile(destination, model: space, intent: intent ?? settings.intent,
                                                       blackPointCompensation: blackPointCompensation ?? settings.blackPointCompensation,
                                                       preserving: preservation) {
                            self.destination = nil
                        }
                    }
                }
                .buttonStyle(VectaButtonStyle())
                .disabled(destination == nil || destination == current)
            }
        }
    }

    private func statusRow(_ line: ColorStatusLine) -> some View {
        LabeledContent(line.label, value: line.value)
            .help(line.help)
            .accessibilityHint(line.help)
    }

    private func finishEditing() {
        session.endPendingToolEdits()
        session.activeTextEditor?.commitEditing()
    }
}

/// The conversion status line for the last colour settings shown, so a body evaluation with unchanged settings
/// builds no colour engine.
enum ConversionStatus {
    private static var last: (settings: ColorSettings, line: ColorStatusLine?)?
    /// Engines built for the status line, for tests.
    private(set) static var engineBuilds = 0

    static func line(for settings: ColorSettings) -> ColorStatusLine? {
        if let last, last.settings == settings { return last.line }
        engineBuilds += 1
        let line = (try? ColorEngine(settings: settings)).map { ColorStatusText.conversions($0.statusRoutes) }
        last = (settings, line)
        return line
    }
}
