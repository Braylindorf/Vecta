import CoreGraphics
import CoreText
import Foundation
import VectaCore

enum QuartzText {
    private final class GlyphPaint {
        let color: CGColor
        init(_ color: CGColor) { self.color = color }
    }

    static func draw(_ text: TextContent, appearance: Appearance, asOutlines: Bool, colors: QuartzColor, in context: CGContext) {
        let layout = TextLayout.cached(for: text)
        let fills = appearance.fills.filter(\.isVisible)
        let hasStroke = appearance.strokes.contains { $0.isVisible && $0.width > 0 }
        let hasOverrides = text.runs.contains { $0.style.fill != nil }
        // Live glyph drawing re-typesets plain lines, so it only suits text whose lines are plain: justified
        // lines and text on a path are placed glyph by glyph by TextLayout and are drawn from its outlines.
        var placedByLayout = text.paragraph.alignment == .justified
        if case .onPath = text.frame { placedByLayout = true }
        if !asOutlines, !placedByLayout, !hasStroke, fills.count <= 1,
           fills.allSatisfy({ $0.paint.solidColor != nil && $0.blendMode == .normal }),
           text.runs.allSatisfy({ $0.style.fill == nil || $0.style.fill?.solidColor != nil }) {
            drawGlyphs(layout, fill: fills.first, colors: colors, in: context)
        } else if hasOverrides {
            for (run, outline) in zip(text.runs, layout.runOutlines) {
                let fills = run.style.fill.map { [Fill($0)] } ?? fills
                QuartzRenderer.paint(outline.cgPath, rule: .nonZero, appearance: Appearance(fills: fills), colors: colors, in: context)
            }
            QuartzRenderer.paint(layout.outlines.cgPath, rule: .nonZero,
                                 appearance: Appearance(strokes: appearance.strokes), colors: colors, in: context)
        } else {
            QuartzRenderer.paint(layout.outlines.cgPath, rule: .nonZero, appearance: appearance, colors: colors, in: context)
        }
    }

    private static func drawGlyphs(_ layout: TextLayout, fill: Fill?, colors: QuartzColor, in context: CGContext) {
        let text = layout.content
        let attributed = NSMutableAttributedString()
        let inksKey = "VectaForegroundColor"
        for run in text.runs {
            let style = run.style
            let base = fill?.paint.solidColor ?? .clear
            let color = style.fill?.solidColor ?? base.withAlpha(base.a * (fill?.opacity ?? 1))
            var attributes: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): TextLayout.font(for: style),
                NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
                NSAttributedString.Key(inksKey): GlyphPaint(colors.solid(color)),
            ]
            if style.tracking != 0 {
                attributes[NSAttributedString.Key(kCTKernAttributeName as String)] = style.tracking * style.size / 1000
            }
            if style.baselineShift != 0 {
                attributes[NSAttributedString.Key("VectaBaselineShift")] = style.baselineShift
            }
            attributed.append(NSAttributedString(string: run.text, attributes: attributes))
        }
        guard attributed.length > 0, fill != nil || text.runs.contains(where: { $0.style.fill != nil }) else { return }
        let typesetter = CTTypesetterCreateWithAttributedString(attributed)
        context.saveGState()
        // Glyphs must land exactly where their outlines would: no font smoothing (it thickens strokes) and no
        // snapping of glyph positions to whole pixels, so bitmap output agrees with the canvas and with
        // outlined text.
        context.setShouldSmoothFonts(false)
        context.setShouldSubpixelPositionFonts(true)
        context.setShouldSubpixelQuantizeFonts(false)
        context.concatenate(text.transform)
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        for line in layout.lines {
            let shaped = CTTypesetterCreateLine(typesetter, CFRange(location: line.range.lowerBound, length: line.range.count))
            for run in (CTLineGetGlyphRuns(shaped) as? [CTRun]) ?? [] {
                let attributes = CTRunGetAttributes(run) as NSDictionary
                let shift = attributes["VectaBaselineShift"] as? Double ?? 0
                if let paint = attributes[inksKey] as? GlyphPaint {
                    context.setFillColor(paint.color)
                }
                context.textPosition = CGPoint(x: line.origin.x, y: line.origin.y - shift)
                CTRunDraw(run, context, CFRange())
            }
        }
        context.restoreGState()
    }
}
