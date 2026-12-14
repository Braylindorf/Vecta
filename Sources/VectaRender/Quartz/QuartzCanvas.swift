// Draws a whole canvas frame (pasteboard, artboards, artwork, grid, guides, overlay) with CoreGraphics.
// The Metal canvas is the display path; this is its reference and the fallback when Metal is unavailable.
import CoreGraphics
import CoreText
import Foundation
import VectaCore

public enum QuartzCanvas {
    /// Draws `frame` into a context whose user space is view points with the origin at the top-left, y down.
    public static func draw(_ frame: CanvasFrame, in context: CGContext) {
        let outlineColor: RGBAColor? = frame.outlineMode ? .black : nil
        let env = QuartzRenderer.Environment(document: frame.document, live: frame.liveTransforms,
                                             hidden: frame.hiddenNodes, outlineColor: outlineColor,
                                             outlineWidth: 1 / frame.viewport.zoom, isolatedGroup: frame.isolatedGroup,
                                             proofColors: frame.proofColors)
        if env.colors.proof != nil {
            env.prepareProof(backgrounds: frame.document.artboards.map { $0.background ?? .white })
        }
        let space = env.colors.rgbSpace
        if context.colorSpace != space, let bitmap = workingBitmap(for: frame, space: space) {
            draw(frame, in: bitmap, environment: env)
            if let image = bitmap.makeImage() {
                // Match Metal's order: composite in working RGB, then present in the caller's space.
                context.saveGState()
                let height = Double(image.height) / frame.backingScale
                context.translateBy(x: 0, y: height)
                context.scaleBy(x: 1, y: -1)
                context.interpolationQuality = .none
                context.draw(image, in: CGRect(x: 0, y: 0, width: Double(image.width) / frame.backingScale, height: height))
                context.restoreGState()
                return
            }
        }
        draw(frame, in: context, environment: env)
    }

    private static func workingBitmap(for frame: CanvasFrame, space: CGColorSpace) -> CGContext? {
        let scale = frame.backingScale
        let width = (frame.viewSize.width * scale).rounded(.up)
        let height = (frame.viewSize.height * scale).rounded(.up)
        guard scale > 0, width.isFinite, height.isFinite, width > 0, height > 0,
              width < Double(Int.max / 4), height < Double(Int.max / 4) / width,
              let bitmap = CGContext(data: nil, width: Int(width), height: Int(height), bitsPerComponent: 8,
                                     bytesPerRow: 0, space: space,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        bitmap.translateBy(x: 0, y: height)
        bitmap.scaleBy(x: scale, y: -scale)
        return bitmap
    }

    private static func draw(_ frame: CanvasFrame, in context: CGContext, environment env: QuartzRenderer.Environment) {
        context.saveGState()
        defer { context.restoreGState() }
        let look = frame.appearance
        let size = frame.viewSize
        context.setFillColor(look.pasteboard.cgColor)
        context.fill(CGRect(origin: .zero, size: size))
        let toView = frame.viewport.transform(viewSize: size)

        for artboard in frame.document.artboards {
            let rect = artboard.frame.applying(toView)
            context.setFillColor(env.colors.solid(artboard.background ?? .white))
            context.fill(rect)
        }
        if frame.showsGrid { drawGrid(frame, in: context) }

        context.saveGState()
        context.concatenate(toView)
        QuartzRenderer.draw(frame.document, in: context, environment: env)
        context.restoreGState()

        for artboard in frame.document.artboards {
            let rect = artboard.frame.applying(toView)
            context.setStrokeColor(look.artboardBorder.cgColor)
            context.setLineWidth(1)
            context.stroke(rect.insetBy(dx: -0.5, dy: -0.5))
            if frame.showsArtboardLabels { label(artboard.name, at: CGPoint(x: rect.minX, y: rect.minY - 16), color: look.artboardLabel, in: context) }
        }
        if frame.showsGuides {
            context.setStrokeColor(look.guide.cgColor)
            context.setLineWidth(1)
            for guide in frame.document.guides {
                let p = CGPoint(x: guide.position, y: guide.position).applying(toView)
                if guide.axis == .vertical {
                    context.move(to: CGPoint(x: strokeCenter(p.x, width: 1, scale: frame.backingScale), y: 0)); context.addLine(to: CGPoint(x: strokeCenter(p.x, width: 1, scale: frame.backingScale), y: size.height))
                } else {
                    context.move(to: CGPoint(x: 0, y: strokeCenter(p.y, width: 1, scale: frame.backingScale))); context.addLine(to: CGPoint(x: size.width, y: strokeCenter(p.y, width: 1, scale: frame.backingScale)))
                }
                context.strokePath()
            }
        }
        drawOverlay(frame.overlay, toView: toView, look: look, in: context)
    }

    static func drawGrid(_ frame: CanvasFrame, in context: CGContext) {
        let settings = frame.document.settings
        var step = settings.gridSpacing / Double(max(settings.gridSubdivisions, 1))
        guard step.isFinite, step > 0, frame.viewport.zoom.isFinite, frame.viewport.zoom > 0 else { return }
        while step * frame.viewport.zoom < 8 { step *= 2 }
        let visible = frame.viewport.visibleRect(viewSize: frame.viewSize)
        let toView = frame.viewport.transform(viewSize: frame.viewSize)
        let width = 1 / max(1, frame.backingScale)
        context.setStrokeColor(frame.appearance.grid.cgColor)
        context.setLineWidth(width)
        var x = (visible.minX / step).rounded(.down) * step
        while x <= visible.maxX, x + step > x {
            let vx = strokeCenter(CGPoint(x: x, y: 0).applying(toView).x, width: width, scale: frame.backingScale)
            context.move(to: CGPoint(x: vx, y: 0)); context.addLine(to: CGPoint(x: vx, y: frame.viewSize.height))
            x += step
        }
        var y = (visible.minY / step).rounded(.down) * step
        while y <= visible.maxY, y + step > y {
            let vy = strokeCenter(CGPoint(x: 0, y: y).applying(toView).y, width: width, scale: frame.backingScale)
            context.move(to: CGPoint(x: 0, y: vy)); context.addLine(to: CGPoint(x: frame.viewSize.width, y: vy))
            y += step
        }
        context.strokePath()
    }

    private static func strokeCenter(_ value: CGFloat, width: CGFloat, scale: Double) -> CGFloat {
        guard scale.isFinite, scale > 0 else { return value }
        let halfPixel = (width * scale).rounded().truncatingRemainder(dividingBy: 2) / 2
        return ((value * scale - halfPixel).rounded() + halfPixel) / scale
    }

    /// Draws overlay items. `toView` maps document space to the context's view space.
    public static func drawOverlay(_ items: [OverlayItem], toView: CGAffineTransform, look: CanvasAppearance, in context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        func color(_ style: OverlayStyle) -> RGBAColor {
            if let c = style.color { return c }
            switch style.role {
            case .selection, .preview, .marquee, .handleLine, .artboard: return look.accent
            case .smartGuide: return look.smartGuide
            case .guide: return look.guide
            }
        }
        func stroke(_ path: CGPath, _ style: OverlayStyle) {
            context.saveGState()
            if style.role == .marquee {
                context.addPath(path); context.setFillColor(color(style).withAlpha(0.12).cgColor); context.fillPath()
            }
            context.addPath(path)
            context.setStrokeColor(color(style).cgColor)
            context.setLineWidth(style.width)
            context.setLineDash(phase: 0, lengths: style.isDashed ? [4, 3] : [])
            context.strokePath()
            context.restoreGState()
        }
        for item in items {
            switch item {
            case .path(let path, let style):
                stroke(path.applying(toView).cgPath, style)
            case .rect(let rect, let style):
                stroke(CGPath(rect: rect.applying(toView), transform: nil), style)
            case .line(let a, let b, let style):
                let path = CGMutablePath()
                path.move(to: a.applying(toView)); path.addLine(to: b.applying(toView))
                stroke(path, style)
            case .handles(let points, let kind, let tint):
                let c = tint ?? look.accent
                for point in points {
                    let p = point.applying(toView)
                    let center = CGPoint(x: p.x.rounded(), y: p.y.rounded())
                    func box(_ half: CGFloat) -> CGRect { CGRect(x: center.x - half, y: center.y - half, width: half * 2, height: half * 2) }
                    context.setStrokeColor(c.cgColor); context.setLineWidth(1)
                    switch kind {
                    case .anchor:
                        context.setFillColor(RGBAColor.white.cgColor); context.fill(box(3)); context.stroke(box(3))
                    case .anchorSelected:
                        context.setFillColor(c.cgColor); context.fill(box(3.5))
                    case .bounds:
                        context.setFillColor(RGBAColor.white.cgColor); context.fill(box(3.5)); context.stroke(box(3.5))
                    case .control:
                        context.setFillColor(c.cgColor); context.fillEllipse(in: box(2.5))
                    case .pivot:
                        context.setFillColor(RGBAColor.white.cgColor); context.fillEllipse(in: box(3))
                        context.strokeEllipse(in: box(3))
                        context.move(to: CGPoint(x: center.x - 5, y: center.y))
                        context.addLine(to: CGPoint(x: center.x + 5, y: center.y))
                        context.move(to: CGPoint(x: center.x, y: center.y - 5))
                        context.addLine(to: CGPoint(x: center.x, y: center.y + 5))
                        context.strokePath()
                    case .widget:
                        context.setFillColor(RGBAColor.white.cgColor); context.fillEllipse(in: box(4)); context.strokeEllipse(in: box(4))
                        context.setFillColor(c.cgColor); context.fillEllipse(in: box(1.5))
                    case .gradientStop:
                        context.setFillColor(c.cgColor); context.fillEllipse(in: box(5))
                        context.setStrokeColor(RGBAColor.white.cgColor); context.setLineWidth(1.5); context.strokeEllipse(in: box(5))
                    }
                }
            case .label(let text, let at):
                let p = at.applying(toView)
                label(text, at: CGPoint(x: p.x + 10, y: p.y + 10), color: look.smartGuide, in: context)
            }
        }
    }

    /// Draws a small single-line label with its top-left at `point` (view space, y down).
    static func label(_ text: String, at point: CGPoint, color: RGBAColor, in context: CGContext) {
        let font = CTFontCreateUIFontForLanguage(.system, 11, nil) ?? CTFontCreateWithName("Helvetica" as CFString, 11, nil)
        let attributed = NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color.cgColor,
        ])
        let line = CTLineCreateWithAttributedString(attributed)
        context.saveGState()
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        context.textPosition = CGPoint(x: point.x, y: point.y + 11)
        CTLineDraw(line, context)
        context.restoreGState()
    }
}
