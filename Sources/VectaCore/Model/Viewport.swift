// OWNER: lead (contract).
import CoreGraphics
import Foundation

/// How a document is shown in a canvas view. View space is points, origin top-left, y down.
public struct Viewport: Sendable, Equatable {
    /// View points per document point (1 = 100%).
    public var zoom: Double
    /// Document point displayed at the view's centre.
    public var center: CGPoint

    public init(zoom: Double = 1, center: CGPoint = .zero) { self.zoom = zoom; self.center = center }

    public static let minZoom = 0.01
    public static let maxZoom = 640.0
    /// Illustrator's zoom steps.
    public static let zoomSteps: [Double] = [0.01, 0.02, 0.03, 0.04, 0.0625, 0.0833, 0.125, 0.1667, 0.25, 0.3333, 0.5,
                                             0.6667, 1, 1.5, 2, 3, 4, 6, 8, 12, 16, 24, 32, 48, 64, 96, 128, 240, 480, 640]

    /// Document → view transform.
    public func transform(viewSize: CGSize) -> CGAffineTransform {
        CGAffineTransform(translationX: viewSize.width / 2, y: viewSize.height / 2)
            .scaledBy(x: zoom, y: zoom)
            .translatedBy(x: -center.x, y: -center.y)
    }
    public func documentToView(_ p: CGPoint, viewSize: CGSize) -> CGPoint { p.applying(transform(viewSize: viewSize)) }
    public func viewToDocument(_ p: CGPoint, viewSize: CGSize) -> CGPoint { p.applying(transform(viewSize: viewSize).inverted()) }
    /// The part of the document visible in a view of `viewSize`.
    public func visibleRect(viewSize: CGSize) -> CGRect {
        CGRect(x: center.x - viewSize.width / zoom / 2, y: center.y - viewSize.height / zoom / 2,
               width: viewSize.width / zoom, height: viewSize.height / zoom)
    }

    /// The viewport that fits `rect` into `viewSize` with `padding` view points on each side.
    public static func fit(_ rect: CGRect, in viewSize: CGSize, padding: CGFloat = 40, maxZoom: Double = 64) -> Viewport {
        guard !rect.isNull, rect.width > 0 || rect.height > 0 else { return Viewport() }
        let w = max(viewSize.width - padding * 2, 1), h = max(viewSize.height - padding * 2, 1)
        let z = min(w / max(rect.width, 0.001), h / max(rect.height, 0.001))
        return Viewport(zoom: clamp(Double(z), minZoom, maxZoom), center: rect.center)
    }

    /// Zooms to `newZoom` keeping the document point under `anchor` (view coordinates) fixed.
    public mutating func zoom(to newZoom: Double, anchor: CGPoint, viewSize: CGSize) {
        let docPt = viewToDocument(anchor, viewSize: viewSize)
        zoom = clamp(newZoom, Self.minZoom, Self.maxZoom)
        let after = documentToView(docPt, viewSize: viewSize)
        pan(by: CGPoint(x: anchor.x - after.x, y: anchor.y - after.y))
    }
    /// Pans by a view-space delta.
    public mutating func pan(by viewDelta: CGPoint) {
        center.x -= viewDelta.x / zoom
        center.y -= viewDelta.y / zoom
    }
    public func nextZoomStep(up: Bool) -> Double {
        if up { return Self.zoomSteps.first { $0 > zoom * 1.001 } ?? Self.maxZoom }
        return Self.zoomSteps.last { $0 < zoom * 0.999 } ?? Self.minZoom
    }
}
