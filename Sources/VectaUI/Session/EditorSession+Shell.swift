// What the app shell keeps per document window: menu facts (what the menus may enable, written only when an
// answer changes), save state, panel visibility, the current artboard and the unobserved pointer feed.
import AppKit
import Observation
import VectaCore
import VectaRender
import VectaTools

/// Window-level state for one document. Observed members change rarely (a menu answer flips, a save starts or
/// ends, panels hide); event-rate values (the pointer, render statistics) are not observed.
@MainActor
@Observable
public final class SessionShell {
    /// What the menus show. Rewritten only when a value changes, so a commit that changes no menu answer does
    /// not rebuild the menu bar.
    public internal(set) var menuFacts = MenuFacts()
    /// A background save of this document is running.
    public internal(set) var isSaving = false
    /// View ▸ Guides ▸ Lock Guides.
    public var guidesLocked = false
    /// Tab hides every panel; Shift-Tab hides only the dock.
    public var panelsHidden = false
    public var dockHidden = false
    /// False while the window is minimized or fully covered.
    public internal(set) var isWindowVisible = true
    /// The canvas display path and Proof Colors progress, rewritten by the canvas only when they change.
    public internal(set) var canvasColor = CanvasColorStatus()
    /// The artboard the status bar shows and Fit Artboard in Window uses (index into `document.artboards`).
    public internal(set) var currentArtboard = 0
    /// The window title, Illustrator style: "Poster @ 118% (CMYK/Preview)". Zoom changes reach it once the
    /// zoom settles, so pinching doesn't re-render the window's SwiftUI root every frame.
    public internal(set) var windowTitle = ""
    @ObservationIgnored var titleUpdate: DispatchWorkItem?
    @ObservationIgnored var titleKey = ""

    /// Bumps (at most once per run-loop turn) when the inline text editor's caret, selection or typing style
    /// changes: the dependency for panels that show `activeTextEditor?.selectionStyle`.
    public internal(set) var textEditorRevision = 0
    @ObservationIgnored private var textEditorBumpPending = false

    /// The pointer in document coordinates for AppKit readouts. Not observed: it changes on every move.
    @ObservationIgnored public let pointerFeed = PointerFeed()
    /// The last canvas frame's cost, for the Performance HUD. Not observed.
    @ObservationIgnored public internal(set) var lastRenderStats = RenderStats()
    /// What the importer reported when this document was opened; shown once when its window appears.
    @ObservationIgnored var pendingImportWarnings: [String] = []
    @ObservationIgnored var pendingWarningsName = ""
    @ObservationIgnored var factsPending = false
    @ObservationIgnored var isTracking = false
    /// The canvas showing this document, for animated zoom and ending inline text editing.
    @ObservationIgnored weak var canvas: CanvasNSView?

    public init() {}

    /// The importer's warnings and the file's name, the first time they are asked for (so they show once).
    func takeImportWarnings() -> ([String], String)? {
        guard !pendingImportWarnings.isEmpty else { return nil }
        defer { pendingImportWarnings = [] }
        return (pendingImportWarnings, pendingWarningsName)
    }

    func noteTextEditorChanged() {
        guard !textEditorBumpPending else { return }
        textEditorBumpPending = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.textEditorBumpPending = false
                self.textEditorRevision += 1
            }
        }
    }
}

/// Latest pointer position in document coordinates. Not observed by SwiftUI; AppKit readouts subscribe.
@MainActor
public final class PointerFeed {
    public private(set) var location: CGPoint?
    var onChange: (() -> Void)?
    public init() {}
    func update(_ location: CGPoint?) {
        guard location != self.location else { return }
        self.location = location
        onChange?()
    }
}

/// Everything the menu bar's enabled states depend on, captured from a session.
public struct MenuFacts: Equatable, Sendable {
    /// Why each tracked command is unavailable; absent when it is available.
    public var disabledReasons: [String: String] = [:]
    public var hasDocument = false
    public var hasSelection = false
    public var canUndo = false
    public var canRedo = false
    public var isDirty = false
    public var hasFile = false
    public var isEditingText = false
    /// At least one selected object is text.
    public var selectionHasText = false
    public var artboardCount = 0
    public var guideCount = 0
    /// The document's colour mode (File ▸ Document Color Mode, Edit ▸ Edit Colors).
    public var colorMode: DocumentColorMode = .rgb

    public init() {}

    /// Why Edit ▸ Edit Colors ▸ Convert to `mode` can't run, or nil.
    public func convertReason(to mode: DocumentColorMode) -> String? {
        guard hasDocument else { return "Open a document first." }
        return colorMode == mode ? "The document is already \(mode == .cmyk ? "CMYK" : "RGB")." : nil
    }

    /// The commands whose availability the menus show. Parameterized commands are represented by one value.
    public static let trackedCommands: [EditCommand] = [
        .delete, .duplicate, .selectAll, .deselect, .selectInverse, .selectSameFill, .selectSameStroke,
        .selectSameAppearance, .bringToFront, .bringForward, .sendBackward, .sendToBack, .group, .ungroup, .lock,
        .unlockAll, .hide, .showAll, .move(dx: 0, dy: 0, copy: false), .rotate(degrees: 0, pivot: nil, copy: false),
        .scale(x: 1, y: 1, pivot: nil, copy: false), .reflect(.vertical, pivot: nil, copy: false),
        .shear(degrees: 0, axis: .horizontal, pivot: nil, copy: false), .transformAgain, .join, .average,
        .reversePath, .outlineStroke, .offsetPath(distance: 1, join: .miter, miterLimit: 4), .simplify(tolerance: 1),
        .addAnchorPoints, .cleanUp, .makeCompoundPath, .releaseCompoundPath, .makeClippingMask, .releaseClippingMask,
        .expand, .createOutlines,
    ] + PathfinderOperation.allCases.map { .pathfinder($0) }

    /// The key a command's availability is stored under (parameters dropped).
    public static func key(_ command: EditCommand) -> String {
        switch command {
        case .move: "move"
        case .rotate: "rotate"
        case .scale: "scale"
        case .reflect: "reflect"
        case .shear: "shear"
        case .offsetPath: "offsetPath"
        case .simplify: "simplify"
        case .align: "align"
        case .distribute: "distribute"
        case .pathfinder(let op): "pathfinder." + op.rawValue
        default: String(describing: command)
        }
    }

    /// Nil when the command is available, else the reason shown as the item's help tag.
    public func reason(_ command: EditCommand) -> String? {
        guard hasDocument else { return "Open a document first." }
        return disabledReasons[Self.key(command)]
    }
    public func isEnabled(_ command: EditCommand) -> Bool { reason(command) == nil }
}

public extension EditorSession {
    /// The answers the menus show for this document right now (computed from the live document).
    func currentMenuFacts() -> MenuFacts {
        var facts = MenuFacts()
        facts.hasDocument = true
        for command in MenuFacts.trackedCommands {
            let answer = availability(of: command)
            if !answer.enabled { facts.disabledReasons[MenuFacts.key(command)] = answer.reason ?? "Not available for this selection." }
        }
        facts.hasSelection = !selection.isEmpty
        facts.canUndo = canUndo || activeTool.hasPendingEdit
        facts.canRedo = canRedo
        facts.isDirty = isDirty
        facts.hasFile = fileURL != nil
        facts.isEditingText = activeTextEditor != nil
        facts.selectionHasText = selection.nodes.contains { document.node($0)?.text != nil }
        facts.artboardCount = document.artboards.count
        facts.guideCount = document.guides.count
        facts.colorMode = colorMode
        return facts
    }

    /// The window title for a document name, zoom factor, colour mode and view mode.
    nonisolated static func windowTitle(name: String, zoom: Double, mode: DocumentColorMode, outline: Bool) -> String {
        "\(name) @ \(zoomPercent(zoom)) (\(mode == .cmyk ? "CMYK" : "RGB")/\(outline ? "Outline" : "Preview"))"
    }

    /// "118%", "6.25%", "3200%": whole percents from 10% up, two decimals below.
    nonisolated static func zoomPercent(_ zoom: Double) -> String {
        let percent = zoom * 100
        if percent >= 10 { return "\(Int(percent.rounded()))%" }
        var text = String(format: "%.2f", percent)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text + "%"
    }

    /// The title this session's window should show now.
    var currentWindowTitle: String {
        Self.windowTitle(name: displayName, zoom: zoom, mode: colorMode, outline: outlineMode)
    }

    /// Publishes the window title: now, or after the zoom settles when only the zoom changed.
    func refreshWindowTitle() {
        let title = currentWindowTitle
        guard title != shell.windowTitle else { return }
        shell.titleUpdate?.cancel()
        shell.titleUpdate = nil
        // The title with the zoom left out: when it is unchanged, only the zoom moved.
        let key = Self.windowTitle(name: displayName, zoom: 0, mode: colorMode, outline: outlineMode)
        let onlyZoom = !shell.windowTitle.isEmpty && shell.titleKey == key
        shell.titleKey = key
        guard onlyZoom else { shell.windowTitle = title; return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.shell.titleUpdate = nil
                let now = self.currentWindowTitle
                if now != self.shell.windowTitle { self.shell.windowTitle = now }
            }
        }
        shell.titleUpdate = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    /// Recomputes the menu facts now and publishes them if they changed.
    func refreshMenuFacts() {
        shell.factsPending = false
        let facts = currentMenuFacts()
        if facts != shell.menuFacts { shell.menuFacts = facts }
    }

    /// Brings stale facts up to date before a key equivalent is matched against the menus.
    func refreshMenuFactsIfPending() {
        if shell.factsPending { refreshMenuFacts() }
    }

    /// Starts keeping `shell.menuFacts` and the current artboard in step with commits, selection and history.
    /// Safe to call more than once.
    func startShellTracking() {
        guard !shell.isTracking else { return }
        shell.isTracking = true
        refreshMenuFacts()
        trackMenuInputs()
        refreshWindowTitle()
        trackTitleInputs()
        ToolPreferences.shared.adopt(self)
    }

    private func trackTitleInputs() {
        withObservationTracking {
            _ = displayName
            _ = zoom
            _ = outlineMode
            _ = commitRevision
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                refreshWindowTitle()
                trackTitleInputs()
            }
        }
    }

    private func trackMenuInputs() {
        withObservationTracking {
            _ = commitRevision
            _ = selectionRevision
            _ = canUndo
            _ = canRedo
            _ = isDirty
            _ = fileURL
            _ = activeToolID
            _ = activeTextEditor.map { ObjectIdentifier($0) }
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                scheduleMenuFactsRefresh()
                trackMenuInputs()
            }
        }
    }

    /// Coalesces refreshes to one per run-loop turn.
    func scheduleMenuFactsRefresh() {
        guard !shell.factsPending else { return }
        shell.factsPending = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.refreshMenuFactsIfPending() }
        }
    }
}
