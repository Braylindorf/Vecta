import CoreGraphics
import CoreText
import Foundation
import Testing
@testable import VectaCore

/// Justified area type and type on a path.
@Suite struct TextLayoutTests {
    static let style = CharacterStyle(fontName: "Helvetica", size: 20)
    static let paragraph = "The quick brown fox jumps over the lazy dog while the five boxing wizards jump quickly. Pack my box."

    /// The right edge (local space) of the visible glyphs on a line.
    static func inkRight(_ layout: TextLayout, line: TextLine) -> Double {
        layout.glyphs.filter { line.range.contains($0.index) }.map { placed -> Double in
            var advance = CGSize.zero
            var glyph = placed.glyph
            CTFontGetAdvancesForGlyphs(placed.font, .horizontal, &glyph, &advance, 1)
            return Double(placed.transform.tx + advance.width)
        }.max() ?? 0
    }

    @Test func justifiedAreaTypeFillsEveryLineButTheLast() throws {
        var content = TextContent(runs: [TextRun(Self.paragraph, style: Self.style)], frame: .area(CGSize(width: 240, height: 400)))
        content.paragraph.alignment = .justified
        let layout = TextLayout(content)
        #expect(layout.lines.count >= 3)
        for line in layout.lines.dropLast() {
            #expect(abs(line.width - 240) < 1e-9)
            #expect(abs(Self.inkRight(layout, line: line) - 240) < 0.5)
            #expect(zip(line.caretOffsets, line.caretOffsets.dropFirst()).allSatisfy { $0 <= $1 })
        }
        let last = try #require(layout.lines.last)
        #expect(last.width < 239 && last.origin.x == 0)
        // Left alignment of the same text leaves ragged lines.
        content.paragraph.alignment = .left
        let ragged = TextLayout(content)
        #expect(ragged.lines.dropLast().contains { $0.width < 235 })
        // Point type has no width to fill.
        let point = TextLayout(TextContent(runs: [TextRun("Hello there", style: Self.style)], paragraph: ParagraphStyle(alignment: .justified)))
        #expect(point.lines[0].origin.x == 0)
    }

    @Test func typeOnAStraightPathMatchesPointType() {
        let path = VectorPath.line(from: CGPoint(x: 0, y: 100), to: CGPoint(x: 600, y: 100))
        let onPath = TextLayout(TextContent(runs: [TextRun("Along the line", style: Self.style)], frame: .onPath(path, offset: 30)))
        let point = TextLayout(TextContent("Along the line", style: Self.style, at: CGPoint(x: 30, y: 100)))
        #expect(!onPath.isOverset)
        #expect(onPath.glyphs.count == point.glyphs.count)
        let a = onPath.outlines.bounds, b = point.outlines.bounds
        #expect(abs(a.minX - b.minX) < 1e-6 && abs(a.maxX - b.maxX) < 1e-6 && abs(a.minY - b.minY) < 1e-6 && abs(a.maxY - b.maxY) < 1e-6)
    }

    @Test func glyphsFollowACurveByArcLength() throws {
        // An upper semicircle of radius 150, travelled left to right.
        let circle = VectorPath.ellipse(in: CGRect(x: 100, y: 100, width: 300, height: 300))
        let arc = circle.trimmed(from: circle.length / 2, to: circle.length)
        let center = CGPoint(x: 250, y: 250)
        let layout = TextLayout(TextContent(runs: [TextRun("Around the bend", style: Self.style)], frame: .onPath(arc, offset: 20)))
        #expect(!layout.glyphs.isEmpty && !layout.isOverset)
        for placed in layout.glyphs {
            var advance = CGSize.zero
            var glyph = placed.glyph
            CTFontGetAdvancesForGlyphs(placed.font, .horizontal, &glyph, &advance, 1)
            // The middle of each glyph's baseline sits on the arc, and its baseline runs along the tangent there.
            let middle = CGPoint(x: advance.width / 2, y: 0).applying(placed.transform)
            let on = try #require(arc.nearestLocation(to: middle))
            #expect(on.distance < 1e-6)
            let tangent = arc.subpaths[on.subpath].segment(at: on.segment).tangent(at: on.t)
            let baseline = atan2(Double(placed.transform.b), Double(placed.transform.a))
            #expect(abs(remainder(baseline - atan2(Double(tangent.dy), Double(tangent.dx)), 2 * .pi)) < 1e-6)
            // Glyph tops face away from the centre (y up in glyph space).
            let top = CGPoint(x: advance.width / 2, y: 10).applying(placed.transform)
            #expect(hypot(top.x - center.x, top.y - center.y) > 150)
        }
        // The first caret stands on the path 20 pt along it.
        let caret0 = layout.caret(at: 0)
        let foot = CGPoint(x: (caret0.top.x * layout.lines[0].descent + caret0.bottom.x * layout.lines[0].ascent) / (layout.lines[0].ascent + layout.lines[0].descent),
                           y: (caret0.top.y * layout.lines[0].descent + caret0.bottom.y * layout.lines[0].ascent) / (layout.lines[0].ascent + layout.lines[0].descent))
        let start = try #require(arc.location(atDistance: 20))
        #expect(hypot(foot.x - start.point.x, foot.y - start.point.y) < 1e-6)
    }

    @Test func caretsAndHitTestingFollowThePath() {
        let arc = VectorPath.ellipse(in: CGRect(x: 0, y: 0, width: 400, height: 400))
        var content = TextContent(runs: [TextRun("Caret walk", style: Self.style)], frame: .onPath(arc, offset: 50))
        content.transform = CGAffineTransform(translationX: 40, y: 10)
        let layout = TextLayout(content)
        for i in 0...content.string.utf16.count {
            let caret = layout.caret(at: i)
            let base = CGPoint(x: (caret.top.x + caret.bottom.x) / 2, y: (caret.top.y + caret.bottom.y) / 2)
            #expect(layout.characterIndex(at: base) == i)
        }
    }

    @Test func textLongerThanThePathIsOverset() {
        let short = VectorPath.line(from: .zero, to: CGPoint(x: 60, y: 0))
        let layout = TextLayout(TextContent(runs: [TextRun("Far too long for this path", style: Self.style)], frame: .onPath(short, offset: 0)))
        #expect(layout.isOverset)
        #expect(layout.glyphs.count < "Far too long for this path".count)
        #expect(layout.glyphs.allSatisfy { $0.transform.tx <= 60 })
    }

    @Test func centredTypeOnAPathSitsInTheMiddle() {
        let path = VectorPath.line(from: .zero, to: CGPoint(x: 400, y: 0))
        var content = TextContent(runs: [TextRun("Middle", style: Self.style)], frame: .onPath(path, offset: 0))
        content.paragraph.alignment = .center
        let bounds = TextLayout(content).outlines.bounds
        #expect(abs(Double(bounds.midX) - 200) < 2)
    }
}
