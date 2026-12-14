// OWNER: lead (contract). CoreText layout of a TextContent, shared by rendering, hit testing, editing and
// export. Signatures are fixed; the layout engine behind them may grow (type on a path, justification).
import CoreGraphics
import CoreText
import Foundation

/// One laid-out line.
public struct TextLine: Sendable {
    /// Baseline start in the text's local space.
    public var origin: CGPoint
    public var ascent: Double
    public var descent: Double
    public var width: Double
    /// UTF-16 range of the source string on this line.
    public var range: Range<Int>
    /// Local x offset (from `origin.x`) of the caret before each UTF-16 offset in `range`, plus the line end.
    /// For type on a path these are distances along the path from the line's start.
    public var caretOffsets: [Double]
}

/// One glyph as laid out: what a renderer that draws text as text (rather than as outlines) places, and what the
/// outlines are built from, so both agree for every frame (point, area, justified, on a path).
public struct PlacedGlyph: @unchecked Sendable {
    public var glyph: CGGlyph
    public var font: CTFont
    /// Maps the glyph's own space (CoreText: y up, origin on the baseline) into the text's local space (y down).
    public var transform: CGAffineTransform
    /// UTF-16 offset of the character the glyph shows.
    public var index: Int
    /// Index into `content.runs` of the run the glyph belongs to.
    public var run: Int
}

/// The result of laying out a text object: lines, glyph outlines and bounds.
///
/// Area type wraps inside its box; `.justified` stretches every line of a paragraph but its last to the box's
/// width (point type has no width to fill and aligns left). Type on a path sets the text as one line along the
/// path by arc length, each glyph turned to the path's direction at its middle, starting `offset` points along the
/// path for left alignment, centred in or ending at the end of the rest of the path for centre and right
/// alignment; glyphs that would fall past the path's end are not placed and the text reports overset.
public final class TextLayout: @unchecked Sendable {
    public let content: TextContent
    public let lines: [TextLine]
    /// Every glyph that was placed, in string order.
    public let glyphs: [PlacedGlyph]
    /// Glyph outlines in document space (the content's transform applied).
    public let outlines: VectorPath
    /// One outline per run, in document space, for runs that override the fill. Index matches `content.runs`.
    public let runOutlines: [VectorPath]
    /// Bounds in document space: the line boxes for point type, the frame for area type, the path and the placed
    /// glyphs for type on a path.
    public let bounds: CGRect
    /// The same box in the text's local space (before `content.transform`).
    public let localBounds: CGRect
    /// Whether area type has more text than fits its box, or type on a path more than fits along the path.
    public let isOverset: Bool
    /// Type on a path: the caret's base point and the path's unit normal toward the glyphs' tops (local space),
    /// before each UTF-16 offset and at the end.
    private let pathCarets: [(point: CGPoint, normal: CGVector)]?

    private static let cache = LayoutCache()

    /// A layout for `content`, reusing the previous result while the content is unchanged.
    public static func cached(for content: TextContent) -> TextLayout { cache.layout(for: content) }

    public init(_ content: TextContent) {
        self.content = content
        let attributed = Self.attributedString(for: content)
        var builder = Builder(content: content, attributed: attributed)
        if case .onPath(let path, let offset) = content.frame {
            builder.layOutOnPath(path, offset: offset)
        } else {
            builder.layOutLines()
        }
        lines = builder.lines
        glyphs = builder.glyphs
        isOverset = builder.overset
        pathCarets = builder.pathCarets

        let local = CGMutablePath()
        let perRun = content.runs.map { _ in CGMutablePath() }
        for placed in builder.glyphs {
            guard let glyphPath = CTFontCreatePathForGlyph(placed.font, placed.glyph, nil) else { continue }
            local.addPath(glyphPath, transform: placed.transform)
            if perRun.indices.contains(placed.run) { perRun[placed.run].addPath(glyphPath, transform: placed.transform) }
        }
        outlines = VectorPath(cgPath: local).applying(content.transform)
        runOutlines = perRun.map { VectorPath(cgPath: $0).applying(content.transform) }

        var box = CGRect.null
        switch content.frame {
        case .area(let size):
            box = CGRect(origin: .zero, size: size)
        case .onPath(let path, _):
            box = path.bounds.unionIgnoringNull(local.isEmpty ? .null : local.boundingBoxOfPath)
        case .point:
            for line in lines {
                box = box.unionIgnoringNull(CGRect(x: line.origin.x, y: line.origin.y - line.ascent,
                                                   width: max(line.width, 1), height: line.ascent + line.descent))
            }
        }
        if box.isNull {
            let size = content.runs.first?.style.size ?? 12
            box = CGRect(x: 0, y: -size, width: 1, height: size * 1.2)
        }
        localBounds = box
        bounds = box.applying(content.transform)
    }

    /// The CoreText font for a style, falling back to the system font when the name is unavailable.
    public static func font(for style: CharacterStyle) -> CTFont {
        CTFontCreateWithName(style.fontName as CFString, style.size, nil)
    }

    static func attributedString(for content: TextContent) -> NSAttributedString {
        let out = NSMutableAttributedString()
        for run in content.runs {
            var attributes: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font(for: run.style),
            ]
            if run.style.tracking != 0 {
                attributes[NSAttributedString.Key(kCTKernAttributeName as String)] = run.style.tracking / 1000 * run.style.size
            }
            if run.style.baselineShift != 0 {
                attributes[NSAttributedString.Key("VectaBaselineShift")] = run.style.baselineShift
            }
            out.append(NSAttributedString(string: run.text, attributes: attributes))
        }
        return out
    }

    /// The UTF-16 offset of the caret position nearest to a document-space point.
    public func characterIndex(at documentPoint: CGPoint) -> Int {
        let p = documentPoint.applying(content.transform.inverted())
        if let pathCarets {
            var best = 0, bestDistance = Double.infinity
            for (i, caret) in pathCarets.enumerated() {
                let d = Double(hypot(caret.point.x - p.x, caret.point.y - p.y))
                if d < bestDistance { bestDistance = d; best = i }
            }
            return best
        }
        guard !lines.isEmpty else { return 0 }
        let line = lines.min { abs($0.origin.y - $0.ascent / 2 - p.y) < abs($1.origin.y - $1.ascent / 2 - p.y) }!
        var best = line.range.lowerBound, bestDistance = Double.infinity
        for (i, offset) in line.caretOffsets.enumerated() {
            let d = abs(Double(line.origin.x) + offset - Double(p.x))
            if d < bestDistance { bestDistance = d; best = line.range.lowerBound + i }
        }
        return best
    }

    /// The caret line (top and bottom points, document space) before UTF-16 offset `index`.
    public func caret(at index: Int) -> (top: CGPoint, bottom: CGPoint) {
        if let pathCarets, let line = lines.first, !pathCarets.isEmpty {
            let caret = pathCarets[clamp(index, 0, pathCarets.count - 1)]
            let top = CGPoint(x: caret.point.x + caret.normal.dx * line.ascent, y: caret.point.y + caret.normal.dy * line.ascent)
            let bottom = CGPoint(x: caret.point.x - caret.normal.dx * line.descent, y: caret.point.y - caret.normal.dy * line.descent)
            return (top.applying(content.transform), bottom.applying(content.transform))
        }
        let line = lines.last { $0.range.lowerBound <= index } ?? lines.first
        guard let line else {
            let size = content.runs.first?.style.size ?? 12
            return (CGPoint(x: 0, y: -size).applying(content.transform), CGPoint.zero.applying(content.transform))
        }
        let i = clamp(index - line.range.lowerBound, 0, line.caretOffsets.count - 1)
        let x = Double(line.origin.x) + line.caretOffsets[i]
        return (CGPoint(x: x, y: Double(line.origin.y) - line.ascent).applying(content.transform),
                CGPoint(x: x, y: Double(line.origin.y) + line.descent).applying(content.transform))
    }
}

/// Lays out one TextContent into lines and placed glyphs.
private struct Builder {
    let content: TextContent
    let attributed: NSAttributedString
    let typesetter: CTTypesetter
    /// UTF-16 offsets where each run starts, to attribute glyphs back to runs.
    let runStarts: [Int]
    var lines: [TextLine] = []
    var glyphs: [PlacedGlyph] = []
    var overset = false
    var pathCarets: [(point: CGPoint, normal: CGVector)]?

    init(content: TextContent, attributed: NSAttributedString) {
        self.content = content
        self.attributed = attributed
        typesetter = CTTypesetterCreateWithAttributedString(attributed)
        var starts: [Int] = []
        var offset = 0
        for run in content.runs { starts.append(offset); offset += run.text.utf16.count }
        runStarts = starts
    }

    private func runIndex(of index: Int) -> Int { (runStarts.lastIndex { $0 <= index }) ?? 0 }

    /// Every glyph of `line` with its CoreText origin, advance, font and baseline shift.
    private func glyphRuns(of line: CTLine, _ visit: (_ glyph: CGGlyph, _ font: CTFont, _ position: CGPoint,
                                                      _ advance: Double, _ index: Int, _ shift: Double) -> Void) {
        for run in (CTLineGetGlyphRuns(line) as? [CTRun]) ?? [] {
            let count = CTRunGetGlyphCount(run)
            guard count > 0 else { continue }
            let attributes = CTRunGetAttributes(run) as NSDictionary
            guard let fontValue = attributes[kCTFontAttributeName as String],
                  CFGetTypeID(fontValue as CFTypeRef) == CTFontGetTypeID() else { continue }
            let font = fontValue as! CTFont
            var ids = [CGGlyph](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            var advances = [CGSize](repeating: .zero, count: count)
            var indices = [CFIndex](repeating: 0, count: count)
            CTRunGetGlyphs(run, CFRange(), &ids)
            CTRunGetPositions(run, CFRange(), &positions)
            CTRunGetAdvances(run, CFRange(), &advances)
            CTRunGetStringIndices(run, CFRange(), &indices)
            let shift = (attributes["VectaBaselineShift"] as? Double) ?? 0
            for g in 0..<count { visit(ids[g], font, positions[g], Double(advances[g].width), indices[g], shift) }
        }
    }

    // MARK: Point and area type

    mutating func layOutLines() {
        let length = attributed.length
        var wrapWidth = Double.greatestFiniteMagnitude
        var maxHeight = Double.greatestFiniteMagnitude
        if case .area(let size) = content.frame { wrapWidth = max(Double(size.width), 1); maxHeight = Double(size.height) }
        let wraps = wrapWidth < .greatestFiniteMagnitude
        let string = attributed.string as NSString

        var start = 0
        var y = 0.0
        var first = true
        while start < length {
            var count = wraps ? CTTypesetterSuggestLineBreak(typesetter, start, wrapWidth) : length - start
            // Break at explicit returns.
            let newline = string.rangeOfCharacter(from: .newlines, options: [], range: NSRange(location: start, length: max(count, 1)))
            if newline.location != NSNotFound { count = newline.location - start + newline.length }
            count = max(count, 1)
            var line = CTTypesetterCreateLine(typesetter, CFRange(location: start, length: count))
            var ascent: CGFloat = 0, descent: CGFloat = 0, lineLeading: CGFloat = 0
            let width = Double(CTLineGetTypographicBounds(line, &ascent, &descent, &lineLeading))
            let trailing = Double(CTLineGetTrailingWhitespaceWidth(line))
            let lineHeight = content.paragraph.leading ?? Double(ascent + descent) * 1.2
            if case .area = content.frame { y += first ? Double(ascent) : lineHeight } else { y += first ? 0 : lineHeight }
            first = false
            if y + Double(descent) > maxHeight { overset = true; break }

            // Justified: every line but a paragraph's last fills the box, its trailing spaces left out.
            var visible = width - trailing
            var shaped = count
            let endsParagraph = start + count >= length
                || string.rangeOfCharacter(from: .newlines, options: [], range: NSRange(location: start + count - 1, length: 1)).location != NSNotFound
            if content.paragraph.alignment == .justified, wraps, !endsParagraph {
                var trimmed = count
                while trimmed > 0, let scalar = UnicodeScalar(string.character(at: start + trimmed - 1)),
                      CharacterSet.whitespacesAndNewlines.contains(scalar) { trimmed -= 1 }
                let base = CTTypesetterCreateLine(typesetter, CFRange(location: start, length: max(trimmed, 1)))
                if trimmed > 0, let justified = CTLineCreateJustifiedLine(base, 1, wrapWidth) {
                    line = justified
                    shaped = trimmed
                    visible = wrapWidth
                }
            }

            var x = 0.0
            if wraps {
                switch content.paragraph.alignment {
                case .center: x = (wrapWidth - visible) / 2
                case .right: x = wrapWidth - visible
                case .left, .justified: x = 0
                }
            } else {
                switch content.paragraph.alignment {
                case .center: x = -visible / 2
                case .right: x = -visible
                case .left, .justified: x = 0
                }
            }

            var carets: [Double] = []
            for i in start...(start + count) {
                // Spaces a justified line leaves out sit at its end.
                carets.append(i <= start + shaped ? Double(CTLineGetOffsetForStringIndex(line, i, nil))
                              : max(visible, carets.last ?? 0))
            }
            lines.append(TextLine(origin: CGPoint(x: x, y: y), ascent: Double(ascent), descent: Double(descent),
                                  width: visible, range: start..<(start + count), caretOffsets: carets))

            // CoreText is y-up; flip each glyph into the y-down local space.
            let baseline = y
            glyphRuns(of: line) { glyph, font, position, _, index, shift in
                let t = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: x + position.x, ty: baseline - position.y - shift)
                glyphs.append(PlacedGlyph(glyph: glyph, font: font, transform: t, index: index, run: runIndex(of: index)))
            }
            start += count
        }
    }

    // MARK: Type on a path

    mutating func layOutOnPath(_ path: VectorPath, offset: Double) {
        let length = attributed.length
        let line = CTTypesetterCreateLine(typesetter, CFRange(location: 0, length: length))
        var ascent: CGFloat = 0, descent: CGFloat = 0, lineLeading: CGFloat = 0
        let width = Double(CTLineGetTypographicBounds(line, &ascent, &descent, &lineLeading))
            - Double(CTLineGetTrailingWhitespaceWidth(line))
        let pathLength = path.length
        let begin = max(0, offset.isFinite ? offset : 0)
        let room = max(0, pathLength - begin)
        let start: Double
        switch content.paragraph.alignment {
        case .center: start = begin + (room - width) / 2
        case .right: start = begin + room - width
        case .left, .justified: start = begin
        }

        func frame(at distance: Double) -> (point: CGPoint, tangent: CGVector)? {
            guard let location = path.location(atDistance: distance) else { return nil }
            let tangent = path.tangent(atDistance: distance) ?? CGVector(dx: 1, dy: 0)
            return (location.point, tangent)
        }

        glyphRuns(of: line) { glyph, font, position, advance, index, shift in
            let middle = start + Double(position.x) + advance / 2
            guard middle >= -1e-9, middle <= pathLength + 1e-9, let at = frame(at: middle) else {
                overset = true
                return
            }
            // Glyph space (y up, origin at its baseline start) → centred on the path point, turned to the tangent.
            let upright = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: -advance / 2, ty: -Double(position.y) - shift)
            let turn = CGAffineTransform(rotationAngle: atan2(at.tangent.dy, at.tangent.dx))
            let t = upright.concatenating(turn).concatenating(CGAffineTransform(translationX: at.point.x, y: at.point.y))
            glyphs.append(PlacedGlyph(glyph: glyph, font: font, transform: t, index: index, run: runIndex(of: index)))
        }

        var offsets: [Double] = []
        var carets: [(point: CGPoint, normal: CGVector)] = []
        for i in 0...length {
            let along = Double(CTLineGetOffsetForStringIndex(line, i, nil))
            offsets.append(along)
            let distance = min(max(start + along, 0), pathLength)
            let at = frame(at: distance) ?? (path.subpaths.first?.anchors.first?.point ?? .zero, CGVector(dx: 1, dy: 0))
            // Document space is y down: the left of travel is up from the path.
            carets.append((at.point, CGVector(dx: at.tangent.dy, dy: -at.tangent.dx)))
        }
        pathCarets = carets
        let origin = carets.first?.point ?? .zero
        lines = [TextLine(origin: origin, ascent: Double(ascent), descent: Double(descent), width: width,
                          range: 0..<length, caretOffsets: offsets)]
    }
}

/// A small most-recently-used cache of layouts keyed by content.
private final class LayoutCache: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [(TextContent, TextLayout)] = []

    func layout(for content: TextContent) -> TextLayout {
        lock.lock()
        if let i = entries.firstIndex(where: { $0.0 == content }) {
            let hit = entries[i]
            if i != entries.count - 1 { entries.remove(at: i); entries.append(hit) }
            lock.unlock()
            return hit.1
        }
        lock.unlock()
        let layout = TextLayout(content)
        lock.lock()
        entries.append((content, layout))
        if entries.count > 256 { entries.removeFirst(entries.count - 256) }
        lock.unlock()
        return layout
    }
}
