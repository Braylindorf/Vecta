import AppKit
import SwiftUI
import VectaCore

struct FontMember: Identifiable {
    var id: String
    var label: String

    static func members(of family: String) -> [FontMember] {
        (NSFontManager.shared.availableMembers(ofFontFamily: family) ?? []).compactMap { member in
            guard member.count >= 2, let name = member[0] as? String, let style = member[1] as? String else { return nil }
            return FontMember(id: name, label: style)
        }
    }

    static func preferred(in family: String, matching current: String?) -> String? {
        let faces = members(of: family)
        return faces.first { $0.label == current }?.id
            ?? faces.first { ["Regular", "Roman", "Book"].contains($0.label) }?.id
            ?? faces.first?.id
    }
}

struct FontFamilyPicker: View {
    let fontName: String
    let apply: (String) -> Void

    var body: some View {
        let family = NSFont(name: fontName, size: NSFont.systemFontSize)?.familyName ?? fontName
        FontChoices(title: "Font Family", current: FontMember(id: family, label: family), load: {
            NSFontManager.shared.availableFontFamilies
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                .map { FontMember(id: $0, label: $0) }
        }) { next in
            let currentStyle = FontMember.members(of: family).first { $0.id == fontName }?.label
            if let face = FontMember.preferred(in: next, matching: currentStyle) { apply(face) }
        }
    }
}

struct FontStylePicker: View {
    let fontName: String
    let apply: (String) -> Void

    var body: some View {
        let font = NSFont(name: fontName, size: NSFont.systemFontSize)
        let family = font?.familyName ?? fontName
        let displayName = font?.displayName ?? fontName
        let label = displayName.hasPrefix(family + " ") ? String(displayName.dropFirst(family.count + 1))
            : displayName == family ? "Regular" : displayName
        FontChoices(title: "Font Style", current: FontMember(id: fontName, label: label),
                    load: { FontMember.members(of: family) }, apply: apply)
            .disabled(font == nil)
            .help(font == nil ? "Choose an installed family first." : "Search styles in \(family)")
    }
}

private struct FontChoices: View {
    let title: String
    let current: FontMember
    let load: () -> [FontMember]
    let apply: (String) -> Void
    @State private var open = false

    var body: some View {
        Button { open = true } label: {
            HStack {
                Text(current.label).lineLimit(1)
                Spacer(minLength: Theme.space1)
                Image(systemName: "chevron.up.chevron.down").font(Theme.textCaption)
            }
        }
        .buttonStyle(VectaButtonStyle())
        .accessibilityLabel(title)
        .accessibilityValue(current.label)
        .vectaPopover(isPresented: $open, edge: .bottom) {
            FontSearchList(title: title, current: current.id, load: load) { next in
                apply(next)
                open = false
            }
        }
    }
}

private struct FontSearchList: View {
    let title: String
    let current: String
    let load: () -> [FontMember]
    let apply: (String) -> Void
    @State private var query = ""
    @State private var choices: [FontMember] = []
    @FocusState private var focused: Bool

    var body: some View {
        let shown = query.isEmpty ? choices : choices.filter {
            $0.label.localizedCaseInsensitiveContains(query) || $0.id.localizedCaseInsensitiveContains(query)
        }
        VStack(spacing: Theme.space2) {
            TextField("Search \(title)", text: $query).focused($focused)
                .onSubmit { if let first = shown.first { apply(first.id) } }
            ScrollView {
                LazyVStack(spacing: Theme.space1) {
                    ForEach(shown) { choice in
                        Button { apply(choice.id) } label: {
                            HStack {
                                Text(choice.label).lineLimit(1)
                                Spacer()
                                if choice.id == current { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
                            }
                        }
                        .buttonStyle(VectaButtonStyle(.ghost))
                    }
                }
            }
            .frame(height: Theme.space7 * 3)
        }
        .padding(Theme.space3)
        .frame(width: Theme.panelWidth)
        .task {
            choices = load()
            focused = true
        }
    }
}
