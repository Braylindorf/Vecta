import CoreGraphics

public func clamp<T: Comparable>(_ value: T, _ lower: T, _ upper: T) -> T { min(max(value, lower), upper) }

public extension CGPoint {
    static func + (a: CGPoint, b: CGPoint) -> CGPoint { CGPoint(x: a.x + b.x, y: a.y + b.y) }
    static func - (a: CGPoint, b: CGPoint) -> CGPoint { CGPoint(x: a.x - b.x, y: a.y - b.y) }
    static func * (a: CGPoint, s: CGFloat) -> CGPoint { CGPoint(x: a.x * s, y: a.y * s) }
    static func / (a: CGPoint, s: CGFloat) -> CGPoint { CGPoint(x: a.x / s, y: a.y / s) }
    var length: CGFloat { hypot(x, y) }
    func distance(to other: CGPoint) -> CGFloat { hypot(x - other.x, y - other.y) }
    /// Linear interpolation towards `other`.
    func mixed(with other: CGPoint, _ t: CGFloat) -> CGPoint { CGPoint(x: x + (other.x - x) * t, y: y + (other.y - y) * t) }
}

public extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }
    /// The rectangle spanned by two corner points, in any order.
    init(from a: CGPoint, to b: CGPoint) {
        self.init(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }
    /// Union that ignores null rectangles on either side.
    func unionIgnoringNull(_ other: CGRect) -> CGRect {
        if isNull { return other }
        if other.isNull { return self }
        return union(other)
    }
}

public extension CGAffineTransform {
    /// A transform applied about `pivot` instead of the origin.
    func around(_ pivot: CGPoint) -> CGAffineTransform {
        CGAffineTransform(translationX: -pivot.x, y: -pivot.y).concatenating(self)
            .concatenating(CGAffineTransform(translationX: pivot.x, y: pivot.y))
    }
    /// Geometric mean scale: how much the transform enlarges lengths on average (used to scale stroke widths).
    var meanScale: CGFloat { sqrt(abs(a * d - b * c)) }
}
