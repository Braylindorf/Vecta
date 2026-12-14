// View ▸ Performance HUD: a small readout in the canvas's top-right corner with the canvas frame rate, the last
// frame's CPU time, draw calls, visible objects, triangles, the app's memory footprint and whether the last frame
// drew. When the renderer reports a failure, its reason shows under the numbers.
//
// It costs nothing while hidden (no timer). While shown it samples twice a second; numbers change in place in a
// fixed-width box so nothing shifts. An idle canvas shows "idle" rather than a stale rate.
import AppKit
import Darwin
import VectaRender

final class PerformanceHUDView: NSView {
    struct Reading: Equatable {
        var fps: Int
        var frameMilliseconds: Double
        var drawCalls: Int
        var visibleNodes: Int
        var triangles: Int
        var footprintMB: Double
        /// Why the canvas is not drawing, or nil.
        var failure: String?
    }

    /// What the canvas reports: the latest frame's statistics, frames drawn so far, and any render failure.
    struct Sample {
        var stats: RenderStats
        var frames: Int
        var failure: String?
    }

    private static let rowHeight: CGFloat = 17
    private static let rows = 7
    static let width: CGFloat = 220
    /// The size without a failure message.
    static let baseSize = CGSize(width: width, height: CGFloat(rows) * rowHeight + 2 * Theme.space2)
    var source: (() -> Sample)?
    /// Called when the preferred size changes (a failure message appears or clears).
    var onResize: (() -> Void)?
    /// The size the HUD needs for its current reading.
    private(set) var preferredSize = baseSize
    private var timer: Timer?
    private var reading: Reading?
    private var lastFrames = 0
    private var lastSample = CACurrentMediaTime()

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Performance")
    }
    required init?(coder: NSCoder) { nil }

    func setActive(_ on: Bool) {
        guard on != (timer != nil) else { return }
        if on {
            lastFrames = source?().frames ?? 0
            lastSample = CACurrentMediaTime()
            let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.sample() } }
            t.tolerance = 0.1
            RunLoop.main.add(t, forMode: .common)
            timer = t
            sample()
        } else {
            timer?.invalidate()
            timer = nil
        }
    }

    private func sample() {
        guard let sample = source?() else { return }
        let now = CACurrentMediaTime()
        let fps = Int((Double(sample.frames - lastFrames) / max(now - lastSample, 0.001)).rounded())
        lastFrames = sample.frames
        lastSample = now
        let stats = sample.stats
        let r = Reading(fps: fps, frameMilliseconds: stats.cpuMilliseconds, drawCalls: stats.drawCalls,
                        visibleNodes: stats.visibleNodes, triangles: stats.triangles, footprintMB: Self.footprintMB(),
                        failure: sample.failure)
        guard r != reading else { return }
        let failureChanged = r.failure != reading?.failure
        reading = r
        if failureChanged {
            preferredSize = Self.size(for: r.failure)
            onResize?()
        }
        needsDisplay = true
        var spoken = lines(r).map { "\($0.0) \($0.1)" }
        if let failure = r.failure { spoken.append(failure) }
        setAccessibilityValue(spoken.joined(separator: ", "))
    }

    private static var failureAttributes: [NSAttributedString.Key: Any] {
        [.font: Theme.NS.textLabel, .foregroundColor: Theme.NS.danger]
    }

    /// The failure text's box inside the HUD.
    private static func failureRect(_ failure: String, width: CGFloat) -> CGRect {
        let inner = width - 2 * Theme.space2 - 4
        let measured = NSAttributedString(string: failure, attributes: failureAttributes)
            .boundingRect(with: CGSize(width: inner, height: 400), options: [.usesLineFragmentOrigin, .usesFontLeading])
        return CGRect(x: Theme.space2 + 2, y: Theme.space2 + CGFloat(rows) * rowHeight + Theme.space1,
                      width: inner, height: min(ceil(measured.height), 120))
    }

    static func size(for failure: String?) -> CGSize {
        guard let failure, !failure.isEmpty else { return baseSize }
        let r = failureRect(failure, width: width)
        return CGSize(width: width, height: r.maxY + Theme.space2)
    }

    static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }

    private func lines(_ r: Reading) -> [(String, String)] {
        let memory = r.footprintMB >= 1024 ? String(format: "%.2f GB", r.footprintMB / 1024) : String(format: "%.0f MB", r.footprintMB)
        return [
            ("Canvas", r.fps == 0 ? "idle" : "\(r.fps) fps"),
            ("Last frame (CPU)", String(format: "%.1f ms", r.frameMilliseconds)),
            ("Draw calls", "\(r.drawCalls)"),
            ("Visible objects", "\(r.visibleNodes)"),
            ("Triangles", "\(r.triangles)"),
            ("Memory", memory),
            ("Last frame", r.failure == nil ? "drawn" : "failed"),
        ]
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let r = reading else { return }
        let box = bounds.insetBy(dx: 0.5, dy: 0.5)
        let shape = NSBezierPath(roundedRect: box, xRadius: Theme.radius, yRadius: Theme.radius)
        Theme.NS.surface.withAlphaComponent(0.94).setFill()
        shape.fill()
        Theme.NS.line.setStroke()
        shape.lineWidth = 1
        shape.stroke()
        let pad = Theme.space2
        let label: [NSAttributedString.Key: Any] = [.font: Theme.NS.textLabel, .foregroundColor: Theme.NS.muted]
        let value: [NSAttributedString.Key: Any] = [.font: Theme.NS.textData, .foregroundColor: Theme.NS.fg]
        for (i, (name, text)) in lines(r).enumerated() {
            let y = pad + CGFloat(i) * Self.rowHeight
            NSAttributedString(string: name, attributes: label).draw(at: CGPoint(x: pad + 2, y: y))
            let v = NSAttributedString(string: text, attributes: value)
            v.draw(at: CGPoint(x: bounds.width - pad - 2 - v.size().width, y: y))
        }
        if let failure = r.failure {
            NSAttributedString(string: failure, attributes: Self.failureAttributes)
                .draw(with: Self.failureRect(failure, width: bounds.width), options: [.usesLineFragmentOrigin, .usesFontLeading,
                                                                                      .truncatesLastVisibleLine])
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}
