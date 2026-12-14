// App-wide shell state that is not a document: where File ▸ New's sheet shows, the palette's last tool per
// slot, and the Performance HUD switch.
import AppKit
import Observation
import VectaTools

/// Where shell preferences are kept: `UserDefaults` in the app, memory in tests and scripted runs (so they never
/// write the user's preferences).
public protocol ShellSettingsStore: AnyObject {
    func data(forKey key: String) -> Data?
    func string(forKey key: String) -> String?
    func stringArray(forKey key: String) -> [String]?
    func bool(forKey key: String) -> Bool
    func set(_ value: Any?, forKey key: String)
}

extension UserDefaults: ShellSettingsStore {}

/// Where the app keeps shell preferences: `UserDefaults`, except in the scripted walkthrough (`VECTA_SELFTEST`),
/// which must never change the user's settings and so keeps everything in memory from the first read.
@MainActor
enum ShellDefaults {
    static let isTestRun: Bool = {
        let env = ProcessInfo.processInfo.environment
        let name = ProcessInfo.processInfo.processName
        return env["VECTA_SELFTEST"] != nil || env["XCTestConfigurationFilePath"] != nil
            || name.contains("xctest") || name.contains("swiftpm-testing-helper")
    }()

    static var store: any ShellSettingsStore = isTestRun ? MemorySettingsStore() : UserDefaults.standard
}

/// A settings store that lives only as long as the object.
public final class MemorySettingsStore: ShellSettingsStore {
    private var values: [String: Any] = [:]
    public init() {}
    public func data(forKey key: String) -> Data? { values[key] as? Data }
    public func string(forKey key: String) -> String? { values[key] as? String }
    public func stringArray(forKey key: String) -> [String]? { values[key] as? [String] }
    public func bool(forKey key: String) -> Bool { values[key] as? Bool ?? false }
    public func set(_ value: Any?, forKey key: String) { values[key] = value }
}

@MainActor
@Observable
public final class ShellModel {
    public static let shared = ShellModel()

    /// Where the New Document sheet is showing: the Start window, or a document window.
    public enum NewDocumentHost: Equatable, Sendable { case start, session(UUID) }
    public var newDocumentHost: NewDocumentHost?

    /// The tool each palette slot shows when it isn't active (the slot's last-used tool), by slot index.
    public var lastToolInSlot: [Int: ToolID] = [:]

    /// View ▸ Performance HUD (persisted; off by default).
    public var showsPerformanceHUD: Bool {
        didSet { if persists { defaults.set(showsPerformanceHUD, forKey: Self.hudKey) } }
    }
    /// False for scripted runs (the debug self-test), which must not change the user's settings.
    @ObservationIgnored var persists = true

    @ObservationIgnored private let defaults: any ShellSettingsStore
    static let hudKey = "vecta.showPerformanceHUD"

    init(defaults: any ShellSettingsStore = ShellDefaults.store) {
        self.defaults = defaults
        showsPerformanceHUD = defaults.bool(forKey: Self.hudKey)
    }

    /// File ▸ New: the sheet shows on the frontmost document window, or the Start window when none is open.
    public func presentNewDocument(app: AppModel = .shared) {
        if let s = app.activeSession, app.sessions.contains(where: { $0 === s }) {
            newDocumentHost = .session(s.id)
        } else {
            app.openStartWindow?()
            newDocumentHost = .start
        }
    }

    /// Records a palette choice so the slot keeps showing it.
    public func noteToolChosen(_ tool: ToolID) {
        guard let slot = ToolID.paletteGroups.firstIndex(where: { $0.contains(tool) }) else { return }
        if lastToolInSlot[slot] != tool { lastToolInSlot[slot] = tool }
    }
}
