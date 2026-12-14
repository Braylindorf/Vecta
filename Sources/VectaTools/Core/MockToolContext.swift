// A headless ToolContext for tests: real document, selection and history, no window.
import VectaCore

@MainActor
public final class MockToolContext: ToolContext {
    public var document: Document
    public private(set) var history: History
    public var selection = Selection()
    public var viewport = Viewport()
    public var viewSize = CGSize(width: 1000, height: 800)
    public var options = ToolOptions()
    public var currentAppearance = Appearance.standard
    public var currentCharacterStyle = CharacterStyle()
    public var activeLayerID: NodeID?
    public var isolatedGroup: NodeID?
    public private(set) var liveTransforms: [NodeID: CGAffineTransform] = [:]
    public private(set) var messages: [String] = []
    public private(set) var commits: [String] = []
    public private(set) var activeToolID: ToolID = .selection
    public private(set) var textEditingRequests: [(NodeID, Int?)] = []
    public private(set) var overlayInvalidations = 0
    /// Every options dialog a tool asked for, in order.
    public private(set) var optionRequests: [(tool: ToolID, point: CGPoint)] = []
    /// Whether `requestOptions` reports that a dialog was shown (a UI with dialogs) or not (the tool's default).
    public var showsOptionDialogs = false

    public init(document: Document = Document(size: CGSize(width: 1000, height: 800))) {
        self.document = document
        history = History(initial: document)
        viewport = Viewport(zoom: 1, center: CGPoint(x: 500, y: 400))
    }

    public var committedDocument: Document { history.current.document }
    public func commit(_ actionName: String) {
        liveTransforms.removeAll()
        selection.prune(to: document)
        history.record(actionName, document, selection: selection)
        commits.append(actionName)
    }
    public func revert() {
        liveTransforms.removeAll()
        document = history.current.document
        selection = history.current.selection
    }
    public func undo() { if let entry = history.undo() { document = entry.document; selection = entry.selection } }
    public func redo() { if let entry = history.redo() { document = entry.document; selection = entry.selection } }
    public func setLiveTransform(_ transform: CGAffineTransform?, for nodes: [NodeID]) {
        for id in nodes { liveTransforms[id] = transform }
    }
    public func invalidateOverlay() { overlayInvalidations += 1 }
    public func beginTextEditing(_ node: NodeID, at index: Int?) { textEditingRequests.append((node, index)) }
    public func showMessage(_ text: String) { messages.append(text) }
    public func selectTool(_ id: ToolID) { activeToolID = id }
    public func requestOptions(for tool: ToolID, at point: CGPoint) -> Bool {
        optionRequests.append((tool, point))
        return showsOptionDialogs
    }

    /// A pointer event at a document point, with the matching view location for this context's viewport.
    public func event(at point: CGPoint, modifiers: ToolModifiers = [], clickCount: Int = 1) -> ToolEvent {
        ToolEvent(location: point, viewLocation: viewport.documentToView(point, viewSize: viewSize),
                  modifiers: modifiers, clickCount: clickCount)
    }
}
