// OWNER: lead (contract). Raw values are persisted in preferences: add, don't rename.
import VectaCore

public enum ToolID: String, Sendable, CaseIterable, Codable {
    case selection, directSelection
    case pen, addAnchor, deleteAnchor, anchorPoint, curvature
    case type
    case line, rectangle, roundedRectangle, ellipse, polygon, star
    case pencil, brush, eraser, scissors, knife
    case rotate, scale, reflect, shear
    case shapeBuilder, gradient, eyedropper
    case artboard, hand, zoom

    public var title: String {
        switch self {
        case .selection: "Selection"
        case .directSelection: "Direct Selection"
        case .pen: "Pen"
        case .addAnchor: "Add Anchor Point"
        case .deleteAnchor: "Delete Anchor Point"
        case .anchorPoint: "Anchor Point"
        case .curvature: "Curvature"
        case .type: "Type"
        case .line: "Line Segment"
        case .rectangle: "Rectangle"
        case .roundedRectangle: "Rounded Rectangle"
        case .ellipse: "Ellipse"
        case .polygon: "Polygon"
        case .star: "Star"
        case .pencil: "Pencil"
        case .brush: "Paintbrush"
        case .eraser: "Eraser"
        case .scissors: "Scissors"
        case .knife: "Knife"
        case .rotate: "Rotate"
        case .scale: "Scale"
        case .reflect: "Reflect"
        case .shear: "Shear"
        case .shapeBuilder: "Shape Builder"
        case .gradient: "Gradient"
        case .eyedropper: "Eyedropper"
        case .artboard: "Artboard"
        case .hand: "Hand"
        case .zoom: "Zoom"
        }
    }

    /// Illustrator's single-key shortcut, as typed ("V", "A", "+", "\\"); `shift` marks Shift-letter shortcuts.
    public var shortcut: (key: String, shift: Bool)? {
        switch self {
        case .selection: ("v", false)
        case .directSelection: ("a", false)
        case .pen: ("p", false)
        case .addAnchor: ("=", false)
        case .deleteAnchor: ("-", false)
        case .anchorPoint: ("c", true)
        case .curvature: ("`", true)
        case .type: ("t", false)
        case .line: ("\\", false)
        case .rectangle: ("m", false)
        case .ellipse: ("l", false)
        case .pencil: ("n", false)
        case .brush: ("b", false)
        case .eraser: ("e", true)
        case .scissors: ("c", false)
        case .rotate: ("r", false)
        case .scale: ("s", false)
        case .reflect: ("o", false)
        case .shapeBuilder: ("m", true)
        case .gradient: ("g", false)
        case .eyedropper: ("i", false)
        case .artboard: ("o", true)
        case .hand: ("h", false)
        case .zoom: ("z", false)
        case .roundedRectangle, .polygon, .star, .knife, .shear: nil
        }
    }

    /// SF Symbol shown in the tool palette.
    public var symbol: String {
        switch self {
        case .selection: "cursorarrow"
        case .directSelection: "cursorarrow.rays"
        case .pen: "pencil.tip"
        case .addAnchor: "plus.circle"
        case .deleteAnchor: "minus.circle"
        case .anchorPoint: "point.topleft.down.to.point.bottomright.curvepath"
        case .curvature: "point.bottomleft.forward.to.point.topright.scurvepath"
        case .type: "textformat"
        case .line: "line.diagonal"
        case .rectangle: "rectangle"
        case .roundedRectangle: "app"
        case .ellipse: "circle"
        case .polygon: "hexagon"
        case .star: "star"
        case .pencil: "pencil"
        case .brush: "paintbrush.pointed"
        case .eraser: "eraser"
        case .scissors: "scissors"
        case .knife: "line.diagonal.arrow"
        case .rotate: "arrow.trianglehead.clockwise.rotate.90"
        case .scale: "arrow.up.left.and.arrow.down.right"
        case .reflect: "arrow.left.and.right.righttriangle.left.righttriangle.right"
        case .shear: "skew"
        case .shapeBuilder: "square.on.circle"
        case .gradient: "square.lefthalf.filled"
        case .eyedropper: "eyedropper"
        case .artboard: "rectangle.dashed"
        case .hand: "hand.raised"
        case .zoom: "magnifyingglass"
        }
    }

    /// Palette layout: each inner array is one slot; the first entry shows, the rest are in its flyout.
    public static let paletteGroups: [[ToolID]] = [
        [.selection], [.directSelection],
        [.pen, .addAnchor, .deleteAnchor, .anchorPoint, .curvature],
        [.type],
        [.line],
        [.rectangle, .roundedRectangle, .ellipse, .polygon, .star],
        [.pencil, .brush],
        [.eraser, .scissors, .knife],
        [.rotate, .reflect], [.scale, .shear],
        [.shapeBuilder], [.gradient], [.eyedropper],
        [.artboard], [.hand], [.zoom],
    ]
}

/// Settings shared by tools and shown in the control bar and preferences.
public struct ToolOptions: Sendable, Equatable, Codable {
    public var polygonSides = 6
    public var starPoints = 5
    /// Inner radius of a new star as a fraction of the outer radius.
    public var starInnerRatio = 0.5
    public var cornerRadius = 12.0
    /// Pencil smoothing: the fitting tolerance in screen points (higher = smoother, fewer anchors).
    public var pencilFidelity = 2.5
    /// Paintbrush stroke width in points and its pressure/speed taper.
    public var brushWidth = 4.0
    public var eraserWidth = 16.0
    /// Distance arrow keys move the selection, in points.
    public var keyboardIncrement = 1.0
    /// Angle Shift constrains to, in degrees.
    public var constrainAngle = 45.0
    public var smartGuides = true
    public var snapToGrid = false
    public var snapToPoint = true
    public var snapToGuides = true
    /// Snap radius in screen points.
    public var snapTolerance = 6.0
    /// Scale stroke widths and effects with objects.
    public var scaleStrokes = false
    /// Show the transform bounding box with the Selection tool.
    public var showBoundingBox = true
    /// Shape Builder treats a gap no wider than `shapeBuilderGapLength` between an open path's end and another
    /// edge as closed, so nearly closed areas become regions.
    public var shapeBuilderGapDetection = false
    /// The widest gap Shape Builder closes, in points (Illustrator's small, medium and large are 3, 6 and 12).
    public var shapeBuilderGapLength = 3.0
    public init() {}

    private enum CodingKeys: String, CodingKey {
        case polygonSides, starPoints, starInnerRatio, cornerRadius, pencilFidelity, brushWidth, eraserWidth, keyboardIncrement, constrainAngle, smartGuides, snapToGrid, snapToPoint, snapToGuides, snapTolerance, scaleStrokes, showBoundingBox, shapeBuilderGapDetection, shapeBuilderGapLength
    }

    /// Saved preferences from an older build lack newer options: every field falls back to its default
    /// instead of failing the whole decode. Add each new field here and to `CodingKeys`.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        polygonSides = try c.decodeIfPresent(Int.self, forKey: .polygonSides) ?? polygonSides
        starPoints = try c.decodeIfPresent(Int.self, forKey: .starPoints) ?? starPoints
        starInnerRatio = try c.decodeIfPresent(Double.self, forKey: .starInnerRatio) ?? starInnerRatio
        cornerRadius = try c.decodeIfPresent(Double.self, forKey: .cornerRadius) ?? cornerRadius
        pencilFidelity = try c.decodeIfPresent(Double.self, forKey: .pencilFidelity) ?? pencilFidelity
        brushWidth = try c.decodeIfPresent(Double.self, forKey: .brushWidth) ?? brushWidth
        eraserWidth = try c.decodeIfPresent(Double.self, forKey: .eraserWidth) ?? eraserWidth
        keyboardIncrement = try c.decodeIfPresent(Double.self, forKey: .keyboardIncrement) ?? keyboardIncrement
        constrainAngle = try c.decodeIfPresent(Double.self, forKey: .constrainAngle) ?? constrainAngle
        smartGuides = try c.decodeIfPresent(Bool.self, forKey: .smartGuides) ?? smartGuides
        snapToGrid = try c.decodeIfPresent(Bool.self, forKey: .snapToGrid) ?? snapToGrid
        snapToPoint = try c.decodeIfPresent(Bool.self, forKey: .snapToPoint) ?? snapToPoint
        snapToGuides = try c.decodeIfPresent(Bool.self, forKey: .snapToGuides) ?? snapToGuides
        snapTolerance = try c.decodeIfPresent(Double.self, forKey: .snapTolerance) ?? snapTolerance
        scaleStrokes = try c.decodeIfPresent(Bool.self, forKey: .scaleStrokes) ?? scaleStrokes
        showBoundingBox = try c.decodeIfPresent(Bool.self, forKey: .showBoundingBox) ?? showBoundingBox
        shapeBuilderGapDetection = try c.decodeIfPresent(Bool.self, forKey: .shapeBuilderGapDetection) ?? shapeBuilderGapDetection
        shapeBuilderGapLength = try c.decodeIfPresent(Double.self, forKey: .shapeBuilderGapLength) ?? shapeBuilderGapLength
    }
}
