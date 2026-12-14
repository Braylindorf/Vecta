// Tool options (keyboard increment, constrain angle, snapping, shape and brush settings) are app-wide
// preferences, as in Illustrator: a change in one window applies to every open document and to the next one,
// and survives relaunching. Scale Strokes is the exception: it is saved with each document.
//
// The app keeps them in `UserDefaults` under `vecta.toolOptions.v1`; tests and the scripted walkthrough swap in a
// memory store so the user's preferences are never touched.
import Foundation
import VectaTools

@MainActor
final class ToolPreferences {
    static var shared = ToolPreferences(defaults: ShellDefaults.store)
    static let key = "vecta.toolOptions.v1"

    private let defaults: any ShellSettingsStore
    private let app: AppModel
    /// True when this instance writes the user's real preferences.
    var usesUserDefaults: Bool { defaults is UserDefaults }
    /// The saved options, or nil when the user never changed any.
    private(set) var saved: ToolOptions?
    private var adopted: Set<UUID> = []

    init(defaults: any ShellSettingsStore, app: AppModel = .shared) {
        self.defaults = defaults
        self.app = app
        if let data = defaults.data(forKey: Self.key) { saved = try? JSONDecoder().decode(ToolOptions.self, from: data) }
    }

    /// Gives a newly shown document the saved options, then follows its changes. Safe to call more than once.
    func adopt(_ session: EditorSession) {
        guard adopted.insert(session.id).inserted else { return }
        if let saved { apply(saved, to: session) }
        follow(session)
    }

    /// `options` with the document's own Scale Strokes setting.
    private func apply(_ options: ToolOptions, to session: EditorSession) {
        var merged = options
        merged.scaleStrokes = session.options.scaleStrokes
        if session.options != merged { session.options = merged }
    }

    private func follow(_ session: EditorSession) {
        withObservationTracking {
            _ = session.options
        } onChange: { [weak self, weak session] in
            Task { @MainActor [weak self, weak session] in
                guard let self, let session else { return }
                record(session.options)
                follow(session)
            }
        }
    }

    /// Saves `options` (without the per-document Scale Strokes) and applies them to every open document.
    func record(_ options: ToolOptions) {
        var normalized = options
        normalized.scaleStrokes = false
        guard normalized != saved else { return }
        saved = normalized
        if let data = try? JSONEncoder().encode(normalized) { defaults.set(data, forKey: Self.key) }
        for session in app.sessions where adopted.contains(session.id) { apply(normalized, to: session) }
    }
}
