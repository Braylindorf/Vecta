// OWNER: lead (contract). One open document: its history, selection, tools and view state. Panels, menus and
// the canvas all go through this class. Keep the members below; add new ones in `EditorSession+*.swift` files.
import AppKit
import Observation
import VectaCore
import VectaIO
import VectaRender
import VectaTools

/// What the selection has in common, published for panels so they never read the document during a drag.
public struct SelectionSummary: Equatable, Sendable {
    public var count = 0
    /// Geometry bounds of the selection in document points; nil when nothing is selected.
    public var bounds: CGRect?
    /// The appearance shared by the selection (the key object's when they differ).
    public var appearance: Appearance?
    public var isMixedAppearance = false
    public var opacity: Double = 1
    public var blendMode: BlendMode = .normal
    /// The single selected node's kind, or "mixed"/"none".
    public var kind: Kind = .none
    public enum Kind: Equatable, Sendable { case none, path, group, clipGroup, text, image, mixed }
    public init() {}
}

/// What panels can ask of the open inline text editor.
@MainActor
public protocol TextEditorProxy: AnyObject {
    /// The node being edited.
    var nodeID: NodeID { get }
    /// The style at the caret or of the start of the selected range.
    var selectionStyle: CharacterStyle { get }
    var paragraphStyle: ParagraphStyle { get }
    /// Applies a change to the selected range (or to the typing style when the range is empty).
    func applyCharacterStyle(_ change: (inout CharacterStyle) -> Void)
    func applyParagraphStyle(_ change: (inout ParagraphStyle) -> Void)
    /// Ends editing and records the text change as one history step.
    func commitEditing()
}

@MainActor
@Observable
public final class EditorSession: Identifiable, ToolContext {
    public let id = UUID()

    // MARK: Document state. Not observed: tools write it on every pointer event.
    //
    // A SwiftUI `body` must never read `document` or `selection` on its own. Read `commitRevision`,
    // `selectionRevision` or `liveRevision` first (that is the dependency), then read whatever you need.

    /// The live document. During a gesture it runs ahead of history; `commit` records it.
    @ObservationIgnored public var document: Document {
        didSet {
            // The canvas tools and menu commands read ToolOptions; keep it in step with the saved document
            // setting. This must not read `oldValue`: doing so makes every in-place edit copy the document.
            if options.scaleStrokes != document.settings.scaleStrokes { options.scaleStrokes = document.settings.scaleStrokes }
            documentDidChange()
        }
    }
    @ObservationIgnored public var selection = Selection() { didSet { if selection != oldValue { selectionDidChange() } } }
    @ObservationIgnored public private(set) var history: History
    @ObservationIgnored public var viewport = Viewport() { didSet { if viewport != oldValue { viewportDidChange() } } }
    @ObservationIgnored public var viewSize = CGSize(width: 1000, height: 700)
    @ObservationIgnored public private(set) var liveTransforms: [NodeID: CGAffineTransform] = [:]
    /// Nodes the canvas should not draw (a text object under the inline editor).
    @ObservationIgnored public var hiddenNodes: Set<NodeID> = [] { didSet { requestRedraw() } }

    // MARK: Observed state

    /// Bumps on every commit, undo, redo and history-free document change. The dependency for views that show
    /// document structure (Layers, Artboards, Swatches).
    public private(set) var commitRevision = 0
    /// Bumps when the selection changes.
    public private(set) var selectionRevision = 0
    /// Bumps (at most once per display frame) while a gesture changes the document without committing.
    /// The dependency for live read-outs (X/Y/W/H while dragging).
    public private(set) var liveRevision = 0
    /// What the selection has in common. Rewritten only when its value changes.
    public private(set) var selectionSummary = SelectionSummary()
    public private(set) var zoom: Double = 1
    public private(set) var canUndo = false
    public private(set) var canRedo = false
    public private(set) var undoName: String?
    public private(set) var redoName: String?
    public private(set) var isDirty = false
    public var fileURL: URL?
    @ObservationIgnored var fileVersion: NativeFileVersion?
    public var displayName: String
    public private(set) var activeToolID: ToolID = .selection
    public var options = ToolOptions() { didSet { requestRedraw() } }
    /// The fill and stroke new objects get, shown in the toolbar wells.
    public var currentAppearance = Appearance.standard
    public var currentCharacterStyle = CharacterStyle()
    public var activeLayerID: NodeID?
    public var isolatedGroup: NodeID? { didSet { requestRedraw() } }
    /// Brief status-bar message; cleared by the UI after a few seconds.
    public var message: String?
    public var showGrid = false { didSet { requestRedraw() } }
    public var showGuides = true { didSet { requestRedraw() } }
    public var showRulers = false
    public var outlineMode = false { didSet { requestRedraw() } }
    /// View ▸ Proof Colors: show RGB content as the document's CMYK profile would print it.
    public var proofColors = false { didSet { requestRedraw() } }
    /// Where a tool asked for its options dialog (the click point), for dialogs that create or transform there.
    public var dialogAnchor: CGPoint?
    /// Which of fill or stroke the Color and Swatches panels edit.
    public var paintTarget: PaintTarget = .fill
    public enum PaintTarget: Sendable { case fill, stroke }
    /// The sheet this window should show; `DialogHost` presents it and sets this back to nil.
    public var dialog: DialogRequest?
    /// Set when the Type tool asks for the inline editor; the canvas presents it and clears the request.
    public var textEditingRequest: TextEditingRequest?
    public struct TextEditingRequest: Equatable, Sendable {
        public var node: NodeID
        public var index: Int?
    }

    /// The inline text editor while one is open. Panels route character and paragraph changes through it so
    /// they apply to the edited range; when nil they edit the selected text objects directly.
    public var activeTextEditor: (any TextEditorProxy)?

    /// Window-level state the app shell keeps for this document (menu facts, saving, panels, pointer feed).
    public let shell = SessionShell()

    // MARK: Hooks the canvas installs

    /// Asks the canvas to draw a frame.
    @ObservationIgnored public var onNeedsRedraw: (() -> Void)?
    /// Asks the canvas to rebuild the tool overlay and cursor.
    @ObservationIgnored public var onOverlayInvalidated: (() -> Void)?

    @ObservationIgnored private var tools: [ToolID: any Tool] = [:]
    @ObservationIgnored private var savedEntryID: UUID?
    @ObservationIgnored private var lastTransformCommand: EditCommand?
    @ObservationIgnored private var liveBumpPending = false
    @ObservationIgnored private var isRestoring = false
    /// The selection as it was before the action in progress began: what undoing that action restores.
    @ObservationIgnored private var selectionBeforeAction = Selection()
    @ObservationIgnored private var hasUncommittedEdits = false

    public init(document: Document, name: String = "Untitled", fileURL: URL? = nil) {
        self.document = document
        history = History(initial: document)
        displayName = name
        self.fileURL = fileURL
        savedEntryID = history.current.id
        activeLayerID = document.layers.last?.id
        options.scaleStrokes = document.settings.scaleStrokes
    }

    // MARK: Tools

    public var activeTool: any Tool { tool(for: activeToolID) }

    public func tool(for id: ToolID) -> any Tool {
        if let tool = tools[id] { return tool }
        let tool = ToolRegistry.make(id)
        tools[id] = tool
        return tool
    }

    public func selectTool(_ id: ToolID) {
        guard id != activeToolID else { return }
        activeTool.deactivate(self)
        activeToolID = id
        activeTool.activate(self)
        invalidateOverlay()
    }

    /// Commits whatever the active tool is holding (an open Pen path) before a command, save or undo runs.
    public func endPendingToolEdits() {
        if activeTool.hasPendingEdit { activeTool.finishPendingEdit(self) }
    }

    // MARK: ToolContext

    public var committedDocument: Document { history.current.document }

    public func commit(_ actionName: String) {
        liveTransforms.removeAll()
        selection.prune(to: document)
        history.updateCurrentSelection(selectionBeforeAction)
        history.record(actionName, document, selection: selection)
        selectionBeforeAction = selection
        hasUncommittedEdits = false
        didChangeHistory()
    }

    public func revert() {
        liveTransforms.removeAll()
        restore(history.current)
    }

    public func setLiveTransform(_ transform: CGAffineTransform?, for nodes: [NodeID]) {
        for id in nodes { liveTransforms[id] = transform }
        bumpLive()
        requestRedraw()
    }

    public func invalidateOverlay() { onOverlayInvalidated?(); requestRedraw() }
    public func beginTextEditing(_ node: NodeID, at index: Int?) { textEditingRequest = TextEditingRequest(node: node, index: index) }
    public func showMessage(_ text: String) { message = text }
    public func requestRedraw() { onNeedsRedraw?() }

    // MARK: Editing entry points for menus and panels

    /// Runs an undoable edit as one history step. `body` returns false to record nothing.
    @discardableResult
    public func perform(_ actionName: String, _ body: (inout Document, inout Selection) -> Bool) -> Bool {
        endPendingToolEdits()
        var doc = document, sel = selection
        guard body(&doc, &sel) else { return false }
        isRestoring = true
        document = doc; selection = sel
        isRestoring = false
        commit(actionName)
        return true
    }

    /// Applies `body` to every selected top-level node as one history step (panel edits: fill, stroke, opacity).
    @discardableResult
    public func updateSelection(_ actionName: String, _ body: (inout Node) -> Void) -> Bool {
        guard !selection.isEmpty else { return false }
        return perform(actionName) { doc, sel in
            doc.updateNodes(sel.nodes, body)
            return true
        }
    }

    /// Like `updateSelection`, but without recording history: for continuous controls (a slider being dragged).
    /// Call `commit(_:)` when the interaction ends.
    public func previewSelection(_ body: (inout Node) -> Void) {
        document.updateNodes(selection.nodes, body)
    }

    public func availability(of command: EditCommand) -> (enabled: Bool, reason: String?) {
        DocumentCommands.availability(of: command, document: document, selection: selection, environment: commandEnvironment)
    }

    /// Runs a menu or panel command as one undo step. Returns false when it did nothing.
    @discardableResult
    public func run(_ command: EditCommand) -> Bool {
        endPendingToolEdits()
        var doc = document, sel = selection
        let name = DocumentCommands.perform(command, document: &doc, selection: &sel, environment: commandEnvironment)
        guard let name else {
            if sel != selection { selection = sel; invalidateOverlay(); return true }
            return false
        }
        switch command {
        case .move, .rotate, .scale, .reflect, .shear: lastTransformCommand = command
        default: break
        }
        isRestoring = true
        document = doc; selection = sel
        isRestoring = false
        commit(name)
        return true
    }

    private var commandEnvironment: CommandEnvironment {
        CommandEnvironment(activeLayerID: activeLayerID, isolatedGroup: isolatedGroup, options: options,
                           lastTransform: lastTransformCommand)
    }

    public func undo() {
        if activeTool.hasPendingEdit { activeTool.cancel(self); revert(); return }
        guard let entry = history.undo() else { return }
        restore(entry); didChangeHistory()
    }

    public func redo() {
        endPendingToolEdits()
        guard let entry = history.redo() else { return }
        restore(entry); didChangeHistory()
    }

    public func jumpToHistory(_ index: Int) {
        endPendingToolEdits()
        restore(history.jump(to: index)); didChangeHistory()
    }

    /// Marks the current history entry as the one on disk.
    public func markSaved(url: URL?) {
        markSaved(url: url, entry: history.current.id)
    }

    /// Marks history entry `entry` (the state a background save wrote) as the one on disk. Edits made while the
    /// write ran keep the document dirty.
    public func markSaved(url: URL?, entry: UUID) {
        markSaved(url: url, entry: entry, version: url.flatMap { NativeFileVersion($0) })
    }

    func markSaved(url: URL?, entry: UUID, version: NativeFileVersion?) {
        savedEntryID = entry
        if let url { fileVersion = version; fileURL = url; displayName = url.deletingPathExtension().lastPathComponent }
        let dirty = history.current.id != entry
        if isDirty != dirty { isDirty = dirty }
    }

    // MARK: View

    public func zoom(to newZoom: Double, anchor: CGPoint? = nil) {
        var v = viewport
        v.zoom(to: newZoom, anchor: anchor ?? CGPoint(x: viewSize.width / 2, y: viewSize.height / 2), viewSize: viewSize)
        viewport = v
    }
    public func zoomToFit(_ rect: CGRect? = nil) {
        let target = rect ?? document.artboardBounds.unionIgnoringNull(.null)
        guard !target.isNull else { return }
        viewport = .fit(target, in: viewSize)
    }

    /// The frame the canvas should draw now.
    public func canvasFrame(backingScale: Double, appearance: CanvasAppearance) -> CanvasFrame {
        var frame = CanvasFrame(document: document, viewport: viewport, viewSize: viewSize, backingScale: backingScale,
                    liveTransforms: liveTransforms, hiddenNodes: hiddenNodes, overlay: activeTool.overlay(self),
                    appearance: appearance, outlineMode: outlineMode, showsGrid: showGrid, showsGuides: showGuides,
                    isolatedGroup: isolatedGroup)
        frame.proofColors = proofColors
        return frame
    }

    public func requestOptions(for tool: ToolID, at point: CGPoint) -> Bool {
        let request: DialogRequest? = switch tool {
        case .polygon: .polygonOptions
        case .star: .starOptions
        case .roundedRectangle: .roundedRectangleOptions
        case .rotate: .rotate
        case .scale: .scale
        case .reflect: .reflect
        case .shear: .shear
        default: nil
        }
        guard let request else { return false }
        dialogAnchor = point
        dialog = request
        return true
    }

    // MARK: Change tracking

    private func restore(_ entry: HistoryEntry) {
        isRestoring = true
        document = entry.document
        selection = entry.selection
        isRestoring = false
        selectionBeforeAction = selection
        hasUncommittedEdits = false
        if let isolated = isolatedGroup, !document.contains(isolated) { isolatedGroup = nil }
        if let layer = activeLayerID, document.layer(layer) == nil { activeLayerID = document.layers.last?.id }
        refreshSummary()
        bumpLive()
        invalidateOverlay()
    }

    private func didChangeHistory() {
        commitRevision += 1
        canUndo = history.canUndo; canRedo = history.canRedo
        undoName = history.undoName; redoName = history.redoName
        isDirty = history.current.id != savedEntryID
        refreshSummary()
        invalidateOverlay()
    }

    private func documentDidChange() {
        guard !isRestoring else { return }
        hasUncommittedEdits = true
        bumpLive()
        requestRedraw()
    }

    private func selectionDidChange() {
        selectionRevision += 1
        refreshSummary()
        guard !isRestoring else { return }
        if !hasUncommittedEdits { selectionBeforeAction = selection }
        invalidateOverlay()
    }

    private func viewportDidChange() {
        if zoom != viewport.zoom { zoom = viewport.zoom }
        invalidateOverlay()
    }

    /// Coalesces gesture-rate changes into one observable bump per run-loop turn.
    private func bumpLive() {
        guard !liveBumpPending else { return }
        liveBumpPending = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.liveBumpPending = false
                self.liveRevision += 1
                self.refreshSummary()
            }
        }
    }

    private func refreshSummary() {
        var summary = SelectionSummary()
        let nodes = selection.nodes.compactMap { document.node($0) }
        summary.count = nodes.count
        if !nodes.isEmpty {
            var bounds = nodes.reduce(CGRect.null) { $0.unionIgnoringNull($1.geometryBounds) }
            if let t = selection.nodes.compactMap({ liveTransforms[$0] }).first, !bounds.isNull { bounds = bounds.applying(t) }
            summary.bounds = bounds.isNull ? nil : bounds
            let key = nodes[nodes.count - 1]
            summary.appearance = key.appearance
            summary.isMixedAppearance = nodes.contains { $0.appearance != key.appearance }
            summary.opacity = key.opacity
            summary.blendMode = key.blendMode
            func kind(_ node: Node) -> SelectionSummary.Kind {
                switch node.content {
                case .path: .path
                case .group(let g): g.isClipGroup ? .clipGroup : .group
                case .text: .text
                case .image: .image
                }
            }
            let kinds = nodes.map(kind)
            summary.kind = kinds.allSatisfy { $0 == kinds[0] } ? kinds[0] : .mixed
        }
        if summary != selectionSummary { selectionSummary = summary }
    }
}
