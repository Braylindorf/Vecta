// The SwiftUI wrapper for the canvas plus its rulers and Performance HUD. The container lays out the optional
// rulers around the Metal canvas and turns ruler drags into guides. Everything here follows Observation and the
// canvas's hooks, never a SwiftUI body, so panning re-renders no SwiftUI view.
import AppKit
import Observation
import SwiftUI
import VectaCore
import VectaRender

public struct CanvasView: NSViewRepresentable {
    let session: EditorSession
    public init(session: EditorSession) { self.session = session }

    public func makeNSView(context: Context) -> CanvasContainerView { CanvasContainerView(session: session) }
    public func updateNSView(_ view: CanvasContainerView, context: Context) {}
}

public final class CanvasContainerView: NSView {
    let session: EditorSession
    let canvas: CanvasNSView
    private let topRuler = RulerView(axis: .horizontal)
    private let leftRuler = RulerView(axis: .vertical)
    private let corner = NSView()
    private var rulersVisible = false
    private(set) var hud: PerformanceHUDView?
    private var isObserving = true

    override public var isFlipped: Bool { true }

    init(session: EditorSession) {
        self.session = session
        canvas = CanvasNSView(session: session)
        super.init(frame: .zero)
        canvas.container = self
        addSubview(canvas)
        for r in [topRuler, leftRuler] {
            r.isHidden = true
            addSubview(r)
            r.onDragBegan = { [weak self, weak r] e in if let r { self?.guideDrag(r, e, ended: false) } }
            r.onDragMoved = { [weak self, weak r] e in if let r { self?.guideDrag(r, e, ended: false) } }
            r.onDragEnded = { [weak self, weak r] e in if let r { self?.guideDrag(r, e, ended: true) } }
        }
        corner.wantsLayer = true
        corner.isHidden = true
        addSubview(corner)
        setRulersVisible(session.showRulers)
        observeRulers()
    }
    required init?(coder: NSCoder) { nil }

    override public func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        isObserving = window != nil
        if window != nil { observeRulers(); syncHUD() } else { hud?.setActive(false) }
    }

    private func observeRulers() {
        withObservationTracking {
            _ = session.showRulers
            _ = session.commitRevision
            _ = session.shell.currentArtboard
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, isObserving else { return }
                setRulersVisible(session.showRulers)
                syncRulers()
                observeRulers()
            }
        }
    }

    func setRulersVisible(_ visible: Bool) {
        guard visible != rulersVisible else { return }
        rulersVisible = visible
        topRuler.isHidden = !visible
        leftRuler.isHidden = !visible
        corner.isHidden = !visible
        needsLayout = true
    }

    override public func layout() {
        super.layout()
        let t = rulersVisible ? CanvasStyle.rulerThickness : 0
        canvas.frame = NSRect(x: t, y: t, width: max(bounds.width - t, 1), height: max(bounds.height - t, 1))
        topRuler.frame = NSRect(x: t, y: 0, width: canvas.frame.width, height: t)
        leftRuler.frame = NSRect(x: 0, y: t, width: t, height: canvas.frame.height)
        corner.frame = NSRect(x: 0, y: 0, width: t, height: t)
        effectiveAppearance.performAsCurrentDrawingAppearance { corner.layer?.backgroundColor = CanvasStyle.rulerBackground.cgColor }
        layoutHUD()
        syncRulers()
    }

    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance { corner.layer?.backgroundColor = CanvasStyle.rulerBackground.cgColor }
    }

    /// Rulers follow the view (called on every viewport change; a ruler redraws only when its range changes).
    func syncRulers() {
        guard rulersVisible else { return }
        let doc = session.document
        let origin = session.currentArtboardFrame?.origin ?? .zero
        topRuler.unit = doc.settings.units
        leftRuler.unit = doc.settings.units
        topRuler.origin = Double(origin.x)
        leftRuler.origin = Double(origin.y)
        for r in [topRuler, leftRuler] {
            r.canvasSize = canvas.bounds.size
            r.viewport = session.viewport
        }
    }

    func updateRulerPointer(_ p: CGPoint?) {
        guard rulersVisible else { return }
        topRuler.pointer = p?.x
        leftRuler.pointer = p?.y
    }

    /// A drag out of a ruler previews a guide; releasing it over the canvas adds it (one history step).
    private func guideDrag(_ ruler: RulerView, _ e: NSEvent, ended: Bool) {
        let axis: Guide.Axis = ruler.axis == .horizontal ? .horizontal : .vertical
        let p = canvas.convert(e.locationInWindow, from: nil)
        let position = canvas.guidePosition(axis, atView: p)
        let inside = canvas.bounds.contains(p)
        if ended {
            canvas.pendingGuide = nil
            if inside {
                session.showGuides = true
                session.addGuide(axis, at: position)
            }
        } else {
            canvas.pendingGuide = inside ? (axis, position) : nil
        }
        canvas.setNeedsRedraw()
    }

    // MARK: Performance HUD

    func syncHUD() {
        let wanted = ShellModel.shared.showsPerformanceHUD && window != nil
        if wanted, hud == nil {
            let h = PerformanceHUDView(frame: CGRect(origin: .zero, size: PerformanceHUDView.baseSize))
            h.source = { [weak self] in
                guard let self else { return PerformanceHUDView.Sample(stats: RenderStats(), frames: 0, failure: nil) }
                return PerformanceHUDView.Sample(stats: session.shell.lastRenderStats, frames: canvas.framesDrawn,
                                                 failure: canvas.renderFailure)
            }
            h.onResize = { [weak self] in self?.layoutHUD() }
            addSubview(h)
            hud = h
            layoutHUD()
            h.setActive(session.shell.isWindowVisible)
        } else if !wanted, let h = hud {
            h.setActive(false)
            h.removeFromSuperview()
            hud = nil
        }
    }

    private func layoutHUD() {
        guard let h = hud else { return }
        let m = Theme.space2
        let size = h.preferredSize
        h.frame = CGRect(x: canvas.frame.maxX - size.width - m, y: canvas.frame.minY + m, width: size.width, height: size.height)
    }
}
