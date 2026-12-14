// Change detection between canvas frames: what the artwork depends on, and what the chrome depends on.
import CoreGraphics
import Foundation
import VectaCore

/// Everything the rendered artwork texture depends on besides the scene.
struct ArtworkKey: Equatable {
    var scene: ObjectIdentifier
    var slots: [CGAffineTransform]
    var viewport: Viewport
    var viewSize: CGSize
    var backingScale: Double
    var drawable: CGSize
    var pasteboard: RGBAColor
    var artboards: [Artboard]
    var outlineColor: Bool
    var proof: Bool
    /// The grid, drawn behind the artwork; nil when hidden.
    var grid: GridKey?
}

/// What the grid behind the artwork depends on besides the viewport.
struct GridKey: Equatable {
    var spacing: Double
    var subdivisions: Int
    var color: RGBAColor

    init?(_ frame: CanvasFrame, color: RGBAColor) {
        guard frame.showsGrid else { return nil }
        spacing = frame.document.settings.gridSpacing
        subdivisions = frame.document.settings.gridSubdivisions
        self.color = color
    }
}

/// Everything the chrome drawn over the artwork depends on.
struct ChromeKey: Equatable {
    var viewport: Viewport
    var viewSize: CGSize
    var backingScale: Double
    var artboards: [Artboard]
    var guides: [Guide]
    var settings: DocumentSettings
    var appearance: CanvasAppearance
    var showsGrid: Bool
    var showsGuides: Bool
    var showsLabels: Bool
    var overlay: [OverlayItem]

    static func == (a: ChromeKey, b: ChromeKey) -> Bool {
        a.viewport == b.viewport && a.viewSize == b.viewSize && a.backingScale == b.backingScale && a.artboards == b.artboards
            && a.guides == b.guides && a.settings == b.settings && a.appearance == b.appearance && a.showsGrid == b.showsGrid
            && a.showsGuides == b.showsGuides && a.showsLabels == b.showsLabels && overlayEqual(a.overlay, b.overlay)
    }

    init(_ frame: CanvasFrame) {
        viewport = frame.viewport; viewSize = frame.viewSize; backingScale = frame.backingScale
        artboards = frame.document.artboards; guides = frame.document.guides; settings = frame.document.settings
        appearance = frame.appearance; showsGrid = frame.showsGrid; showsGuides = frame.showsGuides
        showsLabels = frame.showsArtboardLabels; overlay = frame.overlay
    }
}

/// Whether two overlay lists draw the same thing.
func overlayEqual(_ a: [OverlayItem], _ b: [OverlayItem]) -> Bool {
    guard a.count == b.count else { return false }
    for (x, y) in zip(a, b) {
        switch (x, y) {
        case (.path(let p, let s), .path(let q, let t)): if p != q || s != t { return false }
        case (.rect(let r, let s), .rect(let q, let t)): if r != q || s != t { return false }
        case (.line(let a1, let b1, let s), .line(let a2, let b2, let t)): if a1 != a2 || b1 != b2 || s != t { return false }
        case (.handles(let p, let k, let c), .handles(let q, let l, let d)): if p != q || k != l || c != d { return false }
        case (.label(let s, let p), .label(let t, let q)): if s != t || p != q { return false }
        default: return false
        }
    }
    return true
}
