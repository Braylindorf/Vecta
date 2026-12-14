import SwiftUI
import VectaTools

extension AlignMode {
    var panelSymbol: String {
        switch self {
        case .left: "align.horizontal.left"
        case .centerHorizontal: "align.horizontal.center"
        case .right: "align.horizontal.right"
        case .top: "align.vertical.top"
        case .centerVertical: "align.vertical.center"
        case .bottom: "align.vertical.bottom"
        }
    }
}

struct AlignButtons: View {
    var target: AlignTarget = .selection
    var body: some View {
        HStack(spacing: Theme.space1) {
            ForEach(AlignMode.allCases, id: \.self) { mode in
                AlignControl(mode: mode, target: target)
            }
        }
    }
}

private struct AlignControl: View {
    @Environment(EditorSession.self) private var session
    let mode: AlignMode
    let target: AlignTarget

    var body: some View {
        let _ = session.selectionRevision
        let _ = session.commitRevision
        let command = EditCommand.align(mode, to: target)
        let availability = session.availability(of: command)
        PanelIcon(symbol: mode.panelSymbol, label: "Align \(displayTitle(mode.rawValue))",
                  unavailable: availability.enabled ? nil : availability.reason ?? "Select objects to align.") {
            session.run(command)
        }
    }
}

struct AlignPanel: View {
    @Environment(EditorSession.self) private var session
    @State private var target: AlignTarget = .selection

    var body: some View {
        let _ = session.selectionRevision
        let _ = session.commitRevision
        PanelForm {
            EnumPicker(title: "Align To", values: AlignTarget.allCases, value: $target)
            PanelSection("Align Objects") { AlignButtons(target: target) }
            Divider()
            PanelSection("Distribute Objects") {
                HStack(spacing: Theme.space1) {
                    ForEach(DistributeMode.allCases.prefix(6), id: \.self) { mode in
                        if let align = AlignMode(rawValue: mode.rawValue) {
                            distribute(mode, symbol: align.panelSymbol)
                        }
                    }
                }
            }
            PanelSection("Distribute Spacing") {
                HStack(spacing: Theme.space1) {
                    distribute(.spacingHorizontal, symbol: "arrow.left.and.right")
                    distribute(.spacingVertical, symbol: "arrow.up.and.down")
                }
            }
        }
    }

    private func distribute(_ mode: DistributeMode, symbol: String) -> some View {
        let command = EditCommand.distribute(mode, to: target)
        let availability = session.availability(of: command)
        return PanelIcon(symbol: symbol, label: "Distribute \(displayTitle(mode.rawValue))",
                         unavailable: availability.enabled ? nil : availability.reason ?? "Select objects to distribute.") {
            session.run(command)
        }
    }
}

struct PathfinderPanel: View {
    var body: some View {
        PanelForm {
            PanelSection("Shape Modes") { buttons(Array(PathfinderOperation.allCases.prefix(4))) }
            Divider()
            PanelSection("Pathfinders") { buttons(Array(PathfinderOperation.allCases.dropFirst(4))) }
        }
    }

    private func buttons(_ operations: [PathfinderOperation]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: Theme.numberWidth), alignment: .leading)], alignment: .leading) {
            ForEach(operations, id: \.self) { operation in CommandButton(command: .pathfinder(operation)) }
        }
    }
}
