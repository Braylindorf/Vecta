// Swift mirrors of the structures the shaders read, and the transforms that feed them.
import CoreGraphics
import Foundation
import Metal
import simd
import VectaCore

/// `PathPoint` in the shaders: a point relative to its chunk's origin and the index of its contour's first
/// point with flags. 12 bytes.
struct PathPoint {
    var x: Float
    var y: Float
    var info: UInt32

    static let startMask: UInt32 = 0x0FFF_FFFF
    /// No fan triangle starts at this point (first and last point of a contour).
    static let noTriangle: UInt32 = 0x8000_0000
    /// No hairline segment starts at this point (last point of an open contour).
    static let segmentNone: UInt32 = 0x4000_0000
    /// The hairline segment from this point returns to the contour's first point.
    static let segmentClose: UInt32 = 0x2000_0000
    /// Most points one chunk can hold.
    static let maxPerChunk = Int(startMask)
}

/// `CoverItem` in the shaders: one painted item's cover rectangle and paint. 64 bytes.
///
/// `params` is (kind + flags, radial aspect ratio, ramp row, blend mode); a gradient's `color.w` is its opacity.
/// For solids, `gradient.xyz` retains straight RGB for exact proofing regardless of opacity.
struct CoverItem {
    var bounds: SIMD4<Float>
    var color: SIMD4<Float>
    var gradient: SIMD4<Float>
    var params: SIMD4<Float>

    /// Added to the kind for press colours, which keep their existing preview.
    static let pressFlag: Float = 4
}

/// `DrawUniforms` in the shaders. 80 bytes.
struct DrawUniforms {
    var color = SIMD4<Float>(repeating: 0)
    var m0 = SIMD2<Float>(1, 0)
    var m1 = SIMD2<Float>(0, 1)
    var m2 = SIMD2<Float>(0, 0)
    var ndcScale = SIMD2<Float>(1, 1)
    var ndcOffset = SIMD2<Float>(-1, 1)
    var extra = SIMD2<Float>(0, 0)
    var width: Float = 1
    var opacity: Float = 1
    var blendMode: UInt32 = 0
    /// Hairlines: bit 0 extends line ends.
    var flags: UInt32 = 0

    /// Uniforms for geometry in local units mapped to device pixels by `transform`, drawn into a target of
    /// `size` pixels. The transform is computed in Double and only its result is rounded to Float.
    init(_ transform: CGAffineTransform, target size: (width: Int, height: Int)) {
        m0 = SIMD2(Float(transform.a), Float(transform.b))
        m1 = SIMD2(Float(transform.c), Float(transform.d))
        m2 = SIMD2(Float(transform.tx), Float(transform.ty))
        ndcScale = SIMD2(2 / Float(max(size.width, 1)), -2 / Float(max(size.height, 1)))
        ndcOffset = SIMD2(-1, 1)
    }

    /// Uniforms for a device-pixel rectangle (`rect_vertex`).
    init(rect: CGRect, target size: (width: Int, height: Int)) {
        self.init(CGAffineTransform(a: rect.width, b: 0, c: 0, d: rect.height, tx: rect.minX, ty: rect.minY), target: size)
    }
}

/// `HandleInstance` in the shaders. 64 bytes.
struct HandleInstance {
    var center: SIMD2<Float>
    var radius: Float
    var shape: UInt32
    var fill: SIMD4<Float>
    var stroke: SIMD4<Float>
    var strokeWidth: Float
    var dot: Float
    var pad = SIMD2<Float>(0, 0)
}

/// `EffectParams` in the shaders. 48 bytes.
struct EffectParams {
    var color: SIMD4<Float>
    var offset: SIMD2<Float>
    var blurUV: SIMD2<Float>
    var kind: UInt32
    var pad1: UInt32 = 0, pad2: UInt32 = 0, pad3: UInt32 = 0
}

extension RGBAColor {
    /// Premultiplied components with an extra opacity factor.
    func premultiplied(_ opacity: Double = 1) -> SIMD4<Float> {
        let alpha = clamp(a * opacity, 0, 1)
        return SIMD4(Float(clamp(r, 0, 1) * alpha), Float(clamp(g, 0, 1) * alpha), Float(clamp(b, 0, 1) * alpha), Float(alpha))
    }
}

/// An integer pixel rectangle.
struct PixelRect: Equatable, Hashable, Sendable {
    var x: Int, y: Int, width: Int, height: Int
    var isEmpty: Bool { width <= 0 || height <= 0 }
    var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }

    /// The smallest pixel rectangle containing `rect`, or an empty one for a null or empty rect.
    init(enclosing rect: CGRect) {
        guard !rect.isNull, !rect.isInfinite, rect.width > 0, rect.height > 0,
              rect.minX.isFinite, rect.minY.isFinite, rect.maxX.isFinite, rect.maxY.isFinite else {
            x = 0; y = 0; width = 0; height = 0; return
        }
        let limit = 1e9
        let x0 = Int(max(-limit, min(limit, rect.minX)).rounded(.down))
        let y0 = Int(max(-limit, min(limit, rect.minY)).rounded(.down))
        let x1 = Int(max(-limit, min(limit, rect.maxX)).rounded(.up))
        let y1 = Int(max(-limit, min(limit, rect.maxY)).rounded(.up))
        x = x0; y = y0; width = x1 - x0; height = y1 - y0
    }
    init(x: Int, y: Int, width: Int, height: Int) { self.x = x; self.y = y; self.width = width; self.height = height }

    func intersection(_ o: PixelRect) -> PixelRect {
        let x0 = max(x, o.x), y0 = max(y, o.y)
        let x1 = min(x + width, o.x + o.width), y1 = min(y + height, o.y + o.height)
        return PixelRect(x: x0, y: y0, width: max(0, x1 - x0), height: max(0, y1 - y0))
    }
    func insetBy(_ d: Int) -> PixelRect { PixelRect(x: x + d, y: y + d, width: width - 2 * d, height: height - 2 * d) }
}

extension CGRect {
    /// Whether two rectangles overlap or touch.
    func touches(_ o: CGRect) -> Bool { minX <= o.maxX && o.minX <= maxX && minY <= o.maxY && o.minY <= maxY }
}

/// The composition of live transforms along a chain of nested nodes (outermost first).
func composedTransform(_ chain: [NodeID], live: [NodeID: CGAffineTransform]) -> CGAffineTransform {
    var t = CGAffineTransform.identity
    // The innermost transform applies to the geometry first.
    for id in chain.reversed() { if let m = live[id] { t = t.concatenating(m) } }
    return t
}
