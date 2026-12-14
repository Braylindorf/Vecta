// OWNER: lead (contract). Persisted: keep field names and raw values; add freely.
import CoreGraphics
import Foundation

public struct GradientStop: Sendable, Hashable, Codable {
    /// Position along the gradient, 0…1.
    public var offset: Double
    public var color: RGBAColor
    /// Where the blend to the next stop reaches halfway, 0…1 of the gap (0.5 = linear).
    public var midpoint: Double
    public init(offset: Double, color: RGBAColor, midpoint: Double = 0.5) {
        self.offset = offset; self.color = color; self.midpoint = midpoint
    }
}

/// A gradient placed in document space.
public struct Gradient: Sendable, Hashable, Codable {
    public enum Kind: String, Sendable, Codable, CaseIterable { case linear, radial }
    public var kind: Kind
    /// Sorted by offset; at least two.
    public var stops: [GradientStop]
    /// Linear: the gradient runs from `start` to `end`. Radial: `start` is the centre and `end` a point on the
    /// outer circle. Both are document-space points and move with the object.
    public var start: CGPoint
    public var end: CGPoint
    /// Radial only: height of the ellipse relative to its radius along start→end (1 = circle).
    public var aspectRatio: Double

    public init(kind: Kind = .linear, stops: [GradientStop], start: CGPoint, end: CGPoint, aspectRatio: Double = 1) {
        self.kind = kind; self.stops = stops; self.start = start; self.end = end; self.aspectRatio = aspectRatio
    }

    public static func blackToWhite(from start: CGPoint, to end: CGPoint) -> Gradient {
        Gradient(stops: [GradientStop(offset: 0, color: .white), GradientStop(offset: 1, color: .black)],
                 start: start, end: end)
    }

    /// The colour at `t` (0…1), honouring stop midpoints.
    public func color(at t: Double) -> RGBAColor {
        guard let first = stops.first, let last = stops.last else { return .clear }
        if t <= first.offset { return first.color }
        if t >= last.offset { return last.color }
        for i in 1..<stops.count where t <= stops[i].offset {
            let a = stops[i - 1], b = stops[i]
            let span = b.offset - a.offset
            guard span > 0 else { return b.color }
            var u = (t - a.offset) / span
            let m = clamp(a.midpoint, 0.01, 0.99)
            if m != 0.5 { u = u < m ? 0.5 * u / m : 0.5 + 0.5 * (u - m) / (1 - m) }
            return a.color.mixed(with: b.color, u)
        }
        return last.color
    }

    public func applying(_ t: CGAffineTransform) -> Gradient {
        var copy = self
        copy.start = start.applying(t); copy.end = end.applying(t)
        return copy
    }
}

/// What an area is painted with.
public enum Paint: Sendable, Hashable, Codable {
    case solid(RGBAColor)
    case gradient(Gradient)

    public var solidColor: RGBAColor? { if case .solid(let c) = self { c } else { nil } }
    public var gradient: Gradient? { if case .gradient(let g) = self { g } else { nil } }
    public func applying(_ t: CGAffineTransform) -> Paint {
        if case .gradient(let g) = self { .gradient(g.applying(t)) } else { self }
    }
}

public struct Fill: Sendable, Hashable, Codable {
    public var paint: Paint
    public var opacity: Double
    public var blendMode: BlendMode
    public var isVisible: Bool
    public init(_ paint: Paint, opacity: Double = 1, blendMode: BlendMode = .normal, isVisible: Bool = true) {
        self.paint = paint; self.opacity = opacity; self.blendMode = blendMode; self.isVisible = isVisible
    }
}

public enum StrokeAlignment: String, Sendable, Codable, CaseIterable { case center, inside, outside }

public enum Arrowhead: String, Sendable, Codable, CaseIterable {
    case none, triangle, openTriangle, stealth, circle, square, bar
}

public struct Stroke: Sendable, Hashable, Codable {
    public var paint: Paint
    public var width: Double
    public var cap: LineCap
    public var join: LineJoin
    public var miterLimit: Double
    /// Alternating dash and gap lengths in points; empty = solid.
    public var dashes: [Double]
    public var dashPhase: Double
    public var alignment: StrokeAlignment
    /// Variable-width profile; empty = uniform.
    public var widthProfile: [WidthStop]
    public var startArrow: Arrowhead
    public var endArrow: Arrowhead
    /// Arrowhead size relative to the stroke width (1 = default size).
    public var arrowScale: Double
    public var opacity: Double
    public var blendMode: BlendMode
    public var isVisible: Bool

    public init(_ paint: Paint, width: Double = 1, cap: LineCap = .butt, join: LineJoin = .miter,
                miterLimit: Double = 10, dashes: [Double] = [], dashPhase: Double = 0,
                alignment: StrokeAlignment = .center, widthProfile: [WidthStop] = [],
                startArrow: Arrowhead = .none, endArrow: Arrowhead = .none, arrowScale: Double = 1,
                opacity: Double = 1, blendMode: BlendMode = .normal, isVisible: Bool = true) {
        self.paint = paint; self.width = width; self.cap = cap; self.join = join; self.miterLimit = miterLimit
        self.dashes = dashes; self.dashPhase = dashPhase; self.alignment = alignment
        self.widthProfile = widthProfile; self.startArrow = startArrow; self.endArrow = endArrow
        self.arrowScale = arrowScale; self.opacity = opacity; self.blendMode = blendMode; self.isVisible = isVisible
    }

    /// The geometric half of the stroke, for the stroker.
    public var geometry: StrokeGeometry {
        StrokeGeometry(width: width, cap: cap, join: join, miterLimit: miterLimit, dashes: dashes,
                       dashPhase: dashPhase, widthProfile: widthProfile)
    }
}

extension WidthStop: Hashable {
    public func hash(into hasher: inout Hasher) { hasher.combine(position); hasher.combine(left); hasher.combine(right) }
}

/// A live, non-destructive effect on an object or group.
///
/// Every `blur` and `radius` is the Gaussian's standard deviation in document points, in both renderers; the
/// effect fades out over about three times that distance (`reach`).
public enum Effect: Sendable, Hashable, Codable {
    case dropShadow(offset: CGPoint, blur: Double, color: RGBAColor)
    case innerShadow(offset: CGPoint, blur: Double, color: RGBAColor)
    case outerGlow(blur: Double, color: RGBAColor)
    case gaussianBlur(radius: Double)
    case feather(radius: Double)

    /// How far the effect can paint outside the object's own bounds, in points.
    public var reach: Double {
        switch self {
        case .dropShadow(let offset, let blur, _): max(abs(offset.x), abs(offset.y)) + blur * 3
        case .outerGlow(let blur, _): blur * 3
        case .gaussianBlur(let radius): radius * 3
        case .innerShadow, .feather: 0
        }
    }
}

/// Everything about how an object is painted. Fills paint first (index 0 at the bottom), then strokes.
public struct Appearance: Sendable, Hashable, Codable {
    public var fills: [Fill]
    public var strokes: [Stroke]
    public var effects: [Effect]

    public init(fills: [Fill] = [], strokes: [Stroke] = [], effects: [Effect] = []) {
        self.fills = fills; self.strokes = strokes; self.effects = effects
    }
    public init(fill: Paint?, stroke: Stroke? = nil) {
        fills = fill.map { [Fill($0)] } ?? []; strokes = stroke.map { [$0] } ?? []; effects = []
    }

    /// Illustrator's default: white fill, 1 pt black stroke.
    public static let standard = Appearance(fill: .solid(.white), stroke: Stroke(.solid(.black), width: 1))

    /// The topmost fill: the one the Color panel and the toolbar's fill well edit.
    public var fill: Fill? {
        get { fills.last }
        set { if let newValue { if fills.isEmpty { fills = [newValue] } else { fills[fills.count - 1] = newValue } } else { fills.removeAll() } }
    }
    /// The topmost stroke.
    public var stroke: Stroke? {
        get { strokes.last }
        set { if let newValue { if strokes.isEmpty { strokes = [newValue] } else { strokes[strokes.count - 1] = newValue } } else { strokes.removeAll() } }
    }

    /// How far paint can extend beyond the geometry: stroke half-widths (with miter allowance) plus effects.
    public var outset: Double {
        var out = 0.0
        for s in strokes where s.isVisible {
            let reach = s.alignment == .center ? s.width / 2 : (s.alignment == .outside ? s.width : 0)
            let miter = s.join == .miter ? max(1, s.miterLimit) : 1.5
            let arrows = (s.startArrow != .none || s.endArrow != .none) ? s.width * 4 * s.arrowScale : 0
            out = max(out, reach * miter + arrows)
        }
        return out + effects.reduce(0) { $0 + $1.reach }
    }

    /// The appearance after its object is transformed: gradients move, stroke widths scale when asked.
    public func applying(_ t: CGAffineTransform, scaleStrokes: Bool) -> Appearance {
        var copy = self
        for i in copy.fills.indices { copy.fills[i].paint = copy.fills[i].paint.applying(t) }
        let s = Double(t.meanScale)
        for i in copy.strokes.indices {
            copy.strokes[i].paint = copy.strokes[i].paint.applying(t)
            if scaleStrokes {
                copy.strokes[i].width *= s
                copy.strokes[i].dashes = copy.strokes[i].dashes.map { $0 * s }
                copy.strokes[i].dashPhase *= s
            }
        }
        return copy
    }
}
