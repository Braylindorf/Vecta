// The canvas: a Metal-layer AppKit view that hosts `CanvasRenderer`, turns pointer, tablet, key and gesture input
// into tool events (CanvasNSView+Input.swift), and draws frames only when something changed.
//
// Frame pacing: a request marks the view dirty and starts a display link; each refresh draws one frame if dirty
// (or while the renderer asks for another), then the link stops. An idle, hidden or covered window draws nothing.
// Nothing here writes observed session state per pointer event: the pointer goes to `shell.pointerFeed`.
import AppKit
import Observation
import QuartzCore
import VectaCore
import VectaRender
import VectaTools

public final class CanvasNSView: NSView {
    public let session: EditorSession
    private(set) var renderer: CanvasRenderer?
    var metalLayer: CAMetalLayer? { layer as? CAMetalLayer }
    /// Rulers and the HUD live in the container.
    weak var container: CanvasContainerView?

    // Frame pacing
    private var needsFrame = true
    private var displayLinkRef: CADisplayLink?
    private var windowVisible = false
    private var appearanceCache: CanvasAppearance?
    /// Frames drawn, for the Performance HUD's rate.
    private(set) var framesDrawn = 0
    /// Why the renderer could not be created, for the Performance HUD.
    private var startFailure: String?
    /// Why the canvas is not drawing (the renderer couldn't start, or the last frame failed), or nil.
    var renderFailure: String? { startFailure ?? renderer?.lastFailure }

    // View animation (Aurora ease-out; reduced motion jumps)
    private var animation: (from: Viewport, to: Viewport, start: CFTimeInterval, duration: Double)?

    // Input state (see CanvasNSView+Input.swift)
    var keyMonitor: Any?
    var pressMonitor: Any?
    var spaceHeld = false
    var panAnchor: CGPoint?
    var mouseIsDown = false
    /// The tool that received mouse-down gets the rest of the gesture even if modifiers change.
    var dragTool: (any Tool)?
    /// Selection while ⌘ is held with another tool (not when it's already a selection tool).
    var commandTool: ToolID?
    var guideDrag: (id: NodeID, axis: Guide.Axis)?
    /// A guide being dragged out of a ruler, drawn as overlay until dropped.
    var pendingGuide: (axis: Guide.Axis, position: Double)?
    var pointer: CGPoint?
    var observers: [any NSObjectProtocol] = []
    private var didInitialFit = false
    private var isAttached = false

    /// Keeps keyboard focus on the canvas when nothing the user chose holds it.
    lazy var keyFocus = CanvasKeyFocus(canvas: self) { [weak self] in self?.textEditor?.view ?? self }
    /// The open inline text editor.
    var textEditor: InlineTextEditor?

    override public var isFlipped: Bool { true }
    override public var acceptsFirstResponder: Bool { true }
    override public func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override public var isOpaque: Bool { true }
    override public var wantsUpdateLayer: Bool { true }

    public init(session: EditorSession) {
        self.session = session
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layerContentsPlacement = .topLeft
        do {
            let r = try CanvasRenderer()
            renderer = r
            if let metalLayer { r.configure(metalLayer) }
            // Background work (finer geometry after a zoom) finished: draw the better frame.
            r.onFrameAvailable = { [weak self] in self?.setNeedsRedraw() }
        } catch {
            let reason = (error as? RenderError)?.description ?? "The canvas couldn't start Metal."
            startFailure = reason
            session.showMessage(reason)
        }
        registerForDraggedTypes(CanvasDrop.acceptedTypes)
        setAccessibilityElement(true)
        setAccessibilityRole(.layoutArea)
        setAccessibilityLabel("Canvas")
        attach()
    }
    required init?(coder: NSCoder) { nil }

    override public func makeBackingLayer() -> CALayer {
        let layer = CAMetalLayer()
        layer.needsDisplayOnBoundsChange = false
        layer.maximumDrawableCount = 3
        return layer
    }

    // MARK: Session hookup

    private func attach() {
        isAttached = true
        session.shell.canvas = self
        session.onNeedsRedraw = { [weak self] in self?.setNeedsRedraw() }
        session.onOverlayInvalidated = { [weak self] in self?.overlayInvalidated() }
        observe { [weak self] in _ = self?.session.textEditingRequest } changed: { [weak self] in self?.syncTextEditor() }
        observe { [weak self] in _ = self?.session.activeToolID } changed: { [weak self] in self?.toolChanged() }
        observe { _ = ShellModel.shared.showsPerformanceHUD } changed: { [weak self] in self?.container?.syncHUD() }
        observe { [weak self] in _ = self?.session.shell.guidesLocked } changed: { [weak self] in self?.updateCursor() }
    }

    /// The window is closing: stop drawing and drop the hooks so the session doesn't keep this view alive.
    func detachFromSession() {
        guard isAttached else { return }
        isAttached = false
        endTextEditing()
        stopDisplayLink()
        if session.shell.canvas === self { session.shell.canvas = nil }
        session.onNeedsRedraw = nil
        session.onOverlayInvalidated = nil
        renderer?.onFrameAvailable = nil
        renderer?.purgeCaches()
    }

    /// Re-runs `changed` every time something read in `read` changes (Observation, no SwiftUI).
    private func observe(_ read: @escaping @MainActor () -> Void, changed: @escaping @MainActor () -> Void) {
        withObservationTracking { read() } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, isAttached else { return }
                changed()
                observe(read, changed: changed)
            }
        }
    }

    private func toolChanged() {
        if textEditor != nil, session.activeToolID != .type { endTextEditing() }
        ShellModel.shared.noteToolChosen(session.activeToolID)
        commandTool = nil
        updateCommandTool(NSEvent.modifierFlags)
        updateCursor()
        setNeedsRedraw()
    }

    /// Selection, viewport or tool state changed: the overlay, rulers, cursor and editor follow.
    func overlayInvalidated() {
        container?.syncRulers()
        textEditor?.updateLayout()
        session.updateCurrentArtboardFromView()
        if pointer != nil { updateCursor() }
        setNeedsRedraw()
    }

    // MARK: Window and size

    override public func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        guard let w = window else {
            keyFocus.detach()
            removeMonitors()
            setWindowVisible(false)
            return
        }
        let nc = NotificationCenter.default
        for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                     NSWindow.didDeminiaturizeNotification] {
            observers.append(nc.addObserver(forName: name, object: w, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.windowVisibilityChanged() }
            })
        }
        observers.append(nc.addObserver(forName: NSWindow.didChangeScreenNotification, object: w, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncDrawableSize() }
        })
        observers.append(nc.addObserver(forName: NSWindow.didResignKeyNotification, object: w, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.windowResignedKey() }
        })
        installMonitors()
        keyFocus.attach(to: w)
        windowVisibilityChanged()
        syncDrawableSize()
    }

    private func windowVisibilityChanged() {
        guard let w = window else { return }
        // Diagnostics: VECTA_DRAW_OCCLUDED=1 keeps drawing while another app covers the window, so a scripted
        // walkthrough can capture the canvas without being frontmost.
        let forced = ProcessInfo.processInfo.environment["VECTA_DRAW_OCCLUDED"] == "1"
        setWindowVisible((forced || w.occlusionState.contains(.visible)) && !w.isMiniaturized)
    }

    private func setWindowVisible(_ visible: Bool) {
        guard visible != windowVisible else { return }
        windowVisible = visible
        if session.shell.isWindowVisible != visible { session.shell.isWindowVisible = visible }
        container?.hud?.setActive(visible && ShellModel.shared.showsPerformanceHUD)
        if visible {
            needsFrame = true
            startDisplayLink()
        } else {
            stopDisplayLink()
            clearPointer()
        }
    }

    override public func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        syncDrawableSize()
    }

    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        appearanceCache = nil
        setNeedsRedraw()
    }

    override public func layout() {
        super.layout()
        guard bounds.width > 1, bounds.height > 1 else { return }
        syncDrawableSize()
        if !didInitialFit {
            didInitialFit = true
            let boards = session.document.artboardBounds
            session.viewport = .fit(boards.isNull ? session.document.artworkBounds : boards, in: bounds.size)
            session.updateCurrentArtboardFromView()
        }
        textEditor?.updateLayout()
        container?.syncRulers()
        // Draw now so a live resize shows the new size in the same display update.
        if windowVisible { drawFrame() }
    }

    /// Matches the drawable to the view's size and the screen's scale.
    func syncDrawableSize() {
        guard let metalLayer else { return }
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        if session.viewSize != bounds.size { session.viewSize = bounds.size }
        if metalLayer.contentsScale != scale { metalLayer.contentsScale = scale }
        let size = CGSize(width: max((bounds.width * scale).rounded(), 1), height: max((bounds.height * scale).rounded(), 1))
        if metalLayer.drawableSize != size { metalLayer.drawableSize = size }
        setNeedsRedraw()
    }

    // MARK: Drawing

    /// Asks for a frame at the next display refresh. Many requests in one refresh draw once.
    public func setNeedsRedraw() {
        needsFrame = true
        if windowVisible { startDisplayLink() }
    }

    private func startDisplayLink() {
        guard displayLinkRef == nil, window != nil else { return }
        let link = displayLink(target: self, selector: #selector(displayRefresh(_:)))
        link.add(to: .main, forMode: .common)
        displayLinkRef = link
    }

    private func stopDisplayLink() {
        displayLinkRef?.invalidate()
        displayLinkRef = nil
    }

    @objc private func displayRefresh(_ link: CADisplayLink) {
        if animation != nil { stepAnimation() }
        if needsFrame || renderer?.needsAnotherFrame == true {
            drawFrame()
        } else if animation == nil {
            stopDisplayLink()
        }
    }

    /// The colours the renderer uses for this view's light or dark appearance.
    private var canvasAppearance: CanvasAppearance {
        if let appearanceCache { return appearanceCache }
        let a = CanvasStyle.canvasAppearance(for: effectiveAppearance)
        appearanceCache = a
        return a
    }

    /// What the renderer draws now: the session's frame with the overlay of the tool under the pointer.
    func makeFrame(backingScale: Double) -> CanvasFrame {
        var frame = session.canvasFrame(backingScale: backingScale, appearance: canvasAppearance)
        let tool = effectiveToolID
        if tool != session.activeToolID { frame.overlay = session.tool(for: tool).overlay(session) }
        if let g = pendingGuide {
            frame.overlay.append(guideLine(g.axis, g.position))
        }
        return frame
    }

    private func guideLine(_ axis: Guide.Axis, _ position: Double) -> OverlayItem {
        let visible = session.viewport.visibleRect(viewSize: bounds.size)
        switch axis {
        case .horizontal:
            return .line(from: CGPoint(x: visible.minX, y: position), to: CGPoint(x: visible.maxX, y: position), OverlayStyle(.guide))
        case .vertical:
            return .line(from: CGPoint(x: position, y: visible.minY), to: CGPoint(x: position, y: visible.maxY), OverlayStyle(.guide))
        }
    }

    func drawFrame() {
        guard let renderer, let metalLayer, window != nil, bounds.width > 1, bounds.height > 1 else { return }
        needsFrame = false
        let stats = renderer.render(makeFrame(backingScale: metalLayer.contentsScale), to: metalLayer)
        session.shell.lastRenderStats = stats
        let colorStatus = CanvasColorStatus(route: renderer.presentation?.route, proof: renderer.proofState)
        if colorStatus != session.shell.canvasColor { session.shell.canvasColor = colorStatus }
        framesDrawn &+= 1
    }

    // MARK: Viewport animation

    /// Moves the view to `target` over Aurora's medium duration (instantly with reduced motion).
    func animateViewport(to target: Viewport) {
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        guard !reduce, windowVisible, session.viewport != target else {
            animation = nil
            session.viewport = target
            return
        }
        animation = (session.viewport, target, CACurrentMediaTime(), Theme.dur2)
        startDisplayLink()
    }

    func stopAnimation() { animation = nil }

    private func stepAnimation() {
        guard let a = animation else { return }
        let t = min((CACurrentMediaTime() - a.start) / a.duration, 1)
        let k = AuroraEase.value(at: t)
        var v = a.to
        // Zoom interpolates in log space so each frame scales by the same ratio.
        v.zoom = exp(log(a.from.zoom) + (log(a.to.zoom) - log(a.from.zoom)) * k)
        v.center = CGPoint(x: a.from.center.x + (a.to.center.x - a.from.center.x) * k,
                           y: a.from.center.y + (a.to.center.y - a.from.center.y) * k)
        if t >= 1 { v = a.to; animation = nil }
        session.viewport = v
    }

    // MARK: Inline text editing

    /// Opens the editor the Type tool asked for (and clears the request).
    func syncTextEditor() {
        guard let request = session.textEditingRequest else { return }
        session.textEditingRequest = nil
        if let editor = textEditor {
            if editor.nodeID == request.node { editor.placeCaret(request.index); return }
            endTextEditing()
        }
        guard session.document.node(request.node)?.text != nil else { return }
        textEditor = InlineTextEditor(session: session, nodeID: request.node, caret: request.index, host: self) { [weak self] editor in
            guard let self, textEditor === editor else { return }
            textEditor = nil
            if window?.firstResponder == nil || window?.firstResponder === window { window?.makeFirstResponder(self) }
        }
    }

    /// Ends inline editing, committing the text as one history step.
    func endTextEditing() {
        textEditor?.commitEditing()
    }
}
