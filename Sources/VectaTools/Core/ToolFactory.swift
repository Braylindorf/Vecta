// Maps tool IDs to implementations. Add each new tool here.
import VectaCore

@MainActor
enum ToolFactory {
    static func make(_ id: ToolID) -> (any Tool)? {
        switch id {
        case .selection: SelectionTool()
        case .directSelection: DirectSelectionTool()
        case .pen: PenTool()
        case .addAnchor: AddAnchorTool()
        case .deleteAnchor: DeleteAnchorTool()
        case .anchorPoint: AnchorPointTool()
        case .curvature: CurvatureTool()
        case .rectangle, .roundedRectangle, .ellipse, .polygon, .star, .line: ShapeTool(id)
        case .pencil: PencilTool()
        case .brush: BrushTool()
        case .eraser: EraserTool()
        case .scissors: ScissorsTool()
        case .knife: KnifeTool()
        case .type: TypeTool()
        case .rotate, .scale, .reflect, .shear: TransformTool(id)
        case .shapeBuilder: ShapeBuilderTool()
        case .gradient: GradientTool()
        case .eyedropper: EyedropperTool()
        case .artboard: ArtboardTool()
        case .hand: HandTool()
        case .zoom: ZoomTool()
        }
    }
}
