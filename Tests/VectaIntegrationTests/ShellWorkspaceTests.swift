import Foundation
import Testing
import VectaCore
import VectaTools
@testable import VectaUI

@MainActor @Suite struct ShellWorkspaceTests {
    @Test func defaultDockFollowsPanelIDDefaults() {
        let d = ShellTestSupport.defaults()
        let layout = WorkspaceLayout(defaults: d)
        #expect(layout.groups.map(\.panels) == PanelID.defaultDock)
        #expect(layout.groups.allSatisfy { $0.selected == $0.panels[0] && !$0.collapsed })
        #expect(Set(layout.groups.flatMap(\.panels)) == Set(PanelID.allCases))
    }

    @Test func dockLayoutPersistsAcrossLaunches() {
        let d = ShellTestSupport.defaults()
        let layout = WorkspaceLayout(defaults: d)
        let group = layout.groups[1]
        layout.select(.swatches, in: group.id)
        layout.toggle(.history)
        layout.toggle(.history)
        layout.toggleCollapsed(layout.groups[0].id)
        layout.setDockWidth(400)
        layout.setWeights(layout.groups[0].id, 0.5, layout.groups[1].id, 1.5)

        let reloaded = WorkspaceLayout(defaults: d)
        #expect(reloaded.groups == layout.groups)
        #expect(reloaded.groups[1].selected == .swatches)
        #expect(reloaded.groups[0].collapsed)
        #expect(reloaded.groups[2].selected == .history)
        #expect(reloaded.dockWidth == 400)
        #expect(!reloaded.isVisible(.history))
        reloaded.reset()
        #expect(WorkspaceLayout(defaults: d).groups == WorkspaceLayout.defaultGroups)
    }

    @Test func windowMenuToggleBringsForwardThenHides() {
        let d = ShellTestSupport.defaults()
        let layout = WorkspaceLayout(defaults: d)
        // Gradient sits behind Color in its group: the first toggle brings it forward.
        layout.toggle(.gradient)
        #expect(layout.isVisible(.gradient) && layout.isFront(.gradient))
        layout.toggle(.gradient)
        #expect(!layout.isVisible(.gradient))
        layout.toggle(.gradient)
        #expect(layout.isVisible(.gradient) && layout.isFront(.gradient))
    }

    @Test func savedLayoutsGainNewPanelsAndDropDuplicates() {
        let stored = [
            DockGroup(id: "properties", panels: [.properties, .layers, .properties], selected: .character, collapsed: false, weight: 0),
        ]
        let groups = WorkspaceLayout.reconcile(stored)
        #expect(groups[0].panels.filter { $0 == .properties }.count == 1)
        #expect(groups[0].selected == .properties)
        #expect(groups[0].weight >= 0.25)
        #expect(Set(groups.flatMap(\.panels)) == Set(PanelID.allCases))
    }

    @Test func dockWidthIsClamped() {
        let d = ShellTestSupport.defaults()
        let layout = WorkspaceLayout(defaults: d)
        layout.setDockWidth(10)
        #expect(layout.dockWidth == WorkspaceLayout.minDockWidth)
        layout.setDockWidth(10_000)
        #expect(layout.dockWidth == WorkspaceLayout.maxDockWidth)
    }

    @Test func zoomFieldParsesPercentages() {
        #expect(ZoomFormat.parse("150") == 1.5)
        #expect(ZoomFormat.parse(" 75 % ") == 0.75)
        #expect(ZoomFormat.parse("abc") == nil)
        #expect(ZoomFormat.parse("-5") == nil)
        #expect(ZoomFormat.parse("999999") == Viewport.maxZoom)
        #expect(ZoomFormat.percent(1) == "100%")
        #expect(ZoomFormat.percent(0.0833) == "8.3%")
    }

    @Test func rulerMarksAreLabelledInDocumentUnitsFromTheOrigin() {
        let marks = RulerScale.marks(from: 0, to: 288, pixelsPerPoint: 1, unit: .inches, origin: 72)
        let labelled = marks.filter { $0.label != nil }
        #expect(labelled.contains { $0.position == 72 && $0.label == "0" })
        #expect(labelled.contains { $0.position == 144 && $0.label == "1" })
        #expect(labelled.contains { $0.position == 0 && $0.label == "-1" })
        // Labels stay at least the minimum spacing apart on screen.
        let positions = labelled.map(\.position).sorted()
        for (a, b) in zip(positions, positions.dropFirst()) { #expect(b - a >= 56) }
        // Zoomed far in, steps become fractions.
        let fine = RulerScale.marks(from: 0, to: 10, pixelsPerPoint: 100, unit: .points, origin: 0)
        #expect(fine.contains { $0.label == "0.5" || $0.label == "1" })
    }

    @Test func toolHintsAndShortcutLabelsCoverEveryTool() {
        for tool in ToolID.allCases { #expect(!ToolHints.hint(for: tool).isEmpty) }
        #expect(ToolIDList.withShortcuts.contains { $0.0 == "Selection" && $0.2 == "V" })
        #expect(ToolIDList.withShortcuts.contains { $0.0 == "Artboard" && $0.2 == "⇧O" })
    }
}
