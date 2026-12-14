import SwiftUI
import VectaCore

struct SwatchEditor: View {
    enum Kind: String, CaseIterable {
        case color = "Color", spot = "Spot Ink"
    }

    @Environment(EditorSession.self) private var session
    @State var swatch: Swatch
    let isNew: Bool
    let close: () -> Void
    let save: (Swatch) -> Void
    @State private var kind: Kind?
    @State private var spotName: String?
    @State private var recipe: ProcessRecipe?
    @State private var tint: Double?

    var body: some View {
        let color = swatch.paint.solidColor
        let spot = color.flatMap { value -> (String, Double)? in
            if case .spot(let name, let tint, _, _, _, _)? = value.inks { return (name, tint) }
            return nil
        }
        let type = kind ?? (spot == nil ? .color : .spot)
        let name = (spotName ?? spot?.0 ?? swatch.name).trimmingCharacters(in: .whitespacesAndNewlines)
        let seed = recipe ?? color.flatMap { color in
            (try? session.colorEngine()?.separation(color)).map(ProcessRecipe.init)
        }
        let fraction = tint ?? spot?.1 ?? 1
        let ink = type == .spot ? seed?.spot(in: session, name: name, tint: fraction, alpha: color?.a ?? 1) : nil
        let process = spot != nil ? seed?.color(in: session, alpha: color?.a ?? 1) : color
        let chosen = type == .spot ? ink : process
        let reason: String? = if swatch.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            "Enter a swatch name."
        } else if type == .spot && name.isEmpty {
            "Enter the name of the spot ink."
        } else if color != nil && chosen == nil {
            "The document profiles could not preview this ink."
        } else {
            nil
        }

        SheetFrame(title: isNew ? "New Swatch" : "Edit Swatch", confirmTitle: isNew ? "Add" : "Save",
                   unavailable: reason, close: close, confirm: {
            var result = swatch
            if let chosen { result.paint = .solid(chosen) }
            save(result)
        }) {
            LabeledContent("Swatch Name") {
                TextField("Swatch Name", text: $swatch.name).labelsHidden()
            }
            if color != nil {
                Picker("Type", selection: Binding(get: { type }, set: { kind = $0 })) {
                    ForEach(Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                if type == .spot {
                    LabeledContent("Spot Ink Name") {
                        TextField("Spot Ink Name", text: Binding(get: { spotName ?? spot?.0 ?? swatch.name },
                                                                set: { spotName = $0 }))
                            .labelsHidden()
                    }
                    if let seed {
                        ForEach(PanelInkChannel.allCases, id: \.self) { channel in
                            NumberRow(title: channel.rawValue, value: seed[keyPath: channel.key], range: 0...1,
                                      unit: .percent, precision: 2) {
                                var updated = seed
                                updated[keyPath: channel.key] = $0
                                recipe = updated
                            }
                        }
                    }
                    NumberRow(title: "Tint", value: fraction, range: 0...1, unit: .percent, precision: 2) { tint = $0 }
                    if let ink { PaintChip(paint: .solid(ink)).frame(height: Theme.rowHeight) }
                } else if let process {
                    ColorEditor(color: process, apply: { swatch.paint = .solid($0) }, showsRecents: false)
                }
            } else if let gradient = swatch.paint.gradient {
                GradientEditor(gradient: gradient, apply: { swatch.paint = .gradient($0) })
            }
        }
    }
}
