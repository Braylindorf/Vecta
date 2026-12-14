// OWNER: lead (contract). The text model. Layout (CoreText) lives in Text/TextLayout.swift.
import CoreGraphics
import Foundation

public enum TextAlignment: String, Sendable, Codable, CaseIterable { case left, center, right, justified }

/// Character formatting for a run of text.
public struct CharacterStyle: Sendable, Hashable, Codable {
    /// PostScript name of the font (e.g. "HelveticaNeue-Bold"). An unavailable font falls back at layout time
    /// and the name is kept so the document survives a round trip on a Mac that has it.
    public var fontName: String
    /// Size in points.
    public var size: Double
    /// Extra space between characters in thousandths of an em (Illustrator's tracking unit).
    public var tracking: Double
    public var baselineShift: Double
    /// When set, this run paints with its own fill instead of the node's appearance.
    public var fill: Paint?
    public var underline: Bool
    public var strikethrough: Bool

    public init(fontName: String = "HelveticaNeue", size: Double = 12, tracking: Double = 0,
                baselineShift: Double = 0, fill: Paint? = nil, underline: Bool = false, strikethrough: Bool = false) {
        self.fontName = fontName; self.size = size; self.tracking = tracking; self.baselineShift = baselineShift
        self.fill = fill; self.underline = underline; self.strikethrough = strikethrough
    }
}

public struct ParagraphStyle: Sendable, Hashable, Codable {
    public var alignment: TextAlignment
    /// Line spacing in points; nil = automatic (120% of the largest size on the line).
    public var leading: Double?
    public var spaceBefore: Double
    public var spaceAfter: Double
    public var firstLineIndent: Double
    public init(alignment: TextAlignment = .left, leading: Double? = nil, spaceBefore: Double = 0,
                spaceAfter: Double = 0, firstLineIndent: Double = 0) {
        self.alignment = alignment; self.leading = leading; self.spaceBefore = spaceBefore
        self.spaceAfter = spaceAfter; self.firstLineIndent = firstLineIndent
    }
}

/// A stretch of characters sharing one style.
public struct TextRun: Sendable, Hashable, Codable {
    public var text: String
    public var style: CharacterStyle
    public init(_ text: String, style: CharacterStyle = CharacterStyle()) { self.text = text; self.style = style }
}

public enum TextFrame: Sendable, Equatable, Codable {
    /// Point type: lines break only at explicit returns; the origin is the first baseline's start.
    case point
    /// Area type: text wraps inside a box of this size whose top-left is the origin.
    case area(CGSize)
    /// Type on a path: glyphs follow `path` (document space, before `transform`), starting `offset` points along it.
    case onPath(VectorPath, offset: Double)
}

/// A text object. Its fills and strokes come from the node's appearance unless a run overrides the fill.
public struct TextContent: Sendable, Equatable, Codable {
    public var runs: [TextRun]
    public var paragraph: ParagraphStyle
    public var frame: TextFrame
    /// Places the text's local space (origin at the frame origin, y down) in the document.
    public var transform: CGAffineTransform

    public init(runs: [TextRun], paragraph: ParagraphStyle = ParagraphStyle(), frame: TextFrame = .point,
                transform: CGAffineTransform = .identity) {
        self.runs = runs; self.paragraph = paragraph; self.frame = frame; self.transform = transform
    }
    public init(_ string: String, style: CharacterStyle = CharacterStyle(), at origin: CGPoint) {
        self.init(runs: [TextRun(string, style: style)], transform: CGAffineTransform(translationX: origin.x, y: origin.y))
    }

    /// All characters, runs joined.
    public var string: String { runs.map(\.text).joined() }
}
