// OWNER: lead (contract). Add new members with default implementations only.
import VectaCore

public struct ToolModifiers: OptionSet, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let shift = ToolModifiers(rawValue: 1 << 0)
    public static let option = ToolModifiers(rawValue: 1 << 1)
    public static let command = ToolModifiers(rawValue: 1 << 2)
    public static let control = ToolModifiers(rawValue: 1 << 3)
}

/// A pointer event already converted to document space.
public struct ToolEvent: Sendable {
    /// Document coordinates (points, y down).
    public var location: CGPoint
    /// The same point in view coordinates (points, y down), for screen-space hit testing of handles.
    public var viewLocation: CGPoint
    public var modifiers: ToolModifiers
    public var clickCount: Int
    /// 0…1. Mouse events report 1.
    public var pressure: Double
    /// Seconds (monotonic).
    public var timestamp: Double

    public init(location: CGPoint, viewLocation: CGPoint = .zero, modifiers: ToolModifiers = [], clickCount: Int = 1,
                pressure: Double = 1, timestamp: Double = 0) {
        self.location = location; self.viewLocation = viewLocation; self.modifiers = modifiers
        self.clickCount = clickCount; self.pressure = pressure; self.timestamp = timestamp
    }
}

public enum ToolKey: Sendable, Equatable {
    case `return`, escape, delete, tab, space
    case up, down, left, right
    case character(String)
}

/// One canvas tool. A tool instance lives as long as its document window and is driven on the main actor.
///
/// A tool edits `context.document` live while a gesture runs and calls `context.commit(_:)` exactly once when
/// the user's action is finished, so one action is one undo step. Escape calls `cancel`, which must leave the
/// document as it was at the last commit (`context.revert()`).
@MainActor
public protocol Tool: AnyObject {
    var id: ToolID { get }
    /// The tool became the active tool.
    func activate(_ context: any ToolContext)
    /// Another tool is taking over. Finish or discard anything pending.
    func deactivate(_ context: any ToolContext)
    func pointerDown(_ event: ToolEvent, _ context: any ToolContext)
    func pointerDragged(_ event: ToolEvent, _ context: any ToolContext)
    func pointerUp(_ event: ToolEvent, _ context: any ToolContext)
    /// The pointer moved with no button down (hover feedback, rubber-banding the Pen's next segment).
    func pointerMoved(_ event: ToolEvent, _ context: any ToolContext)
    /// Returns true when the tool used the key.
    func keyDown(_ key: ToolKey, modifiers: ToolModifiers, _ context: any ToolContext) -> Bool
    /// A key was released. Tools that act while a key is held (Space repositions what is being drawn) use it.
    /// Returns true when the tool used the key.
    func keyUp(_ key: ToolKey, modifiers: ToolModifiers, _ context: any ToolContext) -> Bool
    /// Modifier keys changed with no pointer movement (Shift pressed mid-drag).
    func modifiersChanged(_ modifiers: ToolModifiers, _ context: any ToolContext)
    /// Escape, or the app needs the tool out of the way: abandon the gesture in progress.
    func cancel(_ context: any ToolContext)
    /// True while the tool holds an unfinished multi-step edit (an open Pen path).
    var hasPendingEdit: Bool { get }
    /// Commit the pending edit now (a menu command, save or tool switch is about to run).
    func finishPendingEdit(_ context: any ToolContext)
    /// Feedback to draw above the artwork. Called after `context.invalidateOverlay()` and on selection changes.
    func overlay(_ context: any ToolContext) -> [OverlayItem]
    /// The cursor to show at the last pointer position.
    func cursor(_ context: any ToolContext) -> ToolCursor
}

public extension Tool {
    func activate(_ context: any ToolContext) {}
    func deactivate(_ context: any ToolContext) { finishPendingEdit(context) }
    func pointerDown(_ event: ToolEvent, _ context: any ToolContext) {}
    func pointerDragged(_ event: ToolEvent, _ context: any ToolContext) {}
    func pointerUp(_ event: ToolEvent, _ context: any ToolContext) {}
    func pointerMoved(_ event: ToolEvent, _ context: any ToolContext) {}
    func keyDown(_ key: ToolKey, modifiers: ToolModifiers, _ context: any ToolContext) -> Bool { false }
    func keyUp(_ key: ToolKey, modifiers: ToolModifiers, _ context: any ToolContext) -> Bool { false }
    func modifiersChanged(_ modifiers: ToolModifiers, _ context: any ToolContext) {}
    func cancel(_ context: any ToolContext) {}
    var hasPendingEdit: Bool { false }
    func finishPendingEdit(_ context: any ToolContext) {}
    func overlay(_ context: any ToolContext) -> [OverlayItem] { [] }
    func cursor(_ context: any ToolContext) -> ToolCursor { .arrow }
}

/// What a tool can see and change. The UI's `EditorSession` implements it; tests use `MockToolContext`.
@MainActor
public protocol ToolContext: AnyObject {
    /// The live document. Mutate it freely during a gesture; call `commit` when the action is done.
    var document: Document { get set }
    /// The document as of the last commit (before the current gesture's edits).
    var committedDocument: Document { get }
    /// The live selection. Changing it alone is not an undo step; it is saved with the next commit.
    var selection: Selection { get set }
    var viewport: Viewport { get set }
    /// Canvas view size in points.
    var viewSize: CGSize { get }
    var options: ToolOptions { get set }
    /// The appearance new objects get: the toolbar's current fill and stroke.
    var currentAppearance: Appearance { get set }
    /// The style new text gets.
    var currentCharacterStyle: CharacterStyle { get set }
    /// The layer new objects go to.
    var activeLayerID: NodeID? { get set }
    /// The group being edited in isolation mode, if any.
    var isolatedGroup: NodeID? { get set }

    /// Records a history step named `actionName` from the current document and selection.
    func commit(_ actionName: String)
    /// Restores `document` and `selection` to the last commit (Escape mid-gesture).
    func revert()
    /// Display-only transform for these nodes until cleared with nil or the next commit/revert. Use it while
    /// dragging so the renderer re-uses cached geometry; bake the transform into the document on mouse-up.
    func setLiveTransform(_ transform: CGAffineTransform?, for nodes: [NodeID])
    /// Overlay items changed; the canvas asks the active tool for `overlay(_:)` again.
    func invalidateOverlay()
    /// Opens the inline text editor on a text node with the caret at a UTF-16 offset (nil = select all).
    func beginTextEditing(_ node: NodeID, at index: Int?)
    /// Brief status message ("The layer is locked.").
    func showMessage(_ text: String)
    /// Switches the active tool.
    func selectTool(_ id: ToolID)
    /// Asks the UI for the tool's options dialog, as a plain click with a shape or transform tool does in
    /// Illustrator (exact size for a new rectangle at `point`, an exact rotation angle about `point`).
    /// Returns false when no dialog exists for the tool, in which case the tool applies its default.
    func requestOptions(for tool: ToolID, at point: CGPoint) -> Bool
}

public extension ToolContext {
    func requestOptions(for tool: ToolID, at point: CGPoint) -> Bool { false }
    /// Document points per screen point at the current zoom: multiply a screen distance by this for a
    /// document-space tolerance.
    var pointsPerPixel: Double { 1 / viewport.zoom }
    /// The layer new objects should be inserted into right now.
    var insertionLayerID: NodeID? { document.insertionLayer(preferred: activeLayerID) }
    /// Inserts `node` on top of the insertion layer (or inside the isolated group) and selects it.
    @discardableResult
    func insertOnTop(_ node: Node) -> Bool {
        if let group = isolatedGroup, let g = document.node(group)?.group {
            guard document.insert([node], at: .group(group, index: g.children.count)) else { return false }
        } else {
            guard let layer = insertionLayerID, document.insert([node], at: .topOfLayer(layer)) else {
                showMessage("There is no unlocked, visible layer to draw on.")
                return false
            }
        }
        selection.set([node.id])
        return true
    }
}
