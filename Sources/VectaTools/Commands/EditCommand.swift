// OWNER: lead (contract). The menu and panel commands that restructure or reshape the selection. The UI
// builds menus, shortcuts and panel buttons from these cases; `DocumentCommands` carries them out.
// Add cases freely; keep existing ones.
import VectaCore

public enum AlignMode: String, Sendable, CaseIterable { case left, centerHorizontal, right, top, centerVertical, bottom }
public enum DistributeMode: String, Sendable, CaseIterable {
    case left, centerHorizontal, right, top, centerVertical, bottom
    /// Equal gaps between objects.
    case spacingHorizontal, spacingVertical
}
public enum AlignTarget: String, Sendable, CaseIterable {
    /// The bounds of the whole selection.
    case selection
    /// The last-selected object stays put.
    case keyObject
    /// The artboard under the selection.
    case artboard
}
public enum ReflectAxis: String, Sendable, CaseIterable { case horizontal, vertical }

public enum PathfinderOperation: String, Sendable, CaseIterable {
    /// Shape modes.
    case unite, minusFront, intersect, exclude
    /// Pathfinders.
    case divide, trim, merge, crop, outline, minusBack

    public var title: String {
        switch self {
        case .unite: "Unite"
        case .minusFront: "Minus Front"
        case .intersect: "Intersect"
        case .exclude: "Exclude"
        case .divide: "Divide"
        case .trim: "Trim"
        case .merge: "Merge"
        case .crop: "Crop"
        case .outline: "Outline"
        case .minusBack: "Minus Back"
        }
    }
}

public enum EditCommand: Sendable, Hashable {
    // Edit and Select
    case delete, duplicate
    case selectAll, deselect, selectInverse, selectSameFill, selectSameStroke, selectSameAppearance
    // Object ▸ Arrange / Group / Lock / Hide
    case bringToFront, bringForward, sendBackward, sendToBack
    case group, ungroup
    case lock, unlockAll, hide, showAll
    // Object ▸ Transform. Rotation is in degrees, clockwise on screen. `pivot` nil = centre of the selection.
    case move(dx: Double, dy: Double, copy: Bool)
    case rotate(degrees: Double, pivot: CGPoint?, copy: Bool)
    case scale(x: Double, y: Double, pivot: CGPoint?, copy: Bool)
    case reflect(ReflectAxis, pivot: CGPoint?, copy: Bool)
    case shear(degrees: Double, axis: ReflectAxis, pivot: CGPoint?, copy: Bool)
    /// Repeats the last transform command (Command-D).
    case transformAgain
    case align(AlignMode, to: AlignTarget)
    case distribute(DistributeMode, to: AlignTarget)
    // Object ▸ Path
    case join, average, reversePath, closePath
    case outlineStroke
    case offsetPath(distance: Double, join: LineJoin, miterLimit: Double)
    case simplify(tolerance: Double)
    /// Adds an anchor at the midpoint of every segment.
    case addAnchorPoints
    /// Removes stray points, unpainted objects and empty text.
    case cleanUp
    // Compound paths, clipping masks, pathfinder
    case makeCompoundPath, releaseCompoundPath
    case makeClippingMask, releaseClippingMask
    case pathfinder(PathfinderOperation)
    /// Turns live appearance (strokes, text, live shapes) into plain filled paths.
    case expand
    // Type
    case createOutlines
    // Anchors (Direct Selection)
    case convertAnchorsToCorner, convertAnchorsToSmooth, deleteSelectedAnchors, cutPathAtSelectedAnchors

    public var title: String {
        switch self {
        case .delete: "Delete"
        case .duplicate: "Duplicate"
        case .selectAll: "Select All"
        case .deselect: "Deselect"
        case .selectInverse: "Inverse"
        case .selectSameFill: "Same Fill Color"
        case .selectSameStroke: "Same Stroke Color"
        case .selectSameAppearance: "Same Appearance"
        case .bringToFront: "Bring to Front"
        case .bringForward: "Bring Forward"
        case .sendBackward: "Send Backward"
        case .sendToBack: "Send to Back"
        case .group: "Group"
        case .ungroup: "Ungroup"
        case .lock: "Lock Selection"
        case .unlockAll: "Unlock All"
        case .hide: "Hide Selection"
        case .showAll: "Show All"
        case .move: "Move"
        case .rotate: "Rotate"
        case .scale: "Scale"
        case .reflect: "Reflect"
        case .shear: "Shear"
        case .transformAgain: "Transform Again"
        case .align: "Align"
        case .distribute: "Distribute"
        case .join: "Join"
        case .average: "Average"
        case .reversePath: "Reverse Path Direction"
        case .closePath: "Close Path"
        case .outlineStroke: "Outline Stroke"
        case .offsetPath: "Offset Path"
        case .simplify: "Simplify"
        case .addAnchorPoints: "Add Anchor Points"
        case .cleanUp: "Clean Up"
        case .makeCompoundPath: "Make Compound Path"
        case .releaseCompoundPath: "Release Compound Path"
        case .makeClippingMask: "Make Clipping Mask"
        case .releaseClippingMask: "Release Clipping Mask"
        case .pathfinder(let op): op.title
        case .expand: "Expand"
        case .createOutlines: "Create Outlines"
        case .convertAnchorsToCorner: "Convert to Corner"
        case .convertAnchorsToSmooth: "Convert to Smooth"
        case .deleteSelectedAnchors: "Delete Anchor Points"
        case .cutPathAtSelectedAnchors: "Cut Path at Anchor Points"
        }
    }
}

/// Session state a command may need beyond the document and selection.
public struct CommandEnvironment: Sendable {
    public var activeLayerID: NodeID?
    public var isolatedGroup: NodeID?
    public var options: ToolOptions
    /// The last transform command, for `transformAgain`.
    public var lastTransform: EditCommand?
    public init(activeLayerID: NodeID? = nil, isolatedGroup: NodeID? = nil, options: ToolOptions = ToolOptions(),
                lastTransform: EditCommand? = nil) {
        self.activeLayerID = activeLayerID; self.isolatedGroup = isolatedGroup; self.options = options
        self.lastTransform = lastTransform
    }
}

/// Carries out `EditCommand`s on a document value. Pure: no UI, no history. The session wraps a successful
/// `perform` in one undo step named by the returned string.
public enum DocumentCommands {
    /// Whether the command can do anything with this selection. `reason` explains a disabled menu item.
    public static func availability(of command: EditCommand, document: Document, selection: Selection,
                                    environment: CommandEnvironment = CommandEnvironment()) -> (enabled: Bool, reason: String?) {
        CommandDispatch.availability(of: command, document: document, selection: selection, environment: environment)
    }

    /// Applies the command. Returns the undo name, or nil when nothing changed (the document and selection
    /// are then untouched). Selection-only commands (Select All) return nil after updating `selection`.
    @discardableResult
    public static func perform(_ command: EditCommand, document: inout Document, selection: inout Selection,
                               environment: CommandEnvironment = CommandEnvironment()) -> String? {
        CommandDispatch.perform(command, document: &document, selection: &selection, environment: environment)
    }
}
