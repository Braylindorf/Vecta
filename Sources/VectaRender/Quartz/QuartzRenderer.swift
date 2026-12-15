// The CoreGraphics renderer: the reference for what artwork looks like, and the engine behind PDF export,
// printing and thumbnails. The Metal canvas must agree with it.
import CoreGraphics
import CoreText
import Foundation
import VectaCore

public enum QuartzRenderer {
    /// Draws the document's visible artwork into `context`.
    ///
    /// The caller sets up the context so that document space (points, y down) maps to where the artwork should
    /// land: for a bitmap, flip the y axis and scale first. Vector output stays vector: paths, gradients and
    /// clipping are emitted as such. Print drawing passes process values to Quartz in the press colour space.
    /// Set `embedProfiles` to false in a PDF context to emit artwork with device colour spaces.
    public static func draw(_ document: Document, in context: CGContext, only: Set<NodeID>? = nil,
                            liveTransforms: [NodeID: CGAffineTransform] = [:], hidden: Set<NodeID> = [],
                            destination: OutputDestination = .screen, embedProfiles: Bool = true) {
        draw(document, in: context, only: only, liveTransforms: liveTransforms, hidden: hidden,
             outlineText: false, destination: destination, embedProfiles: embedProfiles)
    }

    /// Draws artwork with the option to emit text as vector outlines.
    public static func draw(_ document: Document, in context: CGContext, only: Set<NodeID>? = nil,
                            liveTransforms: [NodeID: CGAffineTransform] = [:], hidden: Set<NodeID> = [],
                            outlineText: Bool, destination: OutputDestination = .screen, embedProfiles: Bool = true) {
        draw(document, in: context, environment: Environment(document: document, only: only, live: liveTransforms,
                                                             hidden: hidden, outlineText: outlineText,
                                                             destination: destination, embedProfiles: embedProfiles))
    }

    static func draw(_ document: Document, in context: CGContext, environment env: Environment) {
        for layer in document.layers where layer.isVisible && layer.opacity > 0 {
            composite(in: context, opacity: layer.opacity) {
                for node in layer.children {
                    draw(node, in: context, env: env, included: env.only == nil, insideIsolation: false)
                }
            }
        }
    }

    static func composite(in context: CGContext, opacity: Double, blend: BlendMode = .normal, _ draw: () -> Void) {
        guard opacity > 0 else { return }
        guard opacity < 1 || blend != .normal else { draw(); return }
        context.saveGState()
        context.setAlpha(opacity)
        context.setBlendMode(blend.cgBlendMode)
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        draw()
        context.endTransparencyLayer()
        context.restoreGState()
    }

    /// Renders a region in the document's RGB working space with alpha and optional press proofing,
    /// or in the document's output colour space for print.
    public static func image(of document: Document, options: ArtworkRenderOptions,
                             destination: OutputDestination = .screen) -> CGImage? {
        let width = (options.region.width * options.scale).rounded(.up)
        let height = (options.region.height * options.scale).rounded(.up)
        guard options.scale > 0, width.isFinite, height.isFinite, width > 0, height > 0,
              width < Double(Int.max / 4), height < Double(Int.max / 4) / width else { return nil }
        let (w, h) = (Int(width), Int(height))
        let env = Environment(document: document, only: options.only, live: [:], hidden: [],
                              destination: destination, proofColors: options.proofColors)
        let cmyk = destination == .print && document.colorSettings.mode == .cmyk
        let space = cmyk ? env.colors.cmykSpace : env.colors.rgbSpace
        let alpha = cmyk ? CGImageAlphaInfo.none : .premultipliedLast
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: alpha.rawValue) else { return nil }
        if env.colors.proof != nil { env.prepareProof(backgrounds: options.background.map { [$0] } ?? []) }
        if let background = options.background {
            context.setFillColor(env.colors.solid(background))
            context.fill(CGRect(x: 0, y: 0, width: w, height: h))
        }
        context.translateBy(x: 0, y: CGFloat(h))
        context.scaleBy(x: options.scale, y: -options.scale)
        context.translateBy(x: -options.region.minX, y: -options.region.minY)
        draw(document, in: context, environment: env)
        return context.makeImage()
    }

    struct Environment {
        var document: Document
        var only: Set<NodeID>?
        var live: [NodeID: CGAffineTransform]
        var hidden: Set<NodeID>
        var outlineText = false
        var outlineColor: RGBAColor?
        var outlineWidth: CGFloat = 1
        var isolatedGroup: NodeID?
        var effectsInRGB = false
        let colors: QuartzColor
        let relevant: Set<NodeID>?
        let isolationPath: Set<NodeID>?

        init(document: Document, only: Set<NodeID>? = nil, live: [NodeID: CGAffineTransform],
             hidden: Set<NodeID>, outlineText: Bool = false, outlineColor: RGBAColor? = nil,
             outlineWidth: CGFloat = 1, isolatedGroup: NodeID? = nil,
             destination: OutputDestination = .screen, embedProfiles: Bool = true, proofColors: Bool = false) {
            self.document = document
            colors = QuartzColor(document: document, destination: destination, embedProfiles: embedProfiles,
                                 proofColors: proofColors)
            self.only = only
            self.live = live
            self.hidden = hidden
            self.outlineText = outlineText
            self.outlineColor = outlineColor
            self.outlineWidth = outlineWidth
            self.isolatedGroup = isolatedGroup
            relevant = only.map { Self.ancestors(of: $0, in: document) }
            isolationPath = isolatedGroup.map { Self.ancestors(of: [$0], in: document) }
        }

        func inclusion(of node: Node, parentIncluded: Bool) -> Bool? {
            guard node.isVisible, node.opacity > 0, !hidden.contains(node.id) else { return nil }
            let included = parentIncluded || (only?.contains(node.id) ?? true)
            return included || relevant?.contains(node.id) == true ? included : nil
        }

        private static func ancestors(of ids: Set<NodeID>, in document: Document) -> Set<NodeID> {
            var result = ids
            for id in ids {
                var parent = document.location(of: id)?.parent
                while let location = parent {
                    if let node = document.node(at: location) { result.insert(node.id) }
                    parent = location.parent
                }
            }
            return result
        }
    }

    static func draw(_ node: Node, in context: CGContext, env: Environment, included: Bool,
                     insideIsolation: Bool) {
        guard let included = env.inclusion(of: node, parentIncluded: included) else { return }

        context.saveGState()
        defer { context.restoreGState() }
        if let t = env.live[node.id] { context.concatenate(t) }

        let insideIsolation = insideIsolation || node.id == env.isolatedGroup
        let dim = !insideIsolation && env.isolationPath?.contains(node.id) == false
        let outline = env.outlineColor != nil
        let opacity = (outline ? 1 : node.opacity) * (dim ? 0.25 : 1)
        let blend: BlendMode = outline ? .normal : node.blendMode
        let childrenIsolated = insideIsolation || dim
        // Recurse directly for groups. Retaining the leaf paint state and effect closures for
        // every ancestor can exhaust a background export worker's stack.
        if let group = node.group, outline || node.appearance.effects.isEmpty {
            let compositeGroup = opacity < 1 || blend != .normal
            if compositeGroup {
                context.setAlpha(opacity)
                context.setBlendMode(blend.cgBlendMode)
                context.beginTransparencyLayer(auxiliaryInfo: nil)
            }
            for child in clippedChildren(group, in: context, env: env) {
                draw(child, in: context, env: env, included: included, insideIsolation: childrenIsolated)
            }
            if compositeGroup { context.endTransparencyLayer() }
            return
        }
        drawPaint(node, in: context, env: env, included: included, insideIsolation: childrenIsolated,
                  opacity: opacity, blend: blend)
    }

    private static func drawPaint(_ node: Node, in context: CGContext, env: Environment, included: Bool,
                                  insideIsolation: Bool, opacity: Double, blend: BlendMode) {
        composite(in: context, opacity: opacity, blend: blend) {
            let drawContent: (CGContext, Environment) -> Void = {
                content(node, in: $0, env: $1, included: included, insideIsolation: insideIsolation)
            }
            if env.outlineColor != nil || node.appearance.effects.isEmpty {
                drawContent(context, env)
            } else {
                QuartzEffects.draw(node, in: context, env: env, content: drawContent)
            }
        }
    }

    private static func clippedChildren(_ group: GroupContent, in context: CGContext, env: Environment) -> ArraySlice<Node> {
        guard group.isClipGroup, env.outlineColor == nil, let clip = group.children.last else {
            return group.children[...]
        }
        context.addPath(clip.outline.applying(env.live[clip.id] ?? .identity).cgPath)
        context.clip(using: clip.pathContent?.fillRule.cgFillRule ?? .winding)
        return group.children.dropLast()
    }

    private static func content(_ node: Node, in context: CGContext, env: Environment, included: Bool,
                                insideIsolation: Bool) {
        if let color = env.outlineColor, !node.isGroup {
            context.addPath(node.outline.cgPath)
            context.setStrokeColor(color.cgColor)
            context.setLineWidth(env.outlineWidth)
            context.strokePath()
            return
        }
        switch node.content {
        case .path(let p):
            paint(p.path.cgPath, rule: p.fillRule, appearance: node.appearance, colors: env.colors, in: context)
        case .group(let g):
            for child in clippedChildren(g, in: context, env: env) {
                draw(child, in: context, env: env, included: included, insideIsolation: insideIsolation)
            }
        case .text(let t):
            QuartzText.draw(t, appearance: node.appearance, asOutlines: env.outlineText, colors: env.colors, in: context)
        case .image(let i):
            guard let asset = env.document.assets[i.asset] else { return }
            QuartzImage.draw(asset, content: i, colors: env.colors, in: context)
        }
    }

    /// Fills then strokes `path` with every visible fill and stroke of `appearance`.
    static func paint(_ path: CGPath, rule: FillRule, appearance: Appearance, colors: QuartzColor, in context: CGContext) {
        guard !path.isEmpty else { return }
        for fill in appearance.fills where fill.isVisible {
            context.saveGState()
            context.setAlpha(fill.opacity)
            context.setBlendMode(fill.blendMode.cgBlendMode)
            fillPath(path, rule: rule.cgFillRule, paint: fill.paint, colors: colors, in: context)
            context.restoreGState()
        }
        guard appearance.strokes.contains(where: { $0.isVisible && $0.width.isFinite && $0.width > 0 }) else { return }
        let source = VectorPath(cgPath: path)
        for stroke in appearance.strokes where stroke.isVisible && stroke.width.isFinite && stroke.width > 0 {
            context.saveGState()
            context.setAlpha(stroke.opacity)
            context.setBlendMode(stroke.blendMode.cgBlendMode)
            let cap: CGLineCap = stroke.cap == .round ? .round : (stroke.cap == .square ? .square : .butt)
            let join: CGLineJoin = stroke.join == .round ? .round : (stroke.join == .bevel ? .bevel : .miter)
            let dash = stroke.dashes.allSatisfy { $0.isFinite && $0 >= 0 } && stroke.dashes.contains { $0 > 0 }
                ? stroke.dashes : []
            let phase = stroke.dashPhase.isFinite ? stroke.dashPhase : 0
            let miter = stroke.miterLimit.isFinite ? max(1, stroke.miterLimit) : 10
            if stroke.alignment == .center, stroke.widthProfile.isEmpty, let color = stroke.paint.solidColor,
               stroke.startArrow == .none, stroke.endArrow == .none {
                context.addPath(path)
                context.setStrokeColor(colors.solid(color))
                context.setLineWidth(stroke.width)
                context.setLineCap(cap)
                context.setLineJoin(join)
                context.setMiterLimit(miter)
                context.setLineDash(phase: phase, lengths: dash.map { CGFloat($0) })
                context.strokePath()
            } else {
                func outline(_ source: VectorPath, width: Double) -> CGPath {
                    if !stroke.widthProfile.isEmpty {
                        var geometry = stroke.geometry
                        geometry.width = width
                        geometry.dashes = dash
                        geometry.dashPhase = phase
                        return source.stroked(geometry).cgPath
                    }
                    let path = source.cgPath
                    let dashed = dash.isEmpty ? path : path.copy(dashingWithPhase: phase, lengths: dash.map { CGFloat($0) })
                    return dashed.copy(strokingWithWidth: width, lineCap: cap, lineJoin: join, miterLimit: miter)
                }

                let painted = CGMutablePath()
                if stroke.alignment == .center {
                    painted.addPath(outline(source, width: stroke.width))
                } else {
                    let closed = VectorPath(subpaths: source.subpaths.filter(\.isClosed))
                    let open = VectorPath(subpaths: source.subpaths.filter { !$0.isClosed })
                    if !open.subpaths.isEmpty { painted.addPath(outline(open, width: stroke.width)) }
                    if !closed.subpaths.isEmpty {
                        let fill = closed.cgPath.normalized(using: rule.cgFillRule)
                        let wide = outline(closed, width: stroke.width * 2)
                        let aligned = stroke.alignment == .inside ? wide.intersection(fill) : wide.subtracting(fill)
                        painted.addPath(aligned)
                    }
                }
                for arrow in Arrowheads.paths(for: source, stroke: stroke) {
                    painted.addPath(arrow.cgPath.normalized())
                }
                // Union each component to avoid cancellation where arrowheads meet the shaft.
                fillPath(painted.normalized(), rule: .winding, paint: stroke.paint, colors: colors, in: context)
            }
            context.restoreGState()
        }
    }

    static func fillPath(_ path: CGPath, rule: CGPathFillRule, paint: Paint, colors: QuartzColor, in context: CGContext) {
        switch paint {
        case .solid(let color):
            context.addPath(path)
            context.setFillColor(colors.solid(color))
            context.fillPath(using: rule)
        case .gradient(let gradient):
            guard let cgGradient = colors.gradient(gradient) else { return }
            context.saveGState()
            context.addPath(path)
            context.clip(using: rule)
            let options: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            switch gradient.kind {
            case .linear:
                context.drawLinearGradient(cgGradient, start: gradient.start, end: gradient.end, options: options)
            case .radial:
                let dx = gradient.end.x - gradient.start.x, dy = gradient.end.y - gradient.start.y
                let radius = hypot(dx, dy)
                // An elliptical gradient is a circular one drawn in a space squashed across its axis.
                context.translateBy(x: gradient.start.x, y: gradient.start.y)
                context.rotate(by: atan2(dy, dx))
                context.scaleBy(x: 1, y: max(gradient.aspectRatio, 0.0001))
                context.drawRadialGradient(cgGradient, startCenter: .zero, startRadius: 0, endCenter: .zero,
                                           endRadius: radius, options: options)
            }
            context.restoreGState()
        }
    }
}

public extension Gradient {
    /// The gradient as a CGGradient in sRGB, with stop midpoints expanded into extra stops.
    var cgGradient: CGGradient? {
        guard stops.count >= 1, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var colors: [CGColor] = [], locations: [CGFloat] = []
        for (i, stop) in stops.enumerated() {
            colors.append(stop.color.cgColor); locations.append(stop.offset)
            if i + 1 < stops.count, stop.midpoint.isFinite, abs(stop.midpoint - 0.5) > 0.001 {
                let next = stops[i + 1]
                let at = stop.offset + (next.offset - stop.offset) * min(max(stop.midpoint, 0.01), 0.99)
                colors.append(stop.color.mixed(with: next.color, 0.5).cgColor); locations.append(at)
            }
        }
        return CGGradient(colorsSpace: space, colors: colors as CFArray, locations: locations)
    }
}

