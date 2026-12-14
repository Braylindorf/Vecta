import SwiftUI
import VectaCore
import VectaTools

func displayTitle(_ raw: String) -> String {
    raw.replacing(/([a-z])([A-Z])/, with: { "\($0.output.1) \($0.output.2)" }).capitalized
}

struct PanelForm<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.space2) { content }
                .padding(Theme.space3)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(Theme.textBody)
        .foregroundStyle(Theme.fg)
        .background(Theme.surface)
    }
}

struct PanelSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.space1) {
            Text(title).font(Theme.textHeading).accessibilityAddTraits(.isHeader)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct PanelIcon: View {
    let symbol: String
    let label: String
    var selected = false
    var unavailable: String?
    let action: () -> Void
    var body: some View {
        Button(action: action) { Image(systemName: symbol) }
            .buttonStyle(VectaIconButtonStyle(isSelected: selected))
            .disabled(unavailable != nil)
            .help(unavailable ?? label)
            .accessibilityLabel(label)
    }
}

struct CommandButton: View {
    @Environment(EditorSession.self) private var session
    let command: EditCommand
    var symbol: String?
    var body: some View {
        let _ = session.commitRevision
        let _ = session.selectionRevision
        let state = session.availability(of: command)
        if let symbol {
            PanelIcon(symbol: symbol, label: command.title, unavailable: state.enabled ? nil : state.reason ?? "Action unavailable.") {
                session.run(command)
            }
        } else {
            Button(command.title) { session.run(command) }
                .buttonStyle(VectaButtonStyle())
                .disabled(!state.enabled)
                .help(state.reason ?? command.title)
        }
    }
}

struct EnumPicker<Value>: View where Value: Hashable & RawRepresentable, Value.RawValue == String {
    let title: String
    let values: [Value]
    @Binding var value: Value
    var body: some View {
        Picker(title, selection: $value) {
            ForEach(values, id: \.self) { Text(displayTitle($0.rawValue)).tag($0) }
        }
    }
}

struct BlendPicker: View {
    @Binding var value: BlendMode
    var body: some View { EnumPicker(title: "Blend Mode", values: BlendMode.allCases, value: $value) }
}

enum ReferencePoint: Int, CaseIterable {
    case topLeft, top, topRight, left, center, right, bottomLeft, bottom, bottomRight
    func point(in bounds: CGRect) -> CGPoint {
        CGPoint(x: bounds.minX + CGFloat(rawValue % 3) * bounds.width / 2,
                y: bounds.minY + CGFloat(rawValue / 3) * bounds.height / 2)
    }
}

struct ReferencePicker: View {
    @Binding var value: ReferencePoint
    var body: some View {
        Grid(horizontalSpacing: 0, verticalSpacing: 0) {
            ForEach(0..<3) { row in
                GridRow {
                    ForEach(Array(ReferencePoint.allCases.dropFirst(row * 3).prefix(3)), id: \.self) { point in
                        Button { value = point } label: {
                            Circle().fill(point == value ? Theme.accent : Theme.muted)
                                .frame(width: Theme.referenceDot, height: Theme.referenceDot)
                        }
                        .buttonStyle(VectaIconButtonStyle(isSelected: point == value, size: Theme.space5))
                        .accessibilityLabel(String(describing: point))
                        .help(displayTitle(String(describing: point)))
                    }
                }
            }
        }
        .background(Theme.stage, in: RoundedRectangle(cornerRadius: Theme.radius))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Transform Reference Point")
    }
}

/// Rows and tiles: tint on press, never change size.
struct TileButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .overlay(RoundedRectangle(cornerRadius: Theme.radius).fill(configuration.isPressed && isEnabled ? Theme.pressedTint : .clear))
            .opacity(isEnabled ? 1 : 0.6)
    }
}

/// A small name prompt shown in a popover (Save as Template, Rename Template). Return saves, Escape cancels.
struct NamePrompt: View {
    let title: String
    let fieldLabel: String
    @Binding var text: String
    let actionTitle: String
    let note: String?
    let onCancel: () -> Void
    let onSave: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        let empty = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        VStack(alignment: .leading, spacing: Theme.space3) {
            Text(title).font(Theme.textHeading).foregroundStyle(Theme.fg).accessibilityAddTraits(.isHeader)
            TextField(fieldLabel, text: $text)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit { if !empty { onSave() } }
            if let note {
                Text(note).font(Theme.textLabel).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: Theme.space2) {
                Spacer()
                Button("Cancel", action: onCancel)
                    .buttonStyle(VectaButtonStyle(.secondary))
                    .keyboardShortcut(.cancelAction)
                Button(actionTitle, action: onSave)
                    .buttonStyle(VectaButtonStyle(.primary))
                    .keyboardShortcut(.defaultAction)
                    .unavailable(because: empty ? "Enter a name first." : nil)
            }
        }
        .padding(Theme.space4)
        .frame(width: 260)
        .onAppear { focused = true }
    }
}
