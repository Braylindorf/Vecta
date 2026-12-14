// OWNER: lead (contract). The path model every module shares. Keep signatures and Codable keys; add freely.
import CoreGraphics
import Foundation

/// How overlapping or nested contours decide what is inside a path.
public enum FillRule: String, Sendable, Codable, CaseIterable {
    case nonZero, evenOdd
}

/// One anchor point of a path with its two Bézier handles.
///
/// Handles are absolute positions in the path's coordinate space. A handle equal to `point` is retracted,
/// which makes that side of the anchor a straight line when the neighbouring handle is retracted too.
public struct Anchor: Sendable, Equatable, Codable {
    public enum Kind: String, Sendable, Codable {
        /// Handles move independently.
        case corner
        /// Handles stay collinear through the anchor; their lengths are independent.
        case smooth
    }

    public var point: CGPoint
    /// Control point of the segment arriving at this anchor.
    public var handleIn: CGPoint
    /// Control point of the segment leaving this anchor.
    public var handleOut: CGPoint
    public var kind: Kind

    public init(_ point: CGPoint) {
        self.point = point; handleIn = point; handleOut = point; kind = .corner
    }

    public init(point: CGPoint, handleIn: CGPoint, handleOut: CGPoint, kind: Kind = .corner) {
        self.point = point; self.handleIn = handleIn; self.handleOut = handleOut; self.kind = kind
    }

    public var hasHandleIn: Bool { handleIn != point }
    public var hasHandleOut: Bool { handleOut != point }

    public func applying(_ t: CGAffineTransform) -> Anchor {
        Anchor(point: point.applying(t), handleIn: handleIn.applying(t), handleOut: handleOut.applying(t), kind: kind)
    }
}

/// A cubic Bézier segment between two anchors. A line has `c1 == p0` and `c2 == p3`.
public struct CubicSegment: Sendable, Equatable {
    public var p0, c1, c2, p3: CGPoint
    public init(p0: CGPoint, c1: CGPoint, c2: CGPoint, p3: CGPoint) {
        self.p0 = p0; self.c1 = c1; self.c2 = c2; self.p3 = p3
    }
    public var isLine: Bool { c1 == p0 && c2 == p3 }
}

/// One contour: an ordered run of anchors, open or closed.
public struct Subpath: Sendable, Equatable, Codable {
    public var anchors: [Anchor]
    public var isClosed: Bool

    public init(anchors: [Anchor] = [], isClosed: Bool = false) {
        self.anchors = anchors; self.isClosed = isClosed
    }

    /// Number of segments: one per anchor when closed, one fewer when open.
    public var segmentCount: Int {
        anchors.count < 2 ? 0 : (isClosed ? anchors.count : anchors.count - 1)
    }

    /// The segment that starts at anchor `index` (wrapping to the first anchor when closed).
    public func segment(at index: Int) -> CubicSegment {
        let a = anchors[index], b = anchors[(index + 1) % anchors.count]
        return CubicSegment(p0: a.point, c1: a.handleOut, c2: b.handleIn, p3: b.point)
    }

    public var segments: [CubicSegment] { (0..<segmentCount).map(segment(at:)) }

    public func applying(_ t: CGAffineTransform) -> Subpath {
        Subpath(anchors: anchors.map { $0.applying(t) }, isClosed: isClosed)
    }

    /// The same contour traversed the other way.
    public func reversed() -> Subpath {
        Subpath(anchors: anchors.reversed().map {
            Anchor(point: $0.point, handleIn: $0.handleOut, handleOut: $0.handleIn, kind: $0.kind)
        }, isClosed: isClosed)
    }
}

/// A vector path: one or more contours (several make a compound path).
public struct VectorPath: Sendable, Equatable, Codable {
    public var subpaths: [Subpath]

    public init(subpaths: [Subpath] = []) { self.subpaths = subpaths }
    public init(_ subpath: Subpath) { subpaths = [subpath] }

    public var isEmpty: Bool { subpaths.allSatisfy { $0.anchors.isEmpty } }
    public var anchorCount: Int { subpaths.reduce(0) { $0 + $1.anchors.count } }

    public func applying(_ t: CGAffineTransform) -> VectorPath {
        VectorPath(subpaths: subpaths.map { $0.applying(t) })
    }

    public mutating func apply(_ t: CGAffineTransform) {
        for i in subpaths.indices {
            for j in subpaths[i].anchors.indices { subpaths[i].anchors[j] = subpaths[i].anchors[j].applying(t) }
        }
    }

    public func reversed() -> VectorPath { VectorPath(subpaths: subpaths.map { $0.reversed() }) }

    public static func + (a: VectorPath, b: VectorPath) -> VectorPath { VectorPath(subpaths: a.subpaths + b.subpaths) }
}

/// Addresses one anchor of a path.
public struct AnchorIndex: Sendable, Hashable, Codable, Comparable {
    public var subpath: Int
    public var anchor: Int
    public init(subpath: Int, anchor: Int) { self.subpath = subpath; self.anchor = anchor }
    public static func < (a: AnchorIndex, b: AnchorIndex) -> Bool {
        (a.subpath, a.anchor) < (b.subpath, b.anchor)
    }
}

public extension VectorPath {
    subscript(index: AnchorIndex) -> Anchor {
        get { subpaths[index.subpath].anchors[index.anchor] }
        set { subpaths[index.subpath].anchors[index.anchor] = newValue }
    }
    /// Every anchor index in order.
    var anchorIndices: [AnchorIndex] {
        subpaths.indices.flatMap { s in subpaths[s].anchors.indices.map { AnchorIndex(subpath: s, anchor: $0) } }
    }
}

/// A position along a path: a parameter on one segment.
public struct PathLocation: Sendable, Equatable {
    public var subpath: Int
    /// Index of the segment's first anchor.
    public var segment: Int
    /// Bézier parameter, 0…1.
    public var t: Double
    public var point: CGPoint
    /// Distance from the query point when this came from a nearest-point query.
    public var distance: Double
    public init(subpath: Int, segment: Int, t: Double, point: CGPoint, distance: Double = 0) {
        self.subpath = subpath; self.segment = segment; self.t = t; self.point = point; self.distance = distance
    }
}

/// A flattened contour.
public struct Polyline: Sendable, Equatable {
    public var points: [CGPoint]
    public var isClosed: Bool
    public init(points: [CGPoint] = [], isClosed: Bool = false) { self.points = points; self.isClosed = isClosed }
}
