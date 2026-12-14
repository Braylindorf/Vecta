// OWNER: lead (contract). What the UI and IO hand to the renderers. Add fields with defaults; keep the rest.
import CoreGraphics
import Foundation
import VectaCore

/// Colours of the canvas chrome, resolved by the UI from the Aurora theme for the current appearance.
public struct CanvasAppearance: Sendable, Equatable {
    public var pasteboard: RGBAColor
    public var artboardBorder: RGBAColor
    public var artboardLabel: RGBAColor
    public var accent: RGBAColor
    public var guide: RGBAColor
    public var smartGuide: RGBAColor
    public var grid: RGBAColor
    public var isDark: Bool

    public init(pasteboard: RGBAColor = RGBAColor(hex: 0x2A2A2A), artboardBorder: RGBAColor = RGBAColor(white: 0, a: 0.35),
                artboardLabel: RGBAColor = RGBAColor(white: 0.75), accent: RGBAColor = RGBAColor(hex: 0x4F80FF),
                guide: RGBAColor = RGBAColor(hex: 0x2EC4C4), smartGuide: RGBAColor = RGBAColor(hex: 0xFF4FD8),
                grid: RGBAColor = RGBAColor(white: 0.5, a: 0.35), isDark: Bool = true) {
        self.pasteboard = pasteboard; self.artboardBorder = artboardBorder; self.artboardLabel = artboardLabel
        self.accent = accent; self.guide = guide; self.smartGuide = smartGuide; self.grid = grid; self.isDark = isDark
    }
}

/// Everything needed to draw one frame of a document window's canvas.
public struct CanvasFrame: Sendable {
    public var document: Document
    public var viewport: Viewport
    /// Canvas size in view points.
    public var viewSize: CGSize
    /// Device pixels per view point.
    public var backingScale: Double
    /// Display-only transforms applied to these nodes (and everything inside them) on top of their stored
    /// geometry. Tools set them during drags so moving a selection re-uses cached geometry.
    public var liveTransforms: [NodeID: CGAffineTransform]
    /// Nodes not drawn this frame (a text object while its inline editor is open).
    public var hiddenNodes: Set<NodeID>
    /// Tool feedback, drawn above the artwork at a constant screen size.
    public var overlay: [OverlayItem]
    public var appearance: CanvasAppearance
    /// Draw every object as a thin outline instead of painting it (View ▸ Outline).
    public var outlineMode: Bool
    public var showsGrid: Bool
    public var showsGuides: Bool
    public var showsArtboardLabels: Bool
    /// When set, everything outside this group is dimmed (isolation mode).
    public var isolatedGroup: NodeID?
    /// Show a press proof: RGB colours and placed images are displayed as the document's CMYK profile would
    /// print them (View ▸ Proof Colors). Colours that carry ink values are always shown through that profile.
    public var proofColors = false

    public init(document: Document, viewport: Viewport, viewSize: CGSize, backingScale: Double = 2,
                liveTransforms: [NodeID: CGAffineTransform] = [:], hiddenNodes: Set<NodeID> = [],
                overlay: [OverlayItem] = [], appearance: CanvasAppearance = CanvasAppearance(),
                outlineMode: Bool = false, showsGrid: Bool = false, showsGuides: Bool = true,
                showsArtboardLabels: Bool = true, isolatedGroup: NodeID? = nil) {
        self.document = document; self.viewport = viewport; self.viewSize = viewSize; self.backingScale = backingScale
        self.liveTransforms = liveTransforms; self.hiddenNodes = hiddenNodes; self.overlay = overlay
        self.appearance = appearance; self.outlineMode = outlineMode; self.showsGrid = showsGrid
        self.showsGuides = showsGuides; self.showsArtboardLabels = showsArtboardLabels; self.isolatedGroup = isolatedGroup
    }
}

/// What a frame cost, for the Performance HUD and benchmarks.
public struct RenderStats: Sendable, Equatable {
    public var cpuMilliseconds: Double = 0
    public var drawCalls: Int = 0
    public var visibleNodes: Int = 0
    public var triangles: Int = 0
    public init() {}
}

/// Options for rendering artwork outside the canvas (export, thumbnails, clipboard images).
public struct ArtworkRenderOptions: Sendable {
    /// The document-space rectangle to render.
    public var region: CGRect
    /// Output pixels per document point.
    public var scale: Double
    /// Painted behind the artwork; nil leaves it transparent.
    public var background: RGBAColor?
    /// Only these nodes (and their contents) are drawn; nil draws everything visible.
    public var only: Set<NodeID>?
    /// Show a press proof, as `CanvasFrame.proofColors` does: RGB colours, the background and placed images
    /// as the document's CMYK profile would print them.
    public var proofColors = false
    public init(region: CGRect, scale: Double = 1, background: RGBAColor? = nil, only: Set<NodeID>? = nil) {
        self.region = region; self.scale = scale; self.background = background; self.only = only
    }
    /// Output size in pixels.
    public var pixelSize: (width: Int, height: Int) {
        (max(1, Int((region.width * scale).rounded(.up))), max(1, Int((region.height * scale).rounded(.up))))
    }
}

public enum RenderError: Error, CustomStringConvertible {
    case noDevice
    case shaderCompile(String)
    case allocation(String)
    case commandFailure(String)
    public var description: String {
        switch self {
        case .noDevice: "This Mac has no Metal device."
        case .shaderCompile(let m): "Shader compile failed: \(m)"
        case .allocation(let m): "Couldn't allocate \(m)."
        case .commandFailure(let m): "Rendering failed: \(m)"
        }
    }
}
