// The right-hand dock: tab groups of panels (bodies from `PanelRegistry.view(for:)`), collapsible, with a
// draggable width and draggable splits between expanded groups. The layout persists (`WorkspaceLayout`).
import SwiftUI

struct PanelDock: View {
    private let layout = WorkspaceLayout.shared
    static let headerHeight: CGFloat = Theme.rowHeight

    var body: some View {
        let groups = layout.groups.filter { !layout.visiblePanels($0).isEmpty }
        HStack(spacing: 0) {
            DockWidthHandle()
            GeometryReader { geo in
                let heights = bodyHeights(groups, total: geo.size.height)
                VStack(spacing: 0) {
                    ForEach(Array(groups.enumerated()), id: \.element.id) { i, g in
                        DockGroupView(group: g, bodyHeight: heights[i])
                        if i < groups.count - 1 {
                            DockSplit(upper: g, lower: nextExpanded(groups, after: i),
                                      canDrag: !g.collapsed && nextExpanded(groups, after: i) != nil, totalHeight: geo.size.height)
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
            .frame(width: layout.dockWidth)
            .background(Theme.surface)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Panels")
    }

    private func nextExpanded(_ groups: [DockGroup], after i: Int) -> DockGroup? {
        groups[(i + 1)...].first { !$0.collapsed }
    }

    /// Splits the height left after the headers between expanded groups by weight.
    private func bodyHeights(_ groups: [DockGroup], total: CGFloat) -> [CGFloat] {
        let headers = CGFloat(groups.count) * (Self.headerHeight + 1)
        let spare = max(total - headers, 0)
        let weight = groups.filter { !$0.collapsed }.reduce(0) { $0 + $1.weight }
        return groups.map { g in g.collapsed || weight == 0 ? 0 : max(spare * CGFloat(g.weight / weight), 0) }
    }
}

private struct DockGroupView: View {
    let group: DockGroup
    let bodyHeight: CGFloat
    private let layout = WorkspaceLayout.shared

    var body: some View {
        let panels = layout.visiblePanels(group)
        if let selected = panels.first(where: { $0 == group.selected }) ?? panels.first {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    // Full titles when they fit; otherwise the selected tab keeps its title and the rest show icons.
                    ViewThatFits(in: .horizontal) {
                        tabs(panels, selected: selected, compact: false)
                        tabs(panels, selected: selected, compact: true)
                    }
                    Spacer(minLength: Theme.space1)
                    Button { layout.toggleCollapsed(group.id) } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .rotationEffect(.degrees(group.collapsed ? -90 : 0))
                    }
                    .buttonStyle(VectaIconButtonStyle(size: 22))
                    .help(group.collapsed ? "Expand" : "Collapse")
                    .accessibilityLabel(group.collapsed ? "Expand \(selected.title)" : "Collapse \(selected.title)")
                    .padding(.trailing, Theme.space1)
                }
                .frame(height: PanelDock.headerHeight)
                .background(Theme.bg)
                Rectangle().fill(Theme.line).frame(height: 1)
                if !group.collapsed {
                    PanelRegistry.view(for: selected)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .frame(height: max(bodyHeight - 1, 0))
                        .clipped()
                        .accessibilityElement(children: .contain)
                        .accessibilityLabel(selected.title)
                }
            }
        }
    }

    @ViewBuilder
    private func tabs(_ panels: [PanelID], selected: PanelID, compact: Bool) -> some View {
        HStack(spacing: 0) {
            ForEach(panels) { p in
                let isSelected = p == selected && !group.collapsed
                Button { layout.select(p, in: group.id) } label: {
                    Group {
                        if compact && p != selected {
                            Image(systemName: p.symbol).font(Theme.textTab)
                        } else {
                            Text(p.title)
                                .font(isSelected ? Theme.textTabSelected : Theme.textTab)
                                // Hold the selected weight's width so tabs don't shift when selection changes.
                                .background(Text(p.title).font(Theme.textTabSelected).hidden())
                        }
                    }
                    .foregroundStyle(isSelected ? Theme.fg : Theme.muted)
                    .padding(.horizontal, Theme.space2)
                    .frame(height: PanelDock.headerHeight)
                }
                .buttonStyle(DockTabStyle(isSelected: isSelected))
                .help(p == selected ? (group.collapsed ? "Show \(p.title)" : "Collapse \(p.title)") : "Show \(p.title)")
                .accessibilityLabel(p.title)
                .accessibilityAddTraits(p == selected ? .isSelected : [])
            }
        }
        .fixedSize()
    }
}

private struct DockTabStyle: ButtonStyle {
    var isSelected: Bool
    @State private var hovering = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Rectangle().fill(configuration.isPressed ? Theme.pressedTint : hovering && !isSelected ? Theme.hoverTint : .clear))
            .overlay(alignment: .bottom) { Rectangle().fill(isSelected ? Theme.accent : .clear).frame(height: 2) }
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

/// The line between two groups; drag it to trade height with the next expanded group.
private struct DockSplit: View {
    let upper: DockGroup
    let lower: DockGroup?
    let canDrag: Bool
    let totalHeight: CGFloat
    private let layout = WorkspaceLayout.shared
    @State private var start: (Double, Double)?

    var body: some View {
        Rectangle()
            .fill(Theme.line)
            .frame(height: 1)
            .overlay(Rectangle().fill(Color.clear).frame(height: 7).contentShape(Rectangle())
                .pointerStyle(canDrag ? .rowResize : .default)
                .gesture(drag))
            .zIndex(1)
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { g in
                guard canDrag, let lower else { return }
                if start == nil { start = (upper.weight, lower.weight) }
                guard let (a, b) = start else { return }
                let totalWeight = layout.groups.filter { !$0.collapsed }.reduce(0) { $0 + $1.weight }
                let delta = Double(g.translation.height) * totalWeight / max(Double(totalHeight), 1)
                let minimum = 0.25
                let na = min(max(a + delta, minimum), a + b - minimum)
                layout.setWeights(upper.id, na, lower.id, a + b - na)
            }
            .onEnded { _ in start = nil }
    }
}

/// The dock's left edge: drag to resize; adjustable with VoiceOver.
private struct DockWidthHandle: View {
    private let layout = WorkspaceLayout.shared
    @State private var start: Double?

    var body: some View {
        Rectangle()
            .fill(Theme.line)
            .frame(width: 1)
            .overlay(Rectangle().fill(Color.clear).frame(width: 7).contentShape(Rectangle())
                .pointerStyle(.columnResize)
                .gesture(DragGesture(minimumDistance: 1)
                    .onChanged { g in
                        if start == nil { start = layout.dockWidth }
                        layout.setDockWidth((start ?? layout.dockWidth) - Double(g.translation.width))
                    }
                    .onEnded { _ in start = nil }))
            .accessibilityElement()
            .accessibilityLabel("Panel width")
            .accessibilityValue("\(Int(layout.dockWidth)) points")
            .accessibilityAdjustableAction { dir in
                layout.setDockWidth(layout.dockWidth + (dir == .increment ? 20 : -20))
            }
            .zIndex(1)
    }
}
