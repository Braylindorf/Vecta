// OWNER: lead (contract). The vocabulary tools use to describe on-canvas feedback. VectaTools produces
// these; VectaRender draws them above the artwork at a constant screen size.
import CoreGraphics
import Foundation

/// How an overlay line or shape is drawn. Widths are in screen points and do not scale with zoom.
public struct OverlayStyle: Sendable, Hashable {
    public enum Role: String, Sendable {
        /// Selection outlines and bounding boxes: the layer's selection colour.
        case selection
        /// A path being drawn or a live preview of an edit.
        case preview
        /// Smart guides and snapping hints.
        case smartGuide
        /// Ruler guides.
        case guide
        /// Marquee rectangle (drawn with a translucent fill).
        case marquee
        /// Artboard frames in the Artboard tool.
        case artboard
        /// Bézier handle stems.
        case handleLine
    }
    public var role: Role
    /// Overrides the role's default colour (e.g. the selected object's layer colour).
    public var color: RGBAColor?
    public var width: Double
    public var isDashed: Bool
    public init(_ role: Role, color: RGBAColor? = nil, width: Double = 1, isDashed: Bool = false) {
        self.role = role; self.color = color; self.width = width; self.isDashed = isDashed
    }
    public static let selection = OverlayStyle(.selection)
    public static let preview = OverlayStyle(.preview)
    public static let smartGuide = OverlayStyle(.smartGuide)
    public static let marquee = OverlayStyle(.marquee)
}

public enum OverlayHandle: String, Sendable {
    /// Unselected anchor: hollow square.
    case anchor
    /// Selected anchor: filled square.
    case anchorSelected
    /// Bézier control handle: small filled circle.
    case control
    /// Bounding-box resize handle: hollow square, slightly larger.
    case bounds
    /// Centre point / rotation pivot: crosshair circle.
    case pivot
    /// Live-shape widget (corner radius): circle with a dot.
    case widget
    /// Gradient stop on the canvas annotator: circle filled with `color`.
    case gradientStop
}

/// One piece of feedback drawn above the artwork. Geometry is in document coordinates unless noted.
public enum OverlayItem: Sendable {
    case path(VectorPath, OverlayStyle)
    case rect(CGRect, OverlayStyle)
    case line(from: CGPoint, to: CGPoint, OverlayStyle)
    /// Handles drawn at a fixed screen size. `color` tints them (the layer colour); nil uses the default.
    case handles([CGPoint], OverlayHandle, color: RGBAColor?)
    /// Small text label near a document point ("W: 120 pt  H: 80 pt", "45°", "intersect").
    case label(String, at: CGPoint)
}

/// The pointer shape a tool asks for.
public enum ToolCursor: String, Sendable, Equatable {
    case arrow, directArrow, crosshair, hand, closedHand, move, text, eyedropper, zoomIn, zoomOut, notAllowed
    case pen, penAdd, penRemove, penClose, penContinue, penConvert
    case resizeHorizontal, resizeVertical, resizeDiagonalDown, resizeDiagonalUp, rotate
    case pencil, scissors, eraser
}
