// Rulers along the canvas's top and left edges, in the document's units, measured from the current artboard's
// top-left corner (Illustrator's artboard rulers). Dragging out of a ruler creates a guide.
//
// Performance: a ruler redraws its ticks only when its own document range changes (a vertical pan doesn't touch
// the horizontal ruler), labels draw from cached CTLines, and the pointer marker is a layer that moves without
// redrawing anything.
import AppKit
import CoreText
import VectaCore

/// Where a ruler's ticks and labels go.
struct RulerScale {
    struct Mark: Equatable {
        /// Document coordinate along the ruler.
        var position: Double
        var isMajor: Bool
        var label: String?
    }

    /// Ticks covering `lo…hi` (document points) at `pixelsPerPoint` view points per document point, labelled in
    /// `unit` relative to `origin`. Labels are at least `minLabelSpacing` view points apart.
    static func marks(from lo: Double, to hi: Double, pixelsPerPoint: Double, unit: MeasurementUnit, origin: Double,
                      minLabelSpacing: Double = 56) -> [Mark] {
        guard hi > lo, pixelsPerPoint > 0 else { return [] }
        let perUnit = unit.pointsPerUnit
        // The smallest 1-2-5 step (in units) whose labels stay apart.
        let minUnits = minLabelSpacing / pixelsPerPoint / perUnit
        var step = pow(10, floor(log10(max(minUnits, 1e-9))))
        for factor in [1.0, 2, 5, 10] where step * factor >= minUnits { step *= factor; break }
        if step < minUnits { step *= 10 }
        let subdivisions = (step / pow(10, floor(log10(step)))) == 2 ? 4 : (step / pow(10, floor(log10(step))) == 5 ? 5 : 10)
        let minor = step / Double(subdivisions)
        let minorPoints = minor * perUnit
        // Skip minor ticks that would crowd closer than 4 view points.
        let drawMinor = minorPoints * pixelsPerPoint >= 4
        let firstUnit = floor((lo - origin) / perUnit / step) * step
        var marks: [Mark] = []
        var value = firstUnit
        let limit = (hi - origin) / perUnit
        var guardCount = 0
        while value <= limit + step, guardCount < 2000 {
            let pos = origin + value * perUnit
            if pos >= lo - minorPoints && pos <= hi + minorPoints {
                marks.append(Mark(position: pos, isMajor: true, label: format(value, step: step)))
            }
            if drawMinor {
                for i in 1..<subdivisions {
                    let mp = origin + (value + minor * Double(i)) * perUnit
                    if mp >= lo && mp <= hi { marks.append(Mark(position: mp, isMajor: false, label: nil)) }
                }
            }
            value += step
            guardCount += 1
        }
        return marks
    }

    static func format(_ value: Double, step: Double) -> String {
        let v = abs(value) < step * 1e-6 ? 0 : value
        if step >= 1 { return String(Int(v.rounded())) }
        let decimals = min(4, Int(ceil(-log10(step))))
        return String(format: "%.\(decimals)f", v)
    }
}

final class RulerView: NSView {
    enum Axis { case horizontal, vertical }
    let axis: Axis
    var viewport = Viewport() { didSet { rangeMayHaveChanged() } }
    var canvasSize: CGSize = .zero { didSet { rangeMayHaveChanged() } }
    var unit: MeasurementUnit = .points { didSet { if unit != oldValue { rangeMayHaveChanged() } } }
    /// Document coordinate of the ruler's zero (the current artboard's edge).
    var origin: Double = 0 { didSet { if origin != oldValue { rangeMayHaveChanged() } } }
    /// Pointer position along the ruler, in canvas view points.
    var pointer: CGFloat? { didSet { if pointer != oldValue { movePointerMarker() } } }

    var onDragBegan: ((NSEvent) -> Void)?
    var onDragMoved: ((NSEvent) -> Void)?
    var onDragEnded: ((NSEvent) -> Void)?

    private struct Scale: Equatable { var a: Double; var b: Double; var length: CGFloat; var unit: MeasurementUnit; var origin: Double }
    private var drawnScale: Scale?
    private let marker = CALayer()
    private var labelCache: [String: CTLine] = [:]

    init(axis: Axis) {
        self.axis = axis
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.ruler)
        setAccessibilityLabel(axis == .horizontal ? "Horizontal ruler" : "Vertical ruler")
        setAccessibilityHelp("Drag into the canvas to create a guide.")
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        marker.isHidden = true
        marker.actions = ["position": NSNull(), "bounds": NSNull(), "hidden": NSNull(), "backgroundColor": NSNull()]
        marker.zPosition = 1
        layer?.addSublayer(marker)
        updateMarkerColor()
    }
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateMarkerColor()
        labelCache.removeAll()
        drawnScale = nil
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        if marker.superlayer == nil { layer?.addSublayer(marker) }
        rangeMayHaveChanged()
        movePointerMarker()
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: axis == .horizontal ? NSCursor.frameResize(position: .top, directions: .all)
                                                          : NSCursor.frameResize(position: .right, directions: .all))
    }

    override func mouseDown(with event: NSEvent) { onDragBegan?(event) }
    override func mouseDragged(with event: NSEvent) { onDragMoved?(event) }
    override func mouseUp(with event: NSEvent) { onDragEnded?(event) }

    private var length: CGFloat { axis == .horizontal ? bounds.width : bounds.height }
    private var currentScale: Scale {
        Scale(a: docCoordinate(0), b: docCoordinate(length), length: length, unit: unit, origin: origin)
    }

    private func rangeMayHaveChanged() {
        if currentScale != drawnScale { needsDisplay = true }
    }

    private func updateMarkerColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance { marker.backgroundColor = CanvasStyle.rulerPointer.cgColor }
    }

    private func movePointerMarker() {
        guard let p = pointer else { marker.isHidden = true; return }
        let x = p.rounded()
        marker.frame = axis == .horizontal ? CGRect(x: x, y: 0, width: 1, height: bounds.height)
                                           : CGRect(x: 0, y: x, width: bounds.width, height: 1)
        marker.isHidden = false
    }

    private func label(_ text: String) -> CTLine {
        if let l = labelCache[text] { return l }
        if labelCache.count > 512 { labelCache.removeAll() }
        let attrs: [NSAttributedString.Key: Any] = [.font: CanvasStyle.rulerFont, .foregroundColor: CanvasStyle.rulerTick]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
        labelCache[text] = line
        return line
    }

    private func docCoordinate(_ v: CGFloat) -> Double {
        let p = axis == .horizontal ? CGPoint(x: v, y: canvasSize.height / 2) : CGPoint(x: canvasSize.width / 2, y: v)
        let d = viewport.viewToDocument(p, viewSize: canvasSize)
        return Double(axis == .horizontal ? d.x : d.y)
    }

    private func viewCoordinate(_ doc: Double) -> CGFloat {
        let p = axis == .horizontal ? CGPoint(x: doc, y: viewport.center.y) : CGPoint(x: viewport.center.x, y: doc)
        let v = viewport.documentToView(p, viewSize: canvasSize)
        return axis == .horizontal ? v.x : v.y
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let cg = NSGraphicsContext.current?.cgContext else { return }
        drawnScale = currentScale
        cg.setFillColor(CanvasStyle.rulerBackground.cgColor)
        cg.fill(bounds)
        let thick = axis == .horizontal ? bounds.height : bounds.width
        let a = docCoordinate(0), b = docCoordinate(length)
        let marks = RulerScale.marks(from: min(a, b), to: max(a, b), pixelsPerPoint: viewport.zoom, unit: unit, origin: origin)
        let ticks = CGMutablePath()
        var labels: [(CTLine, CGFloat)] = []
        for m in marks {
            let pos = viewCoordinate(m.position).rounded() + 0.5
            let tick = m.isMajor ? thick : thick * 0.3
            if axis == .horizontal {
                ticks.move(to: CGPoint(x: pos, y: thick)); ticks.addLine(to: CGPoint(x: pos, y: thick - tick))
            } else {
                ticks.move(to: CGPoint(x: thick, y: pos)); ticks.addLine(to: CGPoint(x: thick - tick, y: pos))
            }
            if let text = m.label { labels.append((label(text), pos)) }
        }
        cg.setStrokeColor(CanvasStyle.rulerTick.cgColor)
        cg.setLineWidth(1)
        cg.addPath(ticks)
        cg.strokePath()
        let ascent = CanvasStyle.rulerFont.ascender
        for (line, pos) in labels {
            cg.saveGState()
            if axis == .horizontal {
                cg.translateBy(x: pos + 2, y: 1 + ascent)
            } else {
                // Rotated a quarter turn, reading bottom to top like Illustrator's vertical ruler.
                cg.translateBy(x: 1 + ascent, y: pos - 2)
                cg.rotate(by: -.pi / 2)
            }
            cg.scaleBy(x: 1, y: -1)
            cg.textPosition = .zero
            CTLineDraw(line, cg)
            cg.restoreGState()
        }
        cg.setStrokeColor(CanvasStyle.rulerEdge.cgColor)
        if axis == .horizontal { cg.move(to: CGPoint(x: 0, y: thick - 0.5)); cg.addLine(to: CGPoint(x: bounds.width, y: thick - 0.5)) }
        else { cg.move(to: CGPoint(x: thick - 0.5, y: 0)); cg.addLine(to: CGPoint(x: thick - 0.5, y: bounds.height)) }
        cg.strokePath()
    }
}
