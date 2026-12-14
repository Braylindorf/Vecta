import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import VectaCore
@testable import VectaRender

/// Pixel access and image comparison for the Metal renderer's tests.
enum MetalTestSupport {
    static var context: MetalContext? { try? MetalContext.shared.get() }

    /// The image's pixels as premultiplied RGBA bytes, row-major, top row first.
    static func rgba(_ image: CGImage) -> [UInt8] {
        let w = image.width, h = image.height
        var out = [UInt8](repeating: 0, count: w * h * 4)
        out.withUnsafeMutableBytes { raw in
            let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.setBlendMode(.copy)
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return out
    }

    static func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> [Int] {
        let p = rgba(image)
        let o = (y * image.width + x) * 4
        return p[o..<(o + 4)].map(Int.init)
    }

    struct Diff: CustomStringConvertible {
        /// Largest channel difference where the reference is flat (its 3×3 neighbourhood is uniform).
        var flatMax = 0
        /// Mean channel difference over every pixel.
        var mean = 0.0
        /// Largest channel difference anywhere (edges included).
        var max = 0
        /// Share of pixels whose largest channel difference exceeds 24 levels.
        var badEdgeShare = 0.0
        var flatPixels = 0
        var description: String {
            String(format: "flatMax %d, mean %.3f, max %d, edges>24 %.4f%%, flat px %d", flatMax, mean, max, badEdgeShare * 100, flatPixels)
        }
    }

    static func diff(_ a: CGImage, _ reference: CGImage) -> Diff {
        precondition(a.width == reference.width && a.height == reference.height)
        let w = a.width, h = a.height
        let pa = rgba(a), pr = rgba(reference)
        var d = Diff()
        var total = 0
        var bad = 0
        pa.withUnsafeBufferPointer { pa in
            pr.withUnsafeBufferPointer { pr in
                // Rows of the reference where a pixel differs from its right neighbour by more than one level.
                var flatX = [Bool](repeating: false, count: w * h)
                for y in 0..<h {
                    for x in 0..<(w - 1) {
                        let o = (y * w + x) * 4
                        var same = true
                        for c in 0..<4 where abs(Int(pr[o + c]) - Int(pr[o + 4 + c])) > 1 { same = false }
                        flatX[y * w + x] = same
                    }
                }
                for y in 0..<h {
                    for x in 0..<w {
                        let o = (y * w + x) * 4
                        var m = 0
                        for c in 0..<4 {
                            let e = abs(Int(pa[o + c]) - Int(pr[o + c]))
                            m = Swift.max(m, e)
                            total += e
                        }
                        d.max = Swift.max(d.max, m)
                        if m > 24 { bad += 1 }
                        guard x > 0, y > 0, x < w - 1, y < h - 1 else { continue }
                        var flat = true
                        for dy in -1...1 {
                            let row = (y + dy) * w
                            if !flatX[row + x - 1] || !flatX[row + x] { flat = false; break }
                            if dy != 0 {
                                let q = (row + x) * 4
                                for c in 0..<4 where abs(Int(pr[q + c]) - Int(pr[o + c])) > 1 { flat = false }
                            }
                        }
                        if flat { d.flatPixels += 1; d.flatMax = Swift.max(d.flatMax, m) }
                    }
                }
            }
        }
        d.mean = Double(total) / Double(w * h * 4)
        d.badEdgeShare = Double(bad) / Double(w * h)
        return d
    }

    /// Writes images for inspection when `VECTA_RENDER_DUMP` names a directory.
    static func dump(_ name: String, _ images: [String: CGImage]) {
        guard let dir = ProcessInfo.processInfo.environment["VECTA_RENDER_DUMP"] else { return }
        for (suffix, image) in images {
            let url = URL(fileURLWithPath: dir).appendingPathComponent("\(name)-\(suffix).png")
            guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { continue }
            CGImageDestinationAddImage(dest, image, nil)
            CGImageDestinationFinalize(dest)
        }
    }

    /// Renders with both renderers and compares.
    static func compare(_ name: String, _ document: Document, region: CGRect, scale: Double = 1,
                        background: RGBAColor? = .white) throws -> Diff {
        let options = ArtworkRenderOptions(region: region, scale: scale, background: background)
        let metal = try ArtworkRasterizer.image(of: document, options: options)
        let quartz = try #require(QuartzRenderer.image(of: document, options: options))
        dump(name, ["metal": metal, "quartz": quartz])
        return diff(metal, quartz)
    }

    /// A document with one artboard and the given nodes on its only layer.
    static func document(_ nodes: [Node], size: CGSize = CGSize(width: 200, height: 200)) -> Document {
        var doc = Document(size: size)
        doc.layers[0].children = nodes
        return doc
    }

    /// A small PNG with four coloured quadrants and a translucent corner.
    static func quadrantPNG(size: Int = 32) -> Data {
        let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let half = CGFloat(size / 2)
        // CG is y-up: the top-left quadrant of the image is at y = half.
        ctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)); ctx.fill(CGRect(x: 0, y: half, width: half, height: half))
        ctx.setFillColor(CGColor(srgbRed: 0, green: 1, blue: 0, alpha: 1)); ctx.fill(CGRect(x: half, y: half, width: half, height: half))
        ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: half, height: half))
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 0, alpha: 0.5)); ctx.fill(CGRect(x: half, y: 0, width: half, height: half))
        let data = NSMutableData()
        let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        CGImageDestinationFinalize(dest)
        return data as Data
    }
}
