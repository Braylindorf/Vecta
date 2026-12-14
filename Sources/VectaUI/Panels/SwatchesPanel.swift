import SwiftUI
import VectaCore

extension EditorSession {
    func panelSwatchDraft() -> Swatch {
        let paint = panelPaint ?? .solid(panelStandardColor(white: false) ?? .black)
        let name: String
        if case .spot(let ink, _, _, _, _, _)? = paint.solidColor?.inks {
            name = ink
        } else {
            name = paint.solidColor?.hexString ?? nextPanelName("Gradient", existing: document.swatches.map(\.name))
        }
        return Swatch(name: name, paint: paint)
    }

    @discardableResult
    func savePanelSwatch(_ swatch: Swatch, replacing id: NodeID? = nil) -> Bool {
        let name = swatch.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let paint = panelPaintForStorage(swatch.paint) else { return false }
        return perform(id == nil ? "Add Swatch" : "Edit Swatch") { document, _ in
            if let id {
                guard let index = document.swatches.firstIndex(where: { $0.id == id }) else { return false }
                let updated = Swatch(id: id, name: name, paint: paint)
                guard updated != document.swatches[index] else { return false }
                document.swatches[index] = updated
            } else {
                document.swatches.append(Swatch(id: swatch.id, name: name, paint: paint))
            }
            return true
        }
    }

    @discardableResult
    func addPanelSwatch() -> NodeID? {
        guard panelPaint != nil else { return nil }
        let swatch = panelSwatchDraft()
        return savePanelSwatch(swatch) ? swatch.id : nil
    }

    func renamePanelSwatch(_ id: NodeID, to value: String) {
        guard var swatch = document.swatches.first(where: { $0.id == id }) else { return }
        swatch.name = value
        savePanelSwatch(swatch, replacing: id)
    }

    func deletePanelSwatch(_ id: NodeID) {
        perform("Delete Swatch") { document, _ in
            guard let index = document.swatches.firstIndex(where: { $0.id == id }) else { return false }
            document.swatches.remove(at: index)
            return true
        }
    }

    func applyPanelSwatch(_ id: NodeID) {
        guard let swatch = document.swatches.first(where: { $0.id == id }) else { return }
        setPanelPaint(swatch.paint, fitGradient: true)
    }
}

struct SwatchesPanel: View {
    @Environment(EditorSession.self) private var session
    @State private var selected: NodeID?
    @State private var draft: Draft?

    private struct Draft: Identifiable {
        let swatch: Swatch
        var replaces: NodeID?
        var id: NodeID { swatch.id }
    }

    var body: some View {
        let _ = session.commitRevision
        let _ = session.selectionSummary
        let swatches = session.document.swatches
        let current = swatches.first { $0.id == selected }
        let engine = session.colorEngine()
        PanelForm {
            PaintTargetControls()
            LazyVGrid(columns: [GridItem(.adaptive(minimum: Theme.hitMin), spacing: Theme.space1)], spacing: Theme.space1) {
                ForEach(swatches) { swatch in
                    swatchButton(swatch, engine: engine)
                }
            }
            HStack {
                PanelIcon(symbol: "plus", label: "New Swatch") { draft = Draft(swatch: session.panelSwatchDraft()) }
                Spacer()
                if let current {
                    Text(current.name).lineLimit(1)
                    PanelIcon(symbol: "pencil", label: "Edit Swatch") { edit(current) }
                    PanelIcon(symbol: "trash", label: "Delete Swatch") { session.deletePanelSwatch(current.id) }
                }
            }
        }
        .sheet(item: $draft) { draft in
            SwatchEditor(swatch: draft.swatch, isNew: draft.replaces == nil, close: { self.draft = nil }) { swatch in
                if session.savePanelSwatch(swatch, replacing: draft.replaces) { selected = swatch.id }
                self.draft = nil
            }
            .environment(session)
        }
    }

    private func edit(_ swatch: Swatch) {
        selected = swatch.id
        draft = Draft(swatch: swatch, replaces: swatch.id)
    }

    private func swatchButton(_ swatch: Swatch, engine: ColorEngine?) -> some View {
        let colors = swatch.paint.gradient?.stops.map(\.color) ?? [swatch.paint.solidColor].compactMap { $0 }
        let spot = colors.contains { if case .spot? = $0.inks { return true }; return false }
        let gamut = colors.contains { (try? engine?.isOutOfGamut($0)) == true }
        let description = [swatch.name, spot ? "Spot ink" : nil, gamut ? "Outside press gamut" : nil]
            .compactMap { $0 }.joined(separator: " · ")
        return Button {
            selected = swatch.id
            if session.panelPaintUnavailable == nil { session.applyPanelSwatch(swatch.id) }
        } label: {
            PaintChip(paint: swatch.paint)
                .frame(width: Theme.space5, height: Theme.space5)
                .overlay(alignment: .bottomTrailing) {
                    if spot || gamut {
                        Image(systemName: gamut ? "exclamationmark.triangle.fill" : "circle.fill")
                            .font(Theme.textCaption)
                            .foregroundStyle(gamut ? Theme.danger : Theme.fg)
                            .padding(Theme.controlLine)
                            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radiusSmall))
                    }
                }
        }
        .buttonStyle(VectaIconButtonStyle(isSelected: selected == swatch.id))
        .help(description)
        .accessibilityLabel(description)
        .contextMenu {
            Button("Edit Swatch…") { edit(swatch) }
            Button("Delete Swatch", role: .destructive) { session.deletePanelSwatch(swatch.id) }
        }
    }
}
