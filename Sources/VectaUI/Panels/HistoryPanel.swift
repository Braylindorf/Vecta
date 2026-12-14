import SwiftUI

struct HistoryPanel: View {
    @Environment(EditorSession.self) private var session
    var body: some View {
        let _ = session.commitRevision
        let history = session.history
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(history.entries.enumerated()), id: \.element.id) { index, entry in
                        Button {
                            session.jumpToHistory(index)
                        } label: {
                            HStack {
                                Image(systemName: index == history.currentIndex ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(index == history.currentIndex ? Theme.accent : Theme.muted)
                                Text(entry.name).lineLimit(1)
                                Spacer()
                            }
                        }
                        .buttonStyle(VectaButtonStyle(.ghost))
                        .foregroundStyle(index > history.currentIndex ? Theme.muted : Theme.fg)
                        .background(index == history.currentIndex ? Theme.selectedTint : .clear)
                        .accessibilityAddTraits(index == history.currentIndex ? .isSelected : [])
                        .id(entry.id)
                    }
                }
            }
            .onChange(of: history.current.id) { _, id in proxy.scrollTo(id) }
        }
        .background(Theme.surface)
    }
}
