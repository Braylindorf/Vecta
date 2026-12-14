// Canvas chrome as GPU draws: artboards, grid, guides and every overlay item, at a constant screen size with
// axis-aligned lines snapped to device pixels. QuartzCanvas is the visual specification.
import CoreGraphics
import CoreText
import Foundation
import Metal
import VectaCore

/// One chrome draw, in device pixels, in paint order.
enum ChromeCommand {
    /// Constant-width lines. `extend` squares off the ends so polylines have no gaps at their joints.
    case lines(color: SIMD4<Float>, width: Float, extend: Bool, points: [PathPoint])
    /// A filled region (stencil fill, non-zero).
    case fill(color: SIMD4<Float>, points: [PathPoint], bounds: CGRect)
    case handles([HandleInstance])
    case label(LabelCache.Entry, origin: CGPoint)
}

/// Builds chrome commands for a frame.
struct ChromeBuilder {
    let frame: CanvasFrame
    let tint: (RGBAColor, Bool) throws -> RGBAColor
    let labels: LabelCache
    /// The canvas colour space (labels are drawn in it).
    let space: CGColorSpace
    /// Device pixels per view point.
    let scale: Double
    /// View points → device pixels for document points.
    let toDevice: CGAffineTransform
    let deviceSize: CGSize
    private(set) var commands: [ChromeCommand] = []
    /// Lines or handles still being merged; flushed into `commands` when the next kind of draw starts.
    private var pendingLines: (color: SIMD4<Float>, width: Float, extend: Bool, points: [PathPoint])?
    private var pendingHandles: [HandleInstance] = []

    init(frame: CanvasFrame, labels: LabelCache, space: CGColorSpace, deviceSize: CGSize, tint: @escaping (RGBAColor, Bool) throws -> RGBAColor) {
        self.tint = tint
        self.frame = frame
        self.labels = labels
        self.space = space
        self.deviceSize = deviceSize
        scale = frame.backingScale
        toDevice = frame.viewport.transform(viewSize: frame.viewSize).concatenating(CGAffineTransform(scaleX: frame.backingScale, y: frame.backingScale))
    }

    /// Device-pixel rectangles of the artboards, snapped to whole pixels so fills and borders are crisp.
    static func artboardRects(_ frame: CanvasFrame) -> [(CGRect, RGBAColor)] {
        let t = frame.viewport.transform(viewSize: frame.viewSize).concatenating(CGAffineTransform(scaleX: frame.backingScale, y: frame.backingScale))
        return frame.document.artboards.map { board in
            let r = board.frame.applying(t)
            let x0 = r.minX.rounded(), y0 = r.minY.rounded(), x1 = r.maxX.rounded(), y1 = r.maxY.rounded()
            return (CGRect(x: x0, y: y0, width: max(x1 - x0, 1), height: max(y1 - y0, 1)), board.background ?? .white)
        }
    }

    // MARK: Building

    mutating func build() throws {
        let look = frame.appearance
        let px = max(1, scale.rounded())
        for (rect, _) in Self.artboardRects(frame) {
            // QuartzCanvas strokes the board inset by -½ pt: a 1 pt band just outside its edge.
            strokeRect(rect.insetBy(dx: -px / 2, dy: -px / 2), width: px, color: look.artboardBorder.premultiplied(), snap: false)
        }
        if frame.showsArtboardLabels {
            for (board, (rect, _)) in zip(frame.document.artboards, Self.artboardRects(frame)) where !board.name.isEmpty {
                label(board.name, viewTopLeft: CGPoint(x: rect.minX / scale, y: rect.minY / scale - 16), color: look.artboardLabel)
            }
        }
        if frame.showsGuides {
            let color = look.guide.premultiplied()
            let viewTransform = frame.viewport.transform(viewSize: frame.viewSize)
            for guide in frame.document.guides {
                // Same placement as QuartzCanvas: the centre of the view point the guide falls in.
                let v = CGPoint(x: guide.position, y: guide.position).applying(viewTransform)
                let p = CGPoint(x: (v.x.rounded() + 0.5) * scale, y: (v.y.rounded() + 0.5) * scale)
                if guide.axis == .vertical {
                    line(CGPoint(x: p.x, y: 0), CGPoint(x: p.x, y: deviceSize.height), width: px, color: color, snap: true)
                } else {
                    line(CGPoint(x: 0, y: p.y), CGPoint(x: deviceSize.width, y: p.y), width: px, color: color, snap: true)
                }
            }
        }
        for item in frame.overlay { try overlay(item) }
        flush()
    }

    private mutating func flush() {
        if let p = pendingLines { commands.append(.lines(color: p.color, width: p.width, extend: p.extend, points: p.points)) }
        pendingLines = nil
        if !pendingHandles.isEmpty { commands.append(.handles(pendingHandles)) }
        pendingHandles.removeAll()
    }

    /// The grid as one batch of crisp device-pixel lines across the whole canvas, drawn behind the artwork
    /// over artboards and pasteboard alike. Lines closer than 8 view points double their spacing.
    static func gridLines(_ frame: CanvasFrame, color: RGBAColor, deviceSize: CGSize) -> (color: SIMD4<Float>, width: Float, points: [PathPoint])? {
        let settings = frame.document.settings
        var step = settings.gridSpacing / Double(max(settings.gridSubdivisions, 1))
        guard step > 0, step.isFinite, frame.viewport.zoom > 0 else { return nil }
        while step * frame.viewport.zoom < 8 { step *= 2 }
        let scale = frame.backingScale
        let visible = frame.viewport.visibleRect(viewSize: frame.viewSize)
        let width = max(1, (0.5 * scale).rounded())
        let viewTransform = frame.viewport.transform(viewSize: frame.viewSize)
        var points: [PathPoint] = []
        func add(_ a: CGPoint, _ b: CGPoint) {
            points.append(PathPoint(x: Float(a.x), y: Float(a.y), info: UInt32(points.count)))
            points.append(PathPoint(x: Float(b.x), y: Float(b.y), info: UInt32(points.count - 1) | PathPoint.segmentNone))
        }
        var x = (visible.minX / step).rounded(.down) * step
        while x <= visible.maxX {
            let dx = snap((CGPoint(x: x, y: 0).applying(viewTransform).x.rounded() + 0.5) * scale, width: width)
            add(CGPoint(x: dx, y: 0), CGPoint(x: dx, y: deviceSize.height))
            x += step
        }
        var y = (visible.minY / step).rounded(.down) * step
        while y <= visible.maxY {
            let dy = snap((CGPoint(x: 0, y: y).applying(viewTransform).y.rounded() + 0.5) * scale, width: width)
            add(CGPoint(x: 0, y: dy), CGPoint(x: deviceSize.width, y: dy))
            y += step
        }
        return (color.premultiplied(), Float(width), points)
    }

    private func color(_ style: OverlayStyle) throws -> RGBAColor {
        if let c = style.color { return try tint(c, false) }
        switch style.role {
        case .selection, .preview, .marquee, .handleLine, .artboard: return frame.appearance.accent
        case .smartGuide: return frame.appearance.smartGuide
        case .guide: return frame.appearance.guide
        }
    }

    private mutating func overlay(_ item: OverlayItem) throws {
        switch item {
        case .path(let path, let style):
            let c = try color(style)
            let lines = path.applying(toDevice).flattened(tolerance: 0.2)
            if style.role == .marquee { fill(lines, color: c.withAlpha(c.a * 0.12).premultiplied()) }
            stroke(lines, style: style, color: c.premultiplied())
        case .rect(let rect, let style):
            let c = try color(style)
            let r = rect.applying(toDevice).standardized
            if style.role == .marquee {
                let snapped = CGRect(x: r.minX.rounded(), y: r.minY.rounded(), width: max(0, r.maxX.rounded() - r.minX.rounded()),
                                     height: max(0, r.maxY.rounded() - r.minY.rounded()))
                fill([Polyline(points: [CGPoint(x: snapped.minX, y: snapped.minY), CGPoint(x: snapped.maxX, y: snapped.minY),
                                        CGPoint(x: snapped.maxX, y: snapped.maxY), CGPoint(x: snapped.minX, y: snapped.maxY)], isClosed: true)],
                     color: c.withAlpha(c.a * 0.12).premultiplied())
            }
            if style.isDashed {
                stroke([Polyline(points: [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY),
                                          CGPoint(x: r.minX, y: r.maxY)], isClosed: true)], style: style, color: c.premultiplied())
            } else {
                strokeRect(r, width: max(1, (style.width * scale).rounded()), color: c.premultiplied(), snap: true)
            }
        case .line(let a, let b, let style):
            let pa = a.applying(toDevice), pb = b.applying(toDevice)
            if style.isDashed {
                stroke([Polyline(points: [pa, pb], isClosed: false)], style: style, color: try color(style).premultiplied())
            } else {
                let w = style.width * scale
                line(pa, pb, width: pa.x == pb.x || pa.y == pb.y ? max(1, w.rounded()) : w, color: try color(style).premultiplied(), snap: true)
            }
        case .handles(let points, let kind, let tint):
            handles(points, kind: kind, tint: try tint.map { try self.tint($0, kind == .gradientStop) } ?? frame.appearance.accent)
        case .label(let text, let at):
            let p = CGPoint(x: at.x, y: at.y).applying(frame.viewport.transform(viewSize: frame.viewSize))
            label(text, viewTopLeft: CGPoint(x: p.x + 10, y: p.y + 10), color: frame.appearance.smartGuide)
        }
    }

    // MARK: Primitives

    /// The centre of a crisp line `width` pixels wide near `c`.
    static func snap(_ c: CGFloat, width: Double) -> CGFloat {
        Int(width.rounded()) % 2 == 1 ? c.rounded(.down) + 0.5 : c.rounded()
    }

    private mutating func line(_ a: CGPoint, _ b: CGPoint, width: Double, color: SIMD4<Float>, snap: Bool) {
        var a = a, b = b
        if snap, a.x == b.x { a.x = Self.snap(a.x, width: width); b.x = a.x }
        if snap, a.y == b.y { a.y = Self.snap(a.y, width: width); b.y = a.y }
        appendLines(color: color, width: Float(width), extend: false, [
            PathPoint(x: Float(a.x), y: Float(a.y), info: 0),
            PathPoint(x: Float(b.x), y: Float(b.y), info: PathPoint.segmentNone),
        ])
    }

    private mutating func strokeRect(_ r: CGRect, width: Double, color: SIMD4<Float>, snap: Bool) {
        var x0 = r.minX, x1 = r.maxX, y0 = r.minY, y1 = r.maxY
        if snap { x0 = Self.snap(x0, width: width); x1 = Self.snap(x1, width: width); y0 = Self.snap(y0, width: width); y1 = Self.snap(y1, width: width) }
        let points = [CGPoint(x: x0, y: y0), CGPoint(x: x1, y: y0), CGPoint(x: x1, y: y1), CGPoint(x: x0, y: y1)]
        appendLines(color: color, width: Float(width), extend: true, Self.points([Polyline(points: points, isClosed: true)]))
    }

    private mutating func stroke(_ lines: [Polyline], style: OverlayStyle, color: SIMD4<Float>) {
        let width = style.width * scale
        if style.isDashed {
            let dashed = Self.dash(lines, on: 4 * scale, off: 3 * scale)
            appendLines(color: color, width: Float(width), extend: false, Self.points(dashed))
        } else {
            appendLines(color: color, width: Float(width), extend: true, Self.points(lines))
        }
    }

    private mutating func appendLines(color: SIMD4<Float>, width: Float, extend: Bool, _ points: [PathPoint]) {
        guard !points.isEmpty else { return }
        if let p = pendingLines, p.color == color, p.width == width, p.extend == extend {
            let base = UInt32(pendingLines!.points.count)
            pendingLines!.points.append(contentsOf: points.map { q in
                PathPoint(x: q.x, y: q.y, info: (q.info & ~PathPoint.startMask) | ((q.info & PathPoint.startMask) + base))
            })
        } else {
            flush()
            pendingLines = (color, width, extend, points)
        }
    }

    private mutating func fill(_ lines: [Polyline], color: SIMD4<Float>) {
        var bounds = CGRect.null
        var points: [PathPoint] = []
        for line in lines where line.points.count >= 3 {
            let start = UInt32(points.count)
            for (k, p) in line.points.enumerated() {
                bounds = bounds.union(CGRect(origin: p, size: .zero))
                var info = start
                if k == 0 || k >= line.points.count - 1 { info |= PathPoint.noTriangle }
                points.append(PathPoint(x: Float(p.x), y: Float(p.y), info: info))
            }
        }
        guard !points.isEmpty else { return }
        flush()
        commands.append(.fill(color: color, points: points, bounds: bounds.insetBy(dx: -1, dy: -1)))
    }

    private mutating func handles(_ points: [CGPoint], kind: OverlayHandle, tint: RGBAColor) {
        let viewTransform = frame.viewport.transform(viewSize: frame.viewSize)
        let c = SIMD4(Float(tint.r * tint.a), Float(tint.g * tint.a), Float(tint.b * tint.a), Float(tint.a)), white = RGBAColor.white.premultiplied()
        let s = Float(scale)
        var out: [HandleInstance] = []
        out.reserveCapacity(points.count)
        for point in points {
            let v = point.applying(viewTransform)
            let center = SIMD2(Float(v.x.rounded()) * s, Float(v.y.rounded()) * s)
            let h: HandleInstance
            switch kind {
            case .anchor: h = HandleInstance(center: center, radius: 3 * s, shape: 0, fill: white, stroke: c, strokeWidth: s, dot: 0)
            case .anchorSelected: h = HandleInstance(center: center, radius: 3.5 * s, shape: 0, fill: c, stroke: c, strokeWidth: 0, dot: 0)
            case .bounds: h = HandleInstance(center: center, radius: 3.5 * s, shape: 0, fill: white, stroke: c, strokeWidth: s, dot: 0)
            case .control: h = HandleInstance(center: center, radius: 2.5 * s, shape: 1, fill: c, stroke: c, strokeWidth: 0, dot: 0)
            case .pivot, .widget: h = HandleInstance(center: center, radius: 4 * s, shape: 1, fill: white, stroke: c, strokeWidth: s, dot: 1.5 * s)
            case .gradientStop: h = HandleInstance(center: center, radius: 5 * s, shape: 1, fill: c, stroke: white, strokeWidth: 1.5 * s, dot: 0)
            }
            out.append(h)
        }
        guard !out.isEmpty else { return }
        if pendingLines != nil { flush() }
        pendingHandles.append(contentsOf: out)
    }

    private mutating func label(_ text: String, viewTopLeft: CGPoint, color: RGBAColor) {
        guard let entry = labels.entry(text, color: color, scale: scale, space: space) else { return }
        let origin = CGPoint(x: (viewTopLeft.x * scale - entry.padding).rounded(),
                             y: ((viewTopLeft.y + 11) * scale - entry.baseline).rounded())
        flush()
        commands.append(.label(entry, origin: origin))
    }

    // MARK: Geometry helpers

    /// Hairline points for polylines (open ones stop at their last point, closed ones return to their first).
    static func points(_ lines: [Polyline]) -> [PathPoint] {
        var out: [PathPoint] = []
        for line in lines where line.points.count >= 2 {
            let start = UInt32(out.count)
            for (k, p) in line.points.enumerated() {
                var info = start
                if k == line.points.count - 1 { info |= line.isClosed ? PathPoint.segmentClose : PathPoint.segmentNone }
                out.append(PathPoint(x: Float(p.x), y: Float(p.y), info: info))
            }
        }
        return out
    }

    /// Splits polylines into dashes of `on` length separated by gaps of `off` (phase 0 at each polyline start).
    static func dash(_ lines: [Polyline], on: Double, off: Double) -> [Polyline] {
        guard on > 0, off >= 0 else { return lines }
        var out: [Polyline] = []
        for line in lines where line.points.count >= 2 {
            var pts = line.points
            if line.isClosed, let first = pts.first { pts.append(first) }
            var drawing = true
            var remaining = on
            var current: [CGPoint] = [pts[0]]
            for i in 1..<pts.count {
                var a = pts[i - 1]
                let b = pts[i]
                var length = hypot(b.x - a.x, b.y - a.y)
                while length > 0 {
                    if length < remaining {
                        remaining -= length
                        if drawing { current.append(b) }
                        length = 0
                    } else {
                        let t = remaining / length
                        let p = CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
                        if drawing { current.append(p); out.append(Polyline(points: current, isClosed: false)) }
                        drawing.toggle()
                        current = [p]
                        length -= remaining
                        remaining = drawing ? on : off
                        a = p
                    }
                }
            }
            if drawing, current.count >= 2 { out.append(Polyline(points: current, isClosed: false)) }
        }
        return out
    }
}

/// Text labels drawn by CoreText into small textures, cached by string, colour and scale.
final class LabelCache {
    final class Entry {
        let texture: any MTLTexture
        /// Device pixels from the texture's top to the baseline.
        let baseline: Double
        let padding: Double
        let width: Int
        let height: Int
        init(texture: any MTLTexture, baseline: Double, padding: Double, width: Int, height: Int) {
            self.texture = texture; self.baseline = baseline; self.padding = padding; self.width = width; self.height = height
        }
    }

    private let device: any MTLDevice
    private struct Key: Hashable { var text: String; var color: RGBAColor; var scale: Double; var space: String }
    private var entries: [Key: Entry] = [:]
    private var order: [Key] = []
    private static let capacity = 128

    init(device: any MTLDevice) { self.device = device }

    func removeAll() { entries.removeAll(); order.removeAll() }

    /// A label in `color`, whose components are in `space` (the canvas space).
    func entry(_ text: String, color: RGBAColor, scale: Double, space: CGColorSpace) -> Entry? {
        let key = Key(text: text, color: color, scale: scale, space: (space.name as String?) ?? "\(ObjectIdentifier(space))")
        if let hit = entries[key] { return hit }
        guard let made = make(text, color: color, scale: scale, space: space) else { return nil }
        entries[key] = made
        order.append(key)
        if order.count > Self.capacity { entries[order.removeFirst()] = nil }
        return made
    }

    private func make(_ text: String, color: RGBAColor, scale: Double, space: CGColorSpace) -> Entry? {
        let font = CTFontCreateUIFontForLanguage(.system, 11, nil) ?? CTFontCreateWithName("Helvetica" as CFString, 11, nil)
        let cgColor = CGColor(colorSpace: space, components: [color.r, color.g, color.b, color.a].map { CGFloat($0) }) ?? color.cgColor
        let attributed = NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): cgColor,
        ])
        let line = CTLineCreateWithAttributedString(attributed)
        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        let lineWidth = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
        let padding = 2.0
        let width = Int((lineWidth * scale + 2 * padding).rounded(.up))
        let height = Int(((ascent + descent) * scale + 2 * padding).rounded(.up))
        guard width > 0, height > 0, width < 8192 else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let baseline = padding + ascent * scale
        let ok = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.translateBy(x: padding, y: Double(height) - baseline)
            context.scaleBy(x: scale, y: scale)
            context.textPosition = .zero
            CTLineDraw(line, context)
            return true
        }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
        d.usage = .shaderRead
        d.storageMode = .shared
        guard ok, let texture = device.makeTexture(descriptor: d) else { return nil }
        texture.label = "Vecta label"
        texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: pixels, bytesPerRow: width * 4)
        return Entry(texture: texture, baseline: baseline, padding: padding, width: width, height: height)
    }
}
