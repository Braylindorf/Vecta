// The right-hand panel dock's layout, shared by every window and persisted in UserDefaults.
import Foundation
import Observation

/// One tab group in the dock: its panels in tab order, the visible tab, whether it's collapsed and its share of
/// the dock's height.
public struct DockGroup: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var panels: [PanelID]
    public var selected: PanelID
    public var collapsed: Bool
    /// Share of the dock's spare height while expanded.
    public var weight: Double
}

@Observable
@MainActor
public final class WorkspaceLayout {
    public static let shared = WorkspaceLayout()

    public var groups: [DockGroup] { didSet { save() } }
    public var hiddenPanels: Set<PanelID> { didSet { save() } }
    public var dockWidth: Double { didSet { save() } }

    public static let minDockWidth = 240.0
    public static let maxDockWidth = 520.0
    static let key = "vecta.workspaceLayout.v1"

    /// The default arrangement, from `PanelID.defaultDock`. A group's id is its first default panel's raw value.
    public static var defaultGroups: [DockGroup] {
        PanelID.defaultDock.enumerated().compactMap { i, panels in
            guard let first = panels.first else { return nil }
            return DockGroup(id: first.rawValue, panels: panels, selected: first, collapsed: false,
                             weight: i == PanelID.defaultDock.count - 1 ? 1.2 : 1)
        }
    }

    struct Stored: Codable {
        var groups: [DockGroup]
        var hidden: [PanelID]
        var width: Double
    }

    @ObservationIgnored private let defaults: any ShellSettingsStore

    init(defaults: any ShellSettingsStore = ShellDefaults.store) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.key), let s = try? JSONDecoder().decode(Stored.self, from: data) {
            groups = Self.reconcile(s.groups)
            hiddenPanels = Set(s.hidden)
            dockWidth = min(max(s.width, Self.minDockWidth), Self.maxDockWidth)
        } else {
            groups = Self.defaultGroups
            hiddenPanels = []
            dockWidth = Double(Theme.panelWidth)
        }
    }

    /// Keeps a saved layout valid as panels are added: drops duplicates, and puts panels the saved layout doesn't
    /// mention into the group they belong to by default.
    static func reconcile(_ stored: [DockGroup]) -> [DockGroup] {
        var seen = Set<PanelID>()
        var result: [DockGroup] = []
        for var g in stored {
            g.panels = g.panels.filter { seen.insert($0).inserted }
            guard !g.panels.isEmpty else { continue }
            if !g.panels.contains(g.selected) { g.selected = g.panels[0] }
            g.weight = max(g.weight, 0.25)
            result.append(g)
        }
        guard !result.isEmpty else { return defaultGroups }
        for panel in PanelID.allCases where !seen.contains(panel) {
            if let home = defaultGroups.first(where: { $0.panels.contains(panel) }),
               let i = result.firstIndex(where: { $0.id == home.id }) {
                result[i].panels.append(panel)
            } else {
                result[result.count - 1].panels.append(panel)
            }
        }
        return result
    }

    private func save() {
        let s = Stored(groups: groups, hidden: hiddenPanels.sorted { $0.rawValue < $1.rawValue }, width: dockWidth)
        if let data = try? JSONEncoder().encode(s) { defaults.set(data, forKey: Self.key) }
    }

    public func isVisible(_ p: PanelID) -> Bool { !hiddenPanels.contains(p) }

    /// Window ▸ <panel>: shows (and brings forward) a hidden panel, or hides a visible one.
    public func toggle(_ p: PanelID) {
        if isVisible(p), isFront(p) { hiddenPanels.insert(p) } else { show(p) }
    }

    /// Whether the panel is the selected, expanded tab of its group.
    public func isFront(_ p: PanelID) -> Bool {
        groups.contains { $0.selected == p && !$0.collapsed && $0.panels.contains(p) }
    }

    public func show(_ p: PanelID) {
        hiddenPanels.remove(p)
        guard let i = groups.firstIndex(where: { $0.panels.contains(p) }) else { return }
        groups[i].selected = p
        groups[i].collapsed = false
    }

    /// A tab click: selects the panel, or collapses the group when it's already selected.
    public func select(_ p: PanelID, in groupID: String) {
        guard let i = groups.firstIndex(where: { $0.id == groupID }) else { return }
        if groups[i].selected == p { groups[i].collapsed.toggle() } else {
            groups[i].selected = p
            groups[i].collapsed = false
        }
    }

    public func toggleCollapsed(_ groupID: String) {
        guard let i = groups.firstIndex(where: { $0.id == groupID }) else { return }
        groups[i].collapsed.toggle()
    }

    /// Trades height between two expanded groups (the split between them was dragged).
    public func setWeights(_ upper: String, _ a: Double, _ lower: String, _ b: Double) {
        guard let u = groups.firstIndex(where: { $0.id == upper }), let l = groups.firstIndex(where: { $0.id == lower }) else { return }
        groups[u].weight = a
        groups[l].weight = b
    }

    public func setDockWidth(_ width: Double) {
        dockWidth = min(max(width, Self.minDockWidth), Self.maxDockWidth)
    }

    public func reset() {
        groups = Self.defaultGroups
        hiddenPanels = []
        dockWidth = Double(Theme.panelWidth)
    }

    /// Visible panels of a group, in tab order.
    public func visiblePanels(_ g: DockGroup) -> [PanelID] { g.panels.filter(isVisible) }
}
