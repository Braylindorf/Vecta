// OWNER: lead (contract). The dialogs a menu, panel or tool can ask a document window to show. Menus set
// `EditorSession.dialog`; `DialogHost` (Dialogs/) presents the sheet and clears it. Add cases freely.
import VectaCore
import VectaIO

public enum DialogRequest: Equatable, Sendable, Identifiable {
    case move, rotate, scale, reflect, shear
    case offsetPath, simplify
    case export(DocumentFormat)
    case documentSetup
    case artboardOptions(NodeID)
    case layerOptions(NodeID)
    case polygonOptions, starOptions, roundedRectangleOptions
    case preferences

    public var id: String { String(describing: self) }
}

/// Dock panels. Raw values are persisted in the dock layout: add, don't rename.
public enum PanelID: String, Sendable, CaseIterable, Codable, Identifiable {
    case layers, artboards, properties, appearance, transform, align, pathfinder
    case color, swatches, stroke, gradient, character, history

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .layers: "Layers"
        case .artboards: "Artboards"
        case .properties: "Properties"
        case .appearance: "Appearance"
        case .transform: "Transform"
        case .align: "Align"
        case .pathfinder: "Pathfinder"
        case .color: "Color"
        case .swatches: "Swatches"
        case .stroke: "Stroke"
        case .gradient: "Gradient"
        case .character: "Character"
        case .history: "History"
        }
    }
    /// SF Symbol for the panel's tab and the Window menu.
    public var symbol: String {
        switch self {
        case .layers: "square.3.layers.3d"
        case .artboards: "rectangle.on.rectangle"
        case .properties: "slider.horizontal.3"
        case .appearance: "sparkles"
        case .transform: "arrow.up.left.and.arrow.down.right"
        case .align: "align.horizontal.left"
        case .pathfinder: "square.on.square.intersection.dashed"
        case .color: "paintpalette"
        case .swatches: "square.grid.3x3"
        case .stroke: "lineweight"
        case .gradient: "square.lefthalf.filled"
        case .character: "textformat"
        case .history: "clock.arrow.circlepath"
        }
    }
    /// The dock's default arrangement: each inner array is one tab group, top to bottom.
    public static let defaultDock: [[PanelID]] = [
        [.properties, .appearance, .transform, .align, .pathfinder],
        [.color, .swatches, .stroke, .gradient, .character],
        [.layers, .artboards, .history],
    ]
}
