// The left tool palette: one slot per `ToolID.paletteGroups` entry showing the slot's active or last-used tool,
// a flyout (long-press, click-and-hold or right-click) listing the slot's tools, and the fill and stroke wells.
import AppKit
import SwiftUI
import VectaTools

struct ToolPalette: View {
    var body: some View {
        VStack(spacing: Theme.space2) {
            ScrollView(.vertical) {
                VStack(spacing: 2) {
                    ForEach(Array(ToolID.paletteGroups.enumerated()), id: \.offset) { index, tools in
                        ToolSlot(index: index, tools: tools)
                        if ToolPaletteLayout.dividerAfter.contains(index) {
                            Rectangle().fill(Theme.line).frame(width: Theme.toolButton - Theme.space2, height: 1)
                                .padding(.vertical, Theme.space1)
                        }
                    }
                }
                .padding(.vertical, Theme.space2)
            }
            .scrollIndicators(.never)
            FillStrokeWells()
                .padding(.bottom, Theme.space2)
        }
        .frame(width: ToolPaletteLayout.width)
        .background(Theme.surface)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Tools")
    }
}

enum ToolPaletteLayout {
    static let width = Theme.toolButton + Theme.space2 * 2
    /// Slot indices followed by a separator: selection · drawing · painting and reshaping · navigation.
    static let dividerAfter: Set<Int> = [1, 7, 12]
    /// How long a press waits before opening the flyout.
    static let holdDuration = 0.35
}

/// Tool titles, symbols and shortcut labels for the Help ▸ Keyboard Shortcuts window.
enum ToolIDList {
    static var withShortcuts: [(String, String, String)] {
        ToolID.allCases.compactMap { t in t.shortcut.map { (t.title, t.symbol, shortcutLabel($0)) } }
    }

    static func shortcutLabel(_ s: (key: String, shift: Bool)) -> String {
        (s.shift ? "⇧" : "") + s.key.uppercased()
    }
}

private struct ToolSlot: View {
    let index: Int
    let tools: [ToolID]
    @Environment(EditorSession.self) private var session
    @State private var showsFlyout = false

    /// The tool the slot shows: the active one when it's in this slot, else the slot's last-used tool.
    private var tool: ToolID {
        if tools.contains(session.activeToolID) { return session.activeToolID }
        let last = ShellModel.shared.lastToolInSlot[index] ?? tools[0]
        return ToolAvailability.isAvailable(last) ? last : (tools.first(where: ToolAvailability.isAvailable) ?? last)
    }

    var body: some View {
        let tool = tool
        let selected = tools.contains(session.activeToolID)
        let available = ToolAvailability.isAvailable(tool)
        let hasMore = tools.count > 1
        Button {
            if available { session.selectTool(tool) } else if hasMore { showsFlyout = true }
        } label: {
            ZStack(alignment: .bottomTrailing) {
                Image(systemName: tool.symbol)
                    .font(.system(size: 15))
                    .frame(width: Theme.toolButton, height: Theme.toolButton)
                if hasMore {
                    // Corner mark: this slot has more tools.
                    Image(systemName: "arrowtriangle.right.fill")
                        .font(.system(size: 4))
                        .rotationEffect(.degrees(45))
                        .foregroundStyle(Theme.muted)
                        .padding(3)
                }
            }
        }
        .buttonStyle(VectaIconButtonStyle(isSelected: selected, size: Theme.toolButton))
        .help(help(tool, available: available, hasMore: hasMore))
        .disabled(!available && !hasMore)
        .opacity(available ? 1 : 0.55)
        .accessibilityLabel(tool.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(hasMore ? "Hold or right-click for more tools" : "")
        .accessibilityAction(named: "Show more tools") { if hasMore { showsFlyout = true } }
        .simultaneousGesture(LongPressGesture(minimumDuration: ToolPaletteLayout.holdDuration).onEnded { _ in
            if hasMore { showsFlyout = true }
        })
        .overlay { if hasMore { SecondaryClickCatcher { showsFlyout = true } } }
        .vectaPopover(isPresented: $showsFlyout, edge: .trailing) {
            ToolFlyout(tools: tools) { t in
                session.selectTool(t)
                showsFlyout = false
            }
        }
    }

    private func help(_ tool: ToolID, available: Bool, hasMore: Bool) -> String {
        let key = tool.shortcut.map { " (\(ToolIDList.shortcutLabel($0)))" } ?? ""
        let more = hasMore ? " — hold or right-click for more tools" : ""
        return available ? tool.title + key + more : "The \(tool.title) tool is not available yet." + more
    }
}

private struct ToolFlyout: View {
    let tools: [ToolID]
    let choose: (ToolID) -> Void
    @Environment(EditorSession.self) private var session

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(tools, id: \.self) { t in
                let available = ToolAvailability.isAvailable(t)
                Button { choose(t) } label: {
                    HStack(spacing: Theme.space2) {
                        Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold))
                            .opacity(session.activeToolID == t ? 1 : 0)
                            .frame(width: 12)
                        Image(systemName: t.symbol).frame(width: 18)
                        Text(t.title).font(Theme.textBody)
                        Spacer(minLength: Theme.space4)
                        Text(t.shortcut.map(ToolIDList.shortcutLabel) ?? "").font(Theme.textData).foregroundStyle(Theme.muted)
                    }
                    .padding(.horizontal, Theme.space2)
                    .frame(minWidth: 220, minHeight: Theme.rowHeight)
                    .contentShape(Rectangle())
                }
                .buttonStyle(FlyoutRowStyle())
                .unavailable(because: available ? nil : "The \(t.title) tool is not available yet.")
            }
        }
        .padding(Theme.space1)
    }
}

private struct FlyoutRowStyle: ButtonStyle {
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isEnabled ? Theme.fg : Theme.muted)
            .background(RoundedRectangle(cornerRadius: Theme.radius)
                .fill(configuration.isPressed ? Theme.pressedTint : hovering && isEnabled ? Theme.hoverTint : .clear))
            .onHover { hovering = $0 }
    }
}

/// Opens a slot's flyout on a right-click or Control-click. It takes only those clicks: every other event passes
/// through to the button underneath.
private struct SecondaryClickCatcher: NSViewRepresentable {
    let action: () -> Void

    func makeNSView(context: Context) -> CatcherView { CatcherView(action: action) }
    func updateNSView(_ view: CatcherView, context: Context) { view.action = action }

    final class CatcherView: NSView {
        var action: () -> Void
        init(action: @escaping () -> Void) {
            self.action = action
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { nil }

        private static func isSecondary(_ event: NSEvent?) -> Bool {
            guard let event else { return false }
            return event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
        }

        override func hitTest(_ point: NSPoint) -> NSView? { Self.isSecondary(NSApp.currentEvent) ? super.hitTest(point) : nil }
        override func rightMouseDown(with event: NSEvent) { action() }
        override func mouseDown(with event: NSEvent) { action() }
        override func menu(for event: NSEvent) -> NSMenu? { nil }
    }
}
