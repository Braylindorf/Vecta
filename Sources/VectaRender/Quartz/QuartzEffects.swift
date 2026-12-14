import Accelerate
import CoreGraphics
import Foundation
import VectaCore

enum QuartzEffects {
    static func draw(_ node: Node, in context: CGContext, env: QuartzRenderer.Environment,
                     content: (CGContext, QuartzRenderer.Environment) -> Void) {
        let effects = node.appearance.effects
        let halo = effects.reduce(2.0) { padding, effect in
            switch effect {
            case .innerShadow(let offset, let blur, _): padding + max(abs(offset.x), abs(offset.y)) + max(0, blur) * 3
            case .feather(let radius): padding + max(0, radius) * 3
            default: padding + max(0, effect.reach)
            }
        }
        let bounds = contentBounds(node, env: env).insetBy(dx: -halo, dy: -halo)
        let visible = context.boundingBoxOfClipPath.insetBy(dx: -halo, dy: -halo)
        let region = bounds.intersection(visible)
        guard !region.isEmpty, !region.isInfinite, halo.isFinite else { return }
        let ctm = context.ctm
        let magnification = max(hypot(ctm.a, ctm.b), hypot(ctm.c, ctm.d))
        let budget = min(4096 / max(region.width, region.height), sqrt(4_194_304 / (region.width * region.height)))
        let scale = min(max(magnification, 2), budget)
        guard scale.isFinite, scale > 0 else { content(context, env); return }
        let width = Int((region.width * scale).rounded(.up))
        let height = Int((region.height * scale).rounded(.up))
        let shadowsOnly = effects.allSatisfy {
            switch $0 { case .dropShadow, .outerGlow: true; default: false }
        }
        let hasInkEffect = effects.contains {
            switch $0 {
            case .dropShadow(_, _, let color), .outerGlow(_, let color), .innerShadow(_, _, let color): color.inks != nil
            case .gaussianBlur, .feather: false
            }
        }
        let cmyk = env.colors.destination == .print && !env.effectsInRGB
            && (env.document.colorSettings.mode == .cmyk || hasInkEffect
                || (!shadowsOnly && hasInkContent(node, document: env.document)))
        let space = cmyk ? env.colors.cmykSpace : env.colors.rgbSpace
        let raster = EffectRaster(width: width, height: height, scale: scale, channels: cmyk ? 5 : 4)
        func bitmap(in space: CGColorSpace, alpha: CGImageAlphaInfo, environment: QuartzRenderer.Environment) -> [UInt8]? {
            guard let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                         space: space, bitmapInfo: alpha.rawValue), let bytes = bitmap.data else { return nil }
            bitmap.translateBy(x: 0, y: CGFloat(height))
            bitmap.scaleBy(x: scale, y: -scale)
            bitmap.translateBy(x: -region.minX, y: -region.minY)
            content(bitmap, environment)
            return Array(UnsafeRawBufferPointer(start: bytes, count: width * height * 4))
        }
        // Quartz has no CMYK-alpha bitmap context. The RGB pass supplies only alpha. Draw
        // the same artwork over zero-ink paper in CMYK for premultiplied process values.
        var maskEnv = env
        maskEnv.effectsInRGB = true
        guard width > 0, height > 0, let rgba = bitmap(in: env.colors.rgbSpace, alpha: .premultipliedLast, environment: maskEnv) else {
            content(context, env)
            return
        }
        var source = rgba
        if cmyk {
            source = [UInt8](repeating: 0, count: width * height * 5)
            if !shadowsOnly {
                guard let process = bitmap(in: space, alpha: .none, environment: env) else { content(context, env); return }
                for i in 0..<(width * height) {
                    for channel in 0..<4 { source[i * 5 + channel] = process[i * 4 + channel] }
                }
            }
            for i in 0..<(width * height) { source[i * 5 + 4] = rgba[i * 4 + 3] }
        }
        func components(_ color: RGBAColor) -> [CGFloat] {
            let output = env.colors.resolvedSolid(color, for: cmyk ? .print : .screen)
            if let outputSpace = output.colorSpace, outputSpace == space, let values = output.components { return values }
            if let converted = output.converted(to: space, intent: .relativeColorimetric, options: nil)?.components,
               converted.count == raster.channels { return converted }
            return Array(repeating: 0, count: raster.channels)
        }
        var result = shadowsOnly ? [UInt8](repeating: 0, count: source.count) : source
        for effect in effects {
            switch effect {
            case .dropShadow(let offset, let blur, let color):
                raster.shadow(over: &result, source: shadowsOnly ? source : nil, offset: offset, radius: blur, color: components(color))
            case .outerGlow(let blur, let color):
                raster.shadow(over: &result, source: shadowsOnly ? source : nil, offset: .zero, radius: blur, color: components(color))
            case .innerShadow(let offset, let blur, let color):
                raster.innerShadow(over: &result, offset: offset, radius: blur, color: components(color))
            case .gaussianBlur(let radius):
                result = raster.blurred(result, radius: radius, channels: raster.channels)
            case .feather(let radius) where radius > 0:
                raster.feather(&result, radius: radius)
            case .feather: break
            }
        }
        let outputSpace = env.colors.embedProfiles ? space : (QuartzColor.deviceSpace(for: space) ?? space)
        guard let processed = raster.image(result, space: outputSpace) else {
            content(context, env)
            return
        }
        context.saveGState()
        context.translateBy(x: region.minX, y: region.minY + Double(height) / scale)
        context.scaleBy(x: 1 / scale, y: -1 / scale)
        context.interpolationQuality = .high
        context.draw(processed, in: CGRect(x: 0, y: 0, width: width, height: height))
        context.restoreGState()
        if shadowsOnly { content(context, env) }
    }

    private static func hasInkContent(_ node: Node, document: Document) -> Bool {
        func usesInks(_ paint: Paint) -> Bool {
            switch paint {
            case .solid(let color): color.inks != nil
            case .gradient(let gradient): gradient.stops.allSatisfy { $0.color.inks != nil }
            }
        }
        if node.appearance.fills.contains(where: { $0.isVisible && usesInks($0.paint) })
            || node.appearance.strokes.contains(where: { $0.isVisible && usesInks($0.paint) }) { return true }
        switch node.content {
        case .path: return false
        case .text(let text): return text.runs.contains { $0.style.fill.map(usesInks) == true }
        case .image(let image): return document.assets[image.asset]?.colorInfo.isCMYK == true
        case .group(let group):
            let children = group.isClipGroup ? group.children.dropLast() : group.children[...]
            return children.contains { $0.isVisible && hasInkContent($0, document: document) }
        }
    }

    private static func contentBounds(_ node: Node, env: QuartzRenderer.Environment) -> CGRect {
        guard case .group(let group) = node.content else {
            return node.geometryBounds.insetBy(dx: -node.appearance.outset, dy: -node.appearance.outset)
        }
        if group.isClipGroup, let clip = group.children.last {
            return clip.geometryBounds.applying(env.live[clip.id] ?? .identity)
        }
        return group.children.reduce(CGRect.null) { bounds, child in
            guard child.isVisible, !env.hidden.contains(child.id) else { return bounds }
            let rect = contentBounds(child, env: env).insetBy(dx: -child.appearance.outset, dy: -child.appearance.outset)
            return bounds.union(rect.applying(env.live[child.id] ?? .identity))
        }
    }
}

private struct EffectRaster {
    let width: Int
    let height: Int
    let scale: Double
    let channels: Int

    func image(_ pixels: [UInt8], space: CGColorSpace) -> CGImage? {
        if channels == 4 { return image(pixels, space: space, count: 4, alpha: .premultipliedLast) }
        let mask = alpha(pixels)
        var process = [UInt8](repeating: 0, count: width * height * 4)
        for i in mask.indices where mask[i] > 0 {
            for channel in 0..<4 {
                let amount = Int(pixels[i * 5 + channel]) * 255 / Int(mask[i])
                process[i * 4 + channel] = UInt8(clamping: amount)
            }
        }
        guard let colorImage = image(process, space: space, count: 4, alpha: .none),
              let maskImage = image(mask, space: CGColorSpaceCreateDeviceGray(), count: 1, alpha: .none) else { return nil }
        return colorImage.masking(maskImage)
    }

    private func image(_ pixels: [UInt8], space: CGColorSpace, count: Int, alpha: CGImageAlphaInfo) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8 * count,
                       bytesPerRow: width * count, space: space, bitmapInfo: CGBitmapInfo(rawValue: alpha.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Three box convolutions approximate a Gaussian while keeping filter work bounded by the raster size.
    func blurred(_ pixels: [UInt8], radius: Double, channels: Int) -> [UInt8] {
        let sigma = min(radius * scale, 512)
        guard sigma.isFinite, sigma >= 0.35 else { return pixels }
        if channels == 5 {
            var result = pixels
            for channel in 0..<channels {
                let plane = stride(from: channel, to: pixels.count, by: channels).map { pixels[$0] }
                let filtered = blurred(plane, radius: radius, channels: 1)
                for i in filtered.indices { result[i * channels + channel] = filtered[i] }
            }
            return result
        }
        let ideal = sqrt(4 * sigma * sigma + 1)
        let lower = max(1, Int(ideal) | 1) - (Int(ideal).isMultiple(of: 2) ? 2 : 0)
        let upper = lower + 2
        let useLower = Int(((12 * sigma * sigma - 3 * Double(lower * lower + 4 * lower + 3))
                            / Double(-4 * lower - 4)).rounded())
        var current = pixels
        var next = [UInt8](repeating: 0, count: pixels.count)
        for pass in 0..<3 {
            let kernel = UInt32(pass < useLower ? lower : upper)
            guard kernel > 1 else { continue }
            let status = current.withUnsafeMutableBytes { source in
                next.withUnsafeMutableBytes { destination in
                    var input = vImage_Buffer(data: source.baseAddress, height: vImagePixelCount(height),
                                              width: vImagePixelCount(width), rowBytes: width * channels)
                    var output = vImage_Buffer(data: destination.baseAddress, height: vImagePixelCount(height),
                                               width: vImagePixelCount(width), rowBytes: width * channels)
                    let flags = vImage_Flags(kvImageBackgroundColorFill)
                    if channels == 1 {
                        return vImageBoxConvolve_Planar8(&input, &output, nil, 0, 0, kernel, kernel, 0, flags)
                    } else {
                        let transparent: [UInt8] = [0, 0, 0, 0]
                        return vImageBoxConvolve_ARGB8888(&input, &output, nil, 0, 0, kernel, kernel, transparent, flags)
                    }
                }
            }
            guard status == kvImageNoError else { return current }
            swap(&current, &next)
        }
        return current
    }

    private func alpha(_ rgba: [UInt8], over: [UInt8]? = nil) -> [UInt8] {
        var result = [UInt8](repeating: 0, count: width * height)
        for i in result.indices {
            let index = i * channels + channels - 1
            let foreground = Int(rgba[index])
            let background = Int(over?[index] ?? 0)
            result[i] = UInt8(foreground + background * (255 - foreground) / 255)
        }
        return result
    }

    private func forShiftedAlpha(_ mask: [UInt8], offset: CGPoint, _ body: (Int, Double) -> Void) {
        let dx = -Double(offset.x) * scale, dy = -Double(offset.y) * scale
        guard dx.isFinite, dy.isFinite, abs(dx) <= Double(width + 1), abs(dy) <= Double(height + 1) else {
            for index in 0..<mask.count { body(index * channels, 0) }
            return
        }
        let x0 = Int(floor(dx)), y0 = Int(floor(dy))
        let fx = dx - Double(x0), fy = dy - Double(y0)
        func sample(_ x: Int, _ y: Int) -> Double {
            guard x >= 0, x < width, y >= 0, y < height else { return 0 }
            return Double(mask[y * width + x]) / 255
        }
        for y in 0..<height {
            for x in 0..<width {
                let mx = x + x0, my = y + y0
                let value: Double
                if fx == 0, fy == 0 {
                    value = sample(mx, my)
                } else {
                    let a = sample(mx, my) * (1 - fx) + sample(mx + 1, my) * fx
                    let b = sample(mx, my + 1) * (1 - fx) + sample(mx + 1, my + 1) * fx
                    value = a * (1 - fy) + b * fy
                }
                body((y * width + x) * channels, value)
            }
        }
    }

    func shadow(over pixels: inout [UInt8], source: [UInt8]?, offset: CGPoint, radius: Double, color: [CGFloat]) {
        let silhouette = source.map { alpha($0, over: pixels) } ?? alpha(pixels)
        let mask = blurred(silhouette, radius: radius, channels: 1)
        let tint = (color.dropLast().map { Self.unit(Double($0)) } + [1]).map { $0 * 255 }
        let opacity = Self.unit(Double(color.last ?? 0))
        forShiftedAlpha(mask, offset: offset) { i, value in
            let amount = value * opacity * (1 - Double(pixels[i + channels - 1]) / 255)
            for channel in 0..<channels {
                pixels[i + channel] = Self.byte(Double(pixels[i + channel]) + tint[channel] * amount)
            }
        }
    }

    func innerShadow(over pixels: inout [UInt8], offset: CGPoint, radius: Double, color: [CGFloat]) {
        let mask = blurred(alpha(pixels), radius: radius, channels: 1)
        let tint = color.dropLast().map { Self.unit(Double($0)) }
        let opacity = Self.unit(Double(color.last ?? 0))
        forShiftedAlpha(mask, offset: offset) { i, value in
            let amount = (1 - value) * opacity
            let alpha = Double(pixels[i + channels - 1])
            for channel in 0..<(channels - 1) {
                pixels[i + channel] = Self.byte(Double(pixels[i + channel]) * (1 - amount) + tint[channel] * alpha * amount)
            }
        }
    }

    func feather(_ pixels: inout [UInt8], radius: Double) {
        let mask = blurred(alpha(pixels), radius: radius, channels: 1)
        for index in mask.indices {
            let amount = Int(mask[index])
            for channel in 0..<channels {
                let position = index * channels + channel
                pixels[position] = UInt8((Int(pixels[position]) * amount + 127) / 255)
            }
        }
    }

    private static func unit(_ value: Double) -> Double { value.isFinite ? min(max(value, 0), 1) : 0 }
    private static func byte(_ value: Double) -> UInt8 { UInt8(min(max(value.rounded(), 0), 255)) }
}
