// OWNER: lead (contract) for the signatures. Maps each PanelID to its view; the workspace dock hosts the result.
import SwiftUI

public enum PanelRegistry {
    /// The content view for a panel. It reads the document through `@Environment(EditorSession.self)`.
    @ViewBuilder
    public static func view(for panel: PanelID) -> some View {
        switch panel {
        case .layers: LayersPanel()
        case .artboards: ArtboardsPanel()
        case .properties: PropertiesPanel()
        case .appearance: AppearancePanel()
        case .transform: TransformPanel()
        case .align: AlignPanel()
        case .pathfinder: PathfinderPanel()
        case .color: ColorPanel()
        case .swatches: SwatchesPanel()
        case .stroke: StrokePanel()
        case .gradient: GradientPanel()
        case .character: CharacterPanel()
        case .history: HistoryPanel()
        }
    }
}
