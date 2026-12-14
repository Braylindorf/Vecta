import SwiftUI
import VectaCore

enum BoardPreset: String, CaseIterable, Identifiable {
    case letter = "Letter", a4 = "A4", a3 = "A3", hd = "1080p", uhd = "4K"
    case phone = "iPhone", tablet = "iPad", square = "Square", icon = "Icon"

    var id: String { rawValue }
    var size: CGSize {
        switch self {
        case .letter: CGSize(width: 612, height: 792)
        case .a4: CGSize(width: 210 * MeasurementUnit.millimeters.pointsPerUnit, height: 297 * MeasurementUnit.millimeters.pointsPerUnit)
        case .a3: CGSize(width: 297 * MeasurementUnit.millimeters.pointsPerUnit, height: 420 * MeasurementUnit.millimeters.pointsPerUnit)
        case .hd: CGSize(width: 1920, height: 1080)
        case .uhd: CGSize(width: 3840, height: 2160)
        case .phone: CGSize(width: 393, height: 852)
        case .tablet: CGSize(width: 820, height: 1180)
        case .square: CGSize(width: 1080, height: 1080)
        case .icon: CGSize(width: 512, height: 512)
        }
    }

    var units: MeasurementUnit {
        switch self {
        case .letter: .inches
        case .a4, .a3: .millimeters
        default: .pixels
        }
    }
}

extension EditorSession {
    var panelArtboard: Artboard? {
        if let bounds = selectionSummary.bounds, let board = document.artboard(at: bounds.center) { return board }
        return document.artboards.first
    }

    func addPanelArtboard(size: CGSize? = nil, copying original: Artboard? = nil) -> NodeID? {
        let size = size ?? original?.frame.size ?? panelArtboard?.frame.size ?? BoardPreset.hd.size
        let boards = document.artboards
        let x = (boards.map(\.frame.maxX).max() ?? -40) + 40
        let name = original.map { "\($0.name) Copy" } ?? nextPanelName("Artboard", existing: boards.map(\.name))
        let board = Artboard(name: name, frame: CGRect(origin: CGPoint(x: x, y: original?.frame.minY ?? 0), size: size),
                             background: original?.background)
        return perform(original == nil ? "Add Artboard" : "Duplicate Artboard") { document, _ in
            document.artboards.append(board)
            return true
        } ? board.id : nil
    }

    func editPanelArtboard(_ id: NodeID, _ action: String, _ change: (inout Artboard) -> Void) {
        perform(action) { document, _ in
            guard let i = document.artboards.firstIndex(where: { $0.id == id }) else { return false }
            let previous = document.artboards[i]
            var next = previous
            change(&next)
            guard previous != next, next.frame.width > 0, next.frame.height > 0,
                  [next.frame.minX, next.frame.minY, next.frame.width, next.frame.height].allSatisfy(\.isFinite) else { return false }
            document.artboards[i] = next
            return true
        }
    }

    func deletePanelArtboard(_ id: NodeID) {
        perform("Delete Artboard") { document, _ in
            guard document.artboards.count > 1, let i = document.artboards.firstIndex(where: { $0.id == id }) else { return false }
            document.artboards.remove(at: i)
            return true
        }
    }

    func movePanelArtboard(_ id: NodeID, by direction: Int) {
        perform("Reorder Artboards") { document, _ in
            guard let i = document.artboards.firstIndex(where: { $0.id == id }),
                  document.artboards.indices.contains(i + direction) else { return false }
            document.artboards.swapAt(i, i + direction)
            return true
        }
    }

    func fitPanelArtboard(_ id: NodeID) {
        let bounds = document.artworkBounds
        guard !bounds.isNull, !bounds.isEmpty else { return }
        editPanelArtboard(id, "Fit Artboard to Artwork") { $0.frame = bounds }
    }
}

struct ArtboardsPanel: View {
    @Environment(EditorSession.self) private var session
    @State private var selected: NodeID?
    @State private var editing: NodeID?
    @State private var draft = ""
    @FocusState private var editingName: Bool

    var body: some View {
        let _ = session.commitRevision
        let _ = session.selectionRevision
        let boards = session.document.artboards
        let selection = boards.firstIndex { $0.id == selected } ?? 0
        let active = boards.indices.contains(selection) ? boards[selection] : nil
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(boards) { board in
                        if editing == board.id {
                            TextField("Artboard Name", text: $draft)
                                .focused($editingName)
                                .onSubmit { rename(board) }
                                .onExitCommand { editing = nil }
                                .onChange(of: editingName) { _, active in if !active { rename(board) } }
                                .padding(.horizontal, Theme.space3)
                                .frame(height: Theme.rowHeight)
                        } else {
                            boardRow(board, active: active?.id == board.id)
                        }
                    }
                }
            }
            Divider()
            HStack(spacing: Theme.space1) {
                PanelIcon(symbol: "plus", label: "Add Artboard") { selected = session.addPanelArtboard() }
                PanelIcon(symbol: "chevron.up", label: "Move Artboard Up",
                          unavailable: selection == 0 ? "This is the first artboard." : nil) {
                    if let active { session.movePanelArtboard(active.id, by: -1) }
                }
                PanelIcon(symbol: "chevron.down", label: "Move Artboard Down",
                          unavailable: selection >= boards.count - 1 ? "This is the last artboard." : nil) {
                    if let active { session.movePanelArtboard(active.id, by: 1) }
                }
                Spacer()
                if let active {
                    Menu {
                        Button("Rename…") { editing = active.id; draft = active.name; editingName = true }
                        Button("Artboard Options…") { session.dialog = .artboardOptions(active.id) }
                        Button("Duplicate Artboard") { selected = session.addPanelArtboard(copying: active) }
                        Button("Fit to Artwork") { session.fitPanelArtboard(active.id) }
                            .disabled(session.document.artworkBounds.isEmpty)
                            .help(session.document.artworkBounds.isEmpty ? "Add artwork to fit an artboard to." : "Fit Artboard to Artwork")
                        Menu("Preset") {
                            ForEach(BoardPreset.allCases) { preset in
                                Button(preset.rawValue) {
                                    session.editPanelArtboard(active.id, "Artboard Preset") { $0.frame.size = preset.size }
                                }
                            }
                        }
                    } label: { Image(systemName: "ellipsis.circle").accessibilityLabel("Artboard Actions") }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
                PanelIcon(symbol: "trash", label: "Delete Artboard",
                          unavailable: boards.count <= 1 ? "A document needs at least one artboard." : nil) {
                    if let active { session.deletePanelArtboard(active.id) }
                }
            }
            .padding(.horizontal, Theme.space2)
        }
        .background(Theme.surface)
    }

    private func boardRow(_ board: Artboard, active: Bool) -> some View {
        let unit = session.document.settings.units
        let width = (Double(board.frame.width) / unit.pointsPerUnit).formatted(.number.precision(.fractionLength(0...1)))
        let height = (Double(board.frame.height) / unit.pointsPerUnit).formatted(.number.precision(.fractionLength(0...1)))
        let sizeLabel = "\(width) × \(height) \(unit.abbreviation)"
        return Button {
            selected = board.id
            session.zoomToFit(board.frame)
        } label: {
            HStack {
                Image(systemName: "rectangle.dashed")
                Text(board.name).lineLimit(1)
                Spacer()
                Text(sizeLabel)
                    .font(Theme.textData).foregroundStyle(Theme.muted)
            }
        }
        .buttonStyle(VectaButtonStyle(.ghost))
        .background(active ? Theme.selectedTint : .clear)
        .accessibilityAddTraits(active ? .isSelected : [])
        .help("Show \(board.name)")
        .contextMenu {
            Button("Rename…") { selected = board.id; editing = board.id; draft = board.name; editingName = true }
            Button("Artboard Options…") { session.dialog = .artboardOptions(board.id) }
        }
    }

    private func rename(_ board: Artboard) {
        guard editing == board.id else { return }
        let name = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { session.editPanelArtboard(board.id, "Rename Artboard") { $0.name = name } }
        editing = nil
    }
}
