/// Standards-valid SVG exporter with round-trip fidelity for geometry, text, and print inks.
///
/// ## Vecta ink and colour-mode attributes
/// Standard SVG has no reliable CMYK or spot-colour representation, so every standard paint
/// attribute (`fill`, `stroke`, `stop-color`, `flood-color`) always carries the sRGB preview
/// `#RRGGBB` that browsers and other vector tools display.
///
/// To preserve Vecta's native ink values and document colour settings across Vecta → SVG → Vecta
/// round trips without affecting other applications, the exporter emits standards-valid `data-*`
/// attributes (silently ignored by other viewers):
///
/// - On `<svg>`:
///   - `data-vecta-color-mode="cmyk"` (omitted for default `"rgb"`; both accepted on import)
///   - `data-vecta-rgb-profile="displayP3" | "adobeRGB"` (when non-default standard RGB profile)
///   - `data-vecta-color-intent="perceptual" | "saturation" | "absoluteColorimetric"` (when non-default)
///   - `data-vecta-bpc="false"` (when black point compensation is off)
/// - Alongside paint attributes (only when the colour carries `RGBAColor.inks`):
///   - `data-vecta-fill-ink="..."` alongside `fill`
///   - `data-vecta-stroke-ink="..."` alongside `stroke`
///   - `data-vecta-stop-ink="..."` alongside `stop-color` on `<stop>`
///   - `data-vecta-flood-ink="..."` alongside `flood-color` on `<feDropShadow>`
///
/// ### Ink value syntax
/// - Process CMYK: `cmyk(C M Y K)` where `C`, `M`, `Y`, `K` are decimal amounts in `0…1`.
/// - Black-ink gray: `gray(K)` where `K` is in `0…1`.
/// - Named spot ink: `spot('NAME' TINT C M Y K)` where `'NAME'` is single-quoted (`\\` and `\'`
///   escaped), `TINT` is in `0…1`, and `C M Y K` is the full-strength process fallback recipe.
import CoreGraphics
import CoreText
import Foundation
import VectaCore
import VectaRender

enum SVGExporter {
    /// Exports one SVG file per export region (`CodecDispatch.regions`).
    static func write(_ document: Document, options: ExportOptions) throws -> [Data] {
        let regions = CodecDispatch.regions(for: document, scope: options.scope)
        guard !regions.isEmpty else { return [] }
        let onlyIDs: Set<NodeID>? = if case .selection(let ids) = options.scope { ids } else { nil }
        return try regions.map { region in
            let writer = try RegionWriter(document: document, region: region, only: onlyIDs, options: options)
            return try Data(writer.render().utf8)
        }
    }

    private final class RegionWriter {
        let document: Document
        let region: CGRect
        let only: Set<NodeID>?
        let ancestors: Set<NodeID>
        let crop: CGRect?
        let options: ExportOptions
        let precision: Int
        let toSRGB: ColorConversion?

        var defs: [String] = []
        var nextID = 1
        var usedIDs: Set<String> = []

        init(document: Document, region: CGRect, only: Set<NodeID>?, options: ExportOptions) throws {
            self.document = document
            self.region = region
            self.only = only
            self.ancestors = Set(only?.flatMap { document.ancestors(of: $0) } ?? [])
            if case .artboards = options.scope { crop = region } else { crop = nil }
            self.options = options
            self.precision = clamp(options.precision, 0, 12)
            let src = try document.colorSettings.rgbProfile.resolved(as: .rgb)
            let dst = try ColorProfile.sRGB.resolved(as: .rgb)
            self.toSRGB = src == dst ? nil : try ColorConversion.make(
                from: src, to: dst, purpose: .svgExport, intent: document.colorSettings.intent,
                blackPointCompensation: document.colorSettings.blackPointCompensation
            )
        }

        func render() throws -> String {
            var bodyLines: [String] = []

            for layer in document.layers where layer.isVisible {
                let childLines = try exportNodes(layer.children[...], included: only == nil, crop: crop, indent: "    ")
                if (only != nil || crop != nil) && childLines.isEmpty { continue }

                var attrs: [String] = []
                let layerID = uniqueID(from: layer.name, fallback: "layer")
                attrs.append("id=\"\(escapeXML(layerID))\"")
                attrs.append("data-name=\"\(escapeXML(layer.name))\"")
                attrs.append("data-vecta-layer=\"true\"")
                if layer.opacity < 1 {
                    attrs.append("opacity=\"\(scalar(clamp(layer.opacity, 0, 1)))\"")
                }

                if childLines.isEmpty {
                    bodyLines.append("  <g \(attrs.joined(separator: " "))/>")
                } else {
                    bodyLines.append("  <g \(attrs.joined(separator: " "))>")
                    bodyLines.append(contentsOf: childLines)
                    bodyLines.append("  </g>")
                }
            }

            var out: [String] = []
            out.append("<?xml version=\"1.0\" encoding=\"UTF-8\"?>")
            let vb = "\(fmt(region.minX)) \(fmt(region.minY)) \(fmt(region.width)) \(fmt(region.height))"
            var rootAttrs = [
                "xmlns=\"http://www.w3.org/2000/svg\"",
                "width=\"\(fmt(region.width))\"",
                "height=\"\(fmt(region.height))\"",
                "viewBox=\"\(vb)\"",
            ]
            let cs = document.colorSettings
            if cs.mode == .cmyk {
                rootAttrs.append("data-vecta-color-mode=\"cmyk\"")
            }
            if let std = cs.rgbProfile.standard, std != .sRGB {
                rootAttrs.append("data-vecta-rgb-profile=\"\(std.rawValue)\"")
            }
            if cs.intent != .relativeColorimetric {
                rootAttrs.append("data-vecta-color-intent=\"\(cs.intent.rawValue)\"")
            }
            if !cs.blackPointCompensation {
                rootAttrs.append("data-vecta-bpc=\"false\"")
            }
            out.append("<svg \(rootAttrs.joined(separator: " "))>")

            if !defs.isEmpty {
                out.append("  <defs>")
                for def in defs { out.append(def) }
                out.append("  </defs>")
            }

            out.append(contentsOf: bodyLines)
            out.append("</svg>")
            return out.joined(separator: "\n") + "\n"
        }

        // MARK: - Nodes

        private func exportNodes(_ nodes: ArraySlice<Node>, included: Bool, crop: CGRect?, indent: String) throws -> [String] {
            var out: [String] = []
            for node in nodes {
                out.append(contentsOf: try exportNode(node, included: included, crop: crop, indent: indent))
            }
            return out
        }

        private func exportNode(_ node: Node, included: Bool, crop: CGRect?, indent: String) throws -> [String] {
            guard node.isVisible else { return [] }
            let isIncluded = included || (only?.contains(node.id) ?? true)
            guard isIncluded || ancestors.contains(node.id) else { return [] }
            // A viewBox alone leaves disjoint objects editable in the exported file. Cull leaves
            // individually so a group straddling two boards cannot leak its unrelated children.
            if let crop, !node.isGroup, !crop.intersects(node.visualBounds) { return [] }

            switch node.content {
            case .path(let p):
                return try exportPathNode(node, content: p, indent: indent)
            case .group(let g):
                return try exportGroupNode(node, content: g, included: isIncluded, crop: crop, indent: indent)
            case .text(let t):
                return try exportTextNode(node, content: t, indent: indent)
            case .image(let img):
                return try exportImageNode(node, content: img, indent: indent)
            }
        }

        // MARK: - Groups & clip groups

        private func exportGroupNode(_ node: Node, content: GroupContent, included: Bool,
                                     crop: CGRect?, indent: String) throws -> [String] {
            let clip = content.isClipGroup ? content.children.last : nil
            var childCrop = crop
            if let crop {
                let reach = node.appearance.effects.reduce(0) { $0 + $1.reach }
                let padded = crop.insetBy(dx: -reach, dy: -reach)
                childCrop = clip.map { padded.intersection($0.geometryBounds) } ?? padded
                if childCrop?.isNull == true { return [] }
            }
            let children = clip == nil ? content.children[...] : content.children.dropLast()
            let childLines = try exportNodes(children, included: included, crop: childCrop, indent: indent + "  ")
            guard !childLines.isEmpty else { return [] }

            // Do not register filters or clip definitions for groups with no exported descendants.
            var attrs = try commonNodeAttributes(for: node)
            if let clip, let clipID = registerClipPath(for: clip) {
                attrs.append("clip-path=\"url(#\(clipID))\"")
            }
            let attrStr = attrs.isEmpty ? "" : " " + attrs.joined(separator: " ")
            var out: [String] = ["\(indent)<g\(attrStr)>"]
            out.append(contentsOf: childLines)
            out.append("\(indent)</g>")
            return out
        }

        private func registerClipPath(for clipNode: Node) -> String? {
            let outline = clipNode.outline
            guard !outline.isEmpty else { return nil }
            let id = nextUniqueID(prefix: "clip")
            let ruleAttr = clipNode.pathContent?.fillRule == .evenOdd ? " clip-rule=\"evenodd\"" : ""
            let d = pathData(for: outline)
            defs.append("    <clipPath id=\"\(id)\">")
            defs.append("      <path d=\"\(d)\"\(ruleAttr)/>")
            defs.append("    </clipPath>")
            return id
        }

        // MARK: - Paths & LiveShapes

        private func exportPathNode(_ node: Node, content: PathContent, indent: String) throws -> [String] {
            guard !content.path.isEmpty else { return [] }
            let fills = node.appearance.fills.filter(\.isVisible)
            let strokes = node.appearance.strokes.filter { $0.isVisible && $0.width > 0 }

            // Gradients move with the baked path. A second SVG rotation on a primitive would
            // also rotate its userSpaceOnUse paint. Use the baked outline for those shapes.
            var content = content
            if fills.contains(where: { $0.paint.gradient != nil }) || strokes.contains(where: { $0.paint.gradient != nil }) {
                switch content.liveShape {
                case .rectangle(_, _, let angle), .ellipse(_, let angle):
                    if angle != 0 { content.liveShape = nil }
                default: break
                }
            }

            let canEmitSingleElement = fills.count <= 1
                && strokes.count <= 1
                && (fills.first?.blendMode ?? .normal) == .normal
                && (strokes.first?.blendMode ?? .normal) == .normal
                && (strokes.first?.alignment ?? .center) == .center
                && (strokes.first?.widthProfile.isEmpty ?? true)
                && (strokes.first?.startArrow ?? Arrowhead.none) == Arrowhead.none
                && (strokes.first?.endArrow ?? Arrowhead.none) == Arrowhead.none

            if canEmitSingleElement {
                var attrs = try commonNodeAttributes(for: node)
                attrs.append(contentsOf: try fillAttributes(fills.first, fillRule: content.fillRule))
                attrs.append(contentsOf: try strokeAttributes(strokes.first))
                return [emitShapeElement(content: content, extraAttrs: attrs, indent: indent)]
            }

            // Complex appearance: wrap fills, strokes (with outline conversion for inside/outside/variable-width), and arrowheads in `<g>`.
            let groupAttrs = try commonNodeAttributes(for: node)
            let attrStr = groupAttrs.isEmpty ? "" : " " + groupAttrs.joined(separator: " ")
            var out: [String] = ["\(indent)<g\(attrStr)>"]
            let innerIndent = indent + "  "

            for fill in fills {
                var attrs = try fillAttributes(fill, fillRule: content.fillRule)
                if fill.blendMode != .normal {
                    attrs.append("style=\"mix-blend-mode:\(SVGColor.cssBlendMode(fill.blendMode))\"")
                }
                out.append(emitShapeElement(content: content, extraAttrs: attrs, indent: innerIndent))
            }

            for stroke in strokes {
                out.append(contentsOf: try exportStroke(stroke, on: content, indent: innerIndent))
            }

            out.append("\(indent)</g>")
            return out
        }

        private func exportStroke(_ stroke: Stroke, on content: PathContent, indent: String) throws -> [String] {
            var out: [String] = []
            let needsOutline = stroke.alignment != .center || !stroke.widthProfile.isEmpty

            if needsOutline {
                var geom = stroke.geometry
                if stroke.alignment != .center { geom.width *= 2 }
                var outline = content.path.stroked(geom)
                switch stroke.alignment {
                case .center:
                    break
                case .inside:
                    outline = outline.combined(with: content.path, .intersection, rule: .nonZero, otherRule: content.fillRule)
                case .outside:
                    outline = outline.combined(with: content.path, .difference, rule: .nonZero, otherRule: content.fillRule)
                }
                for arrow in Arrowheads.paths(for: content.path, stroke: stroke) {
                    outline = outline + arrow
                }
                if !outline.isEmpty {
                    let asFill = Fill(stroke.paint, opacity: stroke.opacity, blendMode: stroke.blendMode)
                    var attrs = try fillAttributes(asFill, fillRule: .nonZero)
                    if stroke.blendMode != .normal {
                        attrs.append("style=\"mix-blend-mode:\(SVGColor.cssBlendMode(stroke.blendMode))\"")
                    }
                    out.append("\(indent)<path d=\"\(pathData(for: outline))\" \(attrs.joined(separator: " "))/>")
                }
            } else {
                var attrs = ["fill=\"none\""]
                attrs.append(contentsOf: try strokeAttributes(stroke))
                if stroke.blendMode != .normal {
                    attrs.append("style=\"mix-blend-mode:\(SVGColor.cssBlendMode(stroke.blendMode))\"")
                }
                out.append(emitShapeElement(content: content, extraAttrs: attrs, indent: indent))

                let arrows = Arrowheads.paths(for: content.path, stroke: stroke)
                if !arrows.isEmpty {
                    let combinedArrows = arrows.reduce(VectorPath()) { $0 + $1 }
                    let arrowFill = Fill(stroke.paint, opacity: stroke.opacity, blendMode: stroke.blendMode)
                    var arrowAttrs = try fillAttributes(arrowFill, fillRule: .nonZero)
                    if stroke.blendMode != .normal {
                        arrowAttrs.append("style=\"mix-blend-mode:\(SVGColor.cssBlendMode(stroke.blendMode))\"")
                    }
                    out.append("\(indent)<path d=\"\(pathData(for: combinedArrows))\" \(arrowAttrs.joined(separator: " "))/>")
                }
            }

            return out
        }

        private func emitShapeElement(content: PathContent, extraAttrs: [String], indent: String) -> String {
            let suffix = extraAttrs.isEmpty ? "" : " " + extraAttrs.joined(separator: " ")

            if let live = content.liveShape {
                switch live {
                case .rectangle(let frame, let radii, let rotation):
                    let clampedRadii = (0..<4).map { i -> Double in
                        let r = i < radii.count ? radii[i] : (radii.last ?? 0)
                        return max(0, min(r, min(frame.width, frame.height) * 0.5))
                    }
                    let uniformRadii = clampedRadii.allSatisfy { abs($0 - clampedRadii[0]) < 1e-6 }
                    if uniformRadii {
                        var shapeAttrs = [
                            "x=\"\(fmt(frame.minX))\"",
                            "y=\"\(fmt(frame.minY))\"",
                            "width=\"\(fmt(frame.width))\"",
                            "height=\"\(fmt(frame.height))\"",
                        ]
                        if clampedRadii[0] > 1e-6 {
                            shapeAttrs.append("rx=\"\(fmt(clampedRadii[0]))\"")
                        }
                        if abs(rotation) > 1e-6 {
                            let deg = rotation * 180.0 / .pi
                            shapeAttrs.append("transform=\"rotate(\(scalar(deg)) \(fmt(frame.midX)) \(fmt(frame.midY)))\"")
                        }
                        return "\(indent)<rect \(shapeAttrs.joined(separator: " "))\(suffix)/>"
                    }

                case .ellipse(let frame, let rotation):
                    let rx = frame.width * 0.5
                    let ry = frame.height * 0.5
                    if abs(rx - ry) < 1e-6 && abs(rotation) < 1e-6 {
                        return "\(indent)<circle cx=\"\(fmt(frame.midX))\" cy=\"\(fmt(frame.midY))\" r=\"\(fmt(rx))\"\(suffix)/>"
                    }
                    var shapeAttrs = [
                        "cx=\"\(fmt(frame.midX))\"",
                        "cy=\"\(fmt(frame.midY))\"",
                        "rx=\"\(fmt(rx))\"",
                        "ry=\"\(fmt(ry))\"",
                    ]
                    if abs(rotation) > 1e-6 {
                        let deg = rotation * 180.0 / .pi
                        shapeAttrs.append("transform=\"rotate(\(scalar(deg)) \(fmt(frame.midX)) \(fmt(frame.midY)))\"")
                    }
                    return "\(indent)<ellipse \(shapeAttrs.joined(separator: " "))\(suffix)/>"

                case .line(let a, let b):
                    return "\(indent)<line x1=\"\(fmt(a.x))\" y1=\"\(fmt(a.y))\" x2=\"\(fmt(b.x))\" y2=\"\(fmt(b.y))\"\(suffix)/>"

                case .polygon, .star:
                    if let sub = content.path.subpaths.first, sub.isClosed, !sub.anchors.isEmpty {
                        let pts = sub.anchors.map { "\(fmt($0.point.x)),\(fmt($0.point.y))" }.joined(separator: " ")
                        return "\(indent)<polygon points=\"\(pts)\"\(suffix)/>"
                    }
                }
            }

            let d = pathData(for: content.path)
            return "\(indent)<path d=\"\(d)\"\(suffix)/>"
        }

        // MARK: - Text

        private func exportTextNode(_ node: Node, content: TextContent, indent: String) throws -> [String] {
            if options.outlineText {
                return try exportOutlinedText(node, content: content, indent: indent)
            }

            let fills = node.appearance.fills.filter(\.isVisible)
            let strokes = node.appearance.strokes.filter { $0.isVisible && $0.width > 0 }
            let baseRunStyle = content.runs.first?.style ?? CharacterStyle()
            let (family, weight, fontStyle) = cssFontProperties(for: baseRunStyle.fontName)
            let deco = textDecorationValue(baseRunStyle)

            var attrs = try commonNodeAttributes(for: node)
            let t = content.transform
            let isPureTranslation = abs(t.a - 1) < 1e-6 && abs(t.b) < 1e-6 && abs(t.c) < 1e-6 && abs(t.d - 1) < 1e-6
            let baseX: Double = isPureTranslation ? t.tx : 0
            let baseY: Double = isPureTranslation ? t.ty : 0

            let isPathText: Bool
            if case .onPath = content.frame { isPathText = true } else { isPathText = false }

            if !isPathText {
                attrs.append("x=\"\(fmt(baseX))\"")
                attrs.append("y=\"\(fmt(baseY))\"")
                if !isPureTranslation {
                    attrs.append("transform=\"matrix(\(scalar(t.a)) \(scalar(t.b)) \(scalar(t.c)) \(scalar(t.d)) \(fmt(t.tx)) \(fmt(t.ty)))\"")
                }
            } else if !t.isIdentity {
                attrs.append("transform=\"matrix(\(scalar(t.a)) \(scalar(t.b)) \(scalar(t.c)) \(scalar(t.d)) \(fmt(t.tx)) \(fmt(t.ty)))\"")
            }

            attrs.append("font-family=\"\(escapeXML(family))\"")
            attrs.append("font-size=\"\(scalar(baseRunStyle.size))\"")
            if let weight { attrs.append("font-weight=\"\(weight)\"") }
            if let fontStyle { attrs.append("font-style=\"\(fontStyle)\"") }
            if content.paragraph.alignment != .left {
                let anchor: String = switch content.paragraph.alignment {
                case .left, .justified: "start"
                case .center: "middle"
                case .right: "end"
                }
                attrs.append("text-anchor=\"\(anchor)\"")
            }
            if abs(baseRunStyle.tracking) > 1e-6 {
                let ls = baseRunStyle.tracking / 1000.0 * baseRunStyle.size
                attrs.append("letter-spacing=\"\(scalar(ls))\"")
            }
            if let deco { attrs.append("text-decoration=\"\(deco)\"") }

            attrs.append(contentsOf: try fillAttributes(fills.first, fillRule: .nonZero))
            attrs.append(contentsOf: try strokeAttributes(strokes.first))

            if needsWhitespacePreservation(content) {
                attrs.append("xml:space=\"preserve\"")
            }

            // Text on a path: emit `<textPath href="#...">` referencing the path in `<defs>`.
            if case .onPath(let path, let offset) = content.frame {
                guard !path.isEmpty else { return [] }
                let pathID = nextUniqueID(prefix: "textpath")
                defs.append("    <path id=\"\(pathID)\" d=\"\(pathData(for: path))\"/>")
                var tpAttrs = ["href=\"#\(pathID)\""]
                if abs(offset) > 1e-6 {
                    tpAttrs.append("startOffset=\"\(fmt(offset))\"")
                }
                let inner: String
                if content.runs.count == 1 && content.runs[0].style.fill == nil {
                    inner = escapeXML(content.runs[0].text)
                } else {
                    inner = try content.runs.map { run -> String in
                        let spanAttrs = try tspanStyleAttributes(for: run.style, base: baseRunStyle, baseDecoration: deco)
                        let s = spanAttrs.isEmpty ? "" : " " + spanAttrs.joined(separator: " ")
                        return "<tspan\(s)>\(escapeXML(run.text))</tspan>"
                    }.joined()
                }
                return ["\(indent)<text \(attrs.joined(separator: " "))><textPath \(tpAttrs.joined(separator: " "))>\(inner)</textPath></text>"]
            }

            // Area text: emit each CoreText-laid-out line as a positioned <tspan> with no inter-tag whitespace.
            if case .area = content.frame {
                let layout = TextLayout.cached(for: content)
                let fullNS = content.string as NSString
                if layout.lines.isEmpty { return [] }
                var inner = ""
                for line in layout.lines {
                    let nsRange = NSRange(location: line.range.lowerBound, length: line.range.count)
                    let lineText = fullNS.substring(with: nsRange).trimmingCharacters(in: .newlines)
                    let lx = baseX + line.origin.x
                    let ly = baseY + line.origin.y
                    inner += "<tspan x=\"\(fmt(lx))\" y=\"\(fmt(ly))\">\(escapeXML(lineText))</tspan>"
                }
                return ["\(indent)<text \(attrs.joined(separator: " "))>\(inner)</text>"]
            }

            // Point text: single simple run without newlines emits plain <text>...</text>.
            let fullString = content.string
            if content.runs.count == 1 && !fullString.contains("\n") && content.runs[0].style.fill == nil {
                return ["\(indent)<text \(attrs.joined(separator: " "))>\(escapeXML(fullString))</text>"]
            }

            // Multi-run or multi-line point text: split into logical lines preserving empty lines
            // and emit contiguous `<tspan>` elements with NO inter-tag whitespace.
            let defaultLeading = content.paragraph.leading ?? (baseRunStyle.size * 1.2)
            var lines: [[TextRun]] = [[]]
            for run in content.runs {
                let segments = run.text.split(separator: "\n", omittingEmptySubsequences: false)
                for (segIdx, seg) in segments.enumerated() {
                    if segIdx > 0 { lines.append([]) }
                    if !seg.isEmpty {
                        lines[lines.count - 1].append(TextRun(String(seg), style: run.style))
                    }
                }
            }

            var inner = ""
            for (lineIndex, lineRuns) in lines.enumerated() {
                let lineY = baseY + Double(lineIndex) * defaultLeading
                if lineRuns.isEmpty {
                    // Explicit empty line (leading, trailing, or consecutive newline).
                    inner += "<tspan x=\"\(fmt(baseX))\" y=\"\(fmt(lineY))\"></tspan>"
                    continue
                }
                for (runIdx, run) in lineRuns.enumerated() {
                    var spanAttrs: [String] = []
                    if lineIndex > 0 && runIdx == 0 {
                        spanAttrs.append("x=\"\(fmt(baseX))\"")
                        spanAttrs.append("y=\"\(fmt(lineY))\"")
                    }
                    spanAttrs.append(contentsOf: try tspanStyleAttributes(for: run.style, base: baseRunStyle, baseDecoration: deco))
                    let spanAttrStr = spanAttrs.isEmpty ? "" : " " + spanAttrs.joined(separator: " ")
                    inner += "<tspan\(spanAttrStr)>\(escapeXML(run.text))</tspan>"
                }
            }

            return ["\(indent)<text \(attrs.joined(separator: " "))>\(inner)</text>"]
        }

        private func tspanStyleAttributes(for style: CharacterStyle, base: CharacterStyle, baseDecoration: String?) throws -> [String] {
            var spanAttrs: [String] = []
            if style.fontName != base.fontName {
                let (rf, rw, rs) = cssFontProperties(for: style.fontName)
                spanAttrs.append("font-family=\"\(escapeXML(rf))\"")
                if let rw { spanAttrs.append("font-weight=\"\(rw)\"") }
                if let rs { spanAttrs.append("font-style=\"\(rs)\"") }
            }
            if abs(style.size - base.size) > 1e-6 {
                spanAttrs.append("font-size=\"\(scalar(style.size))\"")
            }
            if abs(style.tracking - base.tracking) > 1e-6 {
                let ls = style.tracking / 1000.0 * style.size
                spanAttrs.append("letter-spacing=\"\(scalar(ls))\"")
            }
            if let runFill = style.fill {
                spanAttrs.append(contentsOf: try fillAttributes(Fill(runFill), fillRule: .nonZero))
            }
            let rd = textDecorationValue(style)
            if rd != baseDecoration {
                spanAttrs.append("text-decoration=\"\(rd ?? "none")\"")
            }
            return spanAttrs
        }

        private func needsWhitespacePreservation(_ content: TextContent) -> Bool {
            let full = content.string
            if full.hasPrefix(" ") || full.hasSuffix(" ") || full.contains("  ")
                || full.contains("\t") || full.contains(" \n") || full.contains("\n ") {
                return true
            }
            if content.runs.count > 1 {
                for run in content.runs {
                    if run.text.hasPrefix(" ") || run.text.hasSuffix(" ") { return true }
                }
            }
            return false
        }

        private func exportOutlinedText(_ node: Node, content: TextContent, indent: String) throws -> [String] {
            let layout = TextLayout.cached(for: content)
            let hasRunOverrides = content.runs.contains { $0.style.fill != nil }

            if hasRunOverrides {
                let groupAttrs = try commonNodeAttributes(for: node)
                let attrStr = groupAttrs.isEmpty ? "" : " " + groupAttrs.joined(separator: " ")
                var out = ["\(indent)<g\(attrStr)>"]
                for (i, run) in content.runs.enumerated() where i < layout.runOutlines.count {
                    let outline = layout.runOutlines[i]
                    guard !outline.isEmpty else { continue }
                    var runAppearance = node.appearance
                    if let runFill = run.style.fill {
                        runAppearance.fills = [Fill(runFill)]
                    }
                    let pathNode = Node(content: .path(PathContent(path: outline)), appearance: runAppearance)
                    out.append(contentsOf: try exportPathNode(pathNode, content: PathContent(path: outline), indent: indent + "  "))
                }
                out.append("\(indent)</g>")
                return out
            }

            guard !layout.outlines.isEmpty else { return [] }
            let pathContent = PathContent(path: layout.outlines)
            return try exportPathNode(node, content: pathContent, indent: indent)
        }

        private func cssFontProperties(for fontName: String) -> (family: String, weight: String?, style: String?) {
            let font = CTFontCreateWithName(fontName as CFString, 12, nil)
            let family = CTFontCopyFamilyName(font) as String
            let traits = CTFontGetSymbolicTraits(font)
            let weight: String? = traits.contains(.boldTrait) ? "bold" : nil
            let style: String? = traits.contains(.italicTrait) ? "italic" : nil
            return (family.isEmpty ? fontName : family, weight, style)
        }

        private func textDecorationValue(_ style: CharacterStyle) -> String? {
            var parts: [String] = []
            if style.underline { parts.append("underline") }
            if style.strikethrough { parts.append("line-through") }
            return parts.isEmpty ? nil : parts.joined(separator: " ")
        }

        // MARK: - Images

        private func exportImageNode(_ node: Node, content: ImageContent, indent: String) throws -> [String] {
            guard let asset = document.assets[content.asset] else { return [] }
            let mime = detectImageMIME(asset.data)
            let base64 = asset.data.base64EncodedString()

            var attrs = try commonNodeAttributes(for: node)
            let t = content.transform
            let isPureTranslation = abs(t.a - 1) < 1e-6 && abs(t.b) < 1e-6 && abs(t.c) < 1e-6 && abs(t.d - 1) < 1e-6
            if isPureTranslation {
                if abs(t.tx) > 1e-6 { attrs.append("x=\"\(fmt(t.tx))\"") }
                if abs(t.ty) > 1e-6 { attrs.append("y=\"\(fmt(t.ty))\"") }
            }
            attrs.append("width=\"\(fmt(content.size.width))\"")
            attrs.append("height=\"\(fmt(content.size.height))\"")
            if !isPureTranslation {
                attrs.append("transform=\"matrix(\(scalar(t.a)) \(scalar(t.b)) \(scalar(t.c)) \(scalar(t.d)) \(fmt(t.tx)) \(fmt(t.ty)))\"")
            }
            attrs.append("preserveAspectRatio=\"none\"")
            attrs.append("href=\"data:\(mime);base64,\(base64)\"")
            return ["\(indent)<image \(attrs.joined(separator: " "))/>"]
        }

        private func detectImageMIME(_ data: Data) -> String {
            guard data.count >= 4 else { return "image/png" }
            let b0 = data[data.startIndex]
            let b1 = data[data.startIndex + 1]
            let b2 = data[data.startIndex + 2]
            let b3 = data[data.startIndex + 3]
            if b0 == 0x89 && b1 == 0x50 && b2 == 0x4E && b3 == 0x47 { return "image/png" }
            if b0 == 0xFF && b1 == 0xD8 && b2 == 0xFF { return "image/jpeg" }
            if b0 == 0x47 && b1 == 0x49 && b2 == 0x46 { return "image/gif" }
            if b0 == 0x52 && b1 == 0x49 && b2 == 0x46 && b3 == 0x46 { return "image/webp" }
            if (b0 == 0x49 && b1 == 0x49 && b2 == 0x2A && b3 == 0x00)
                || (b0 == 0x4D && b1 == 0x4D && b2 == 0x00 && b3 == 0x2A) {
                return "image/tiff"
            }
            return "image/png"
        }

        // MARK: - Common attributes, paints, gradients, filters

        private func sRGBHex(for color: RGBAColor) throws -> String {
            guard let toSRGB else { return color.hexString }
            let rgb = try toSRGB.convert([Float(color.r), Float(color.g), Float(color.b)])
            return RGBAColor(
                r: clamp(Double(rgb[0]), 0, 1),
                g: clamp(Double(rgb[1]), 0, 1),
                b: clamp(Double(rgb[2]), 0, 1),
                a: color.a
            ).hexString
        }

        private func commonNodeAttributes(for node: Node) throws -> [String] {
            var attrs: [String] = []
            if !node.name.isEmpty {
                let id = uniqueID(from: node.name, fallback: "node")
                attrs.append("id=\"\(escapeXML(id))\"")
                if id != node.name {
                    attrs.append("data-name=\"\(escapeXML(node.name))\"")
                }
            }
            if node.opacity < 1 {
                attrs.append("opacity=\"\(scalar(clamp(node.opacity, 0, 1)))\"")
            }
            if node.blendMode != .normal {
                attrs.append("style=\"mix-blend-mode:\(SVGColor.cssBlendMode(node.blendMode))\"")
            }
            if !node.appearance.effects.isEmpty, let filterID = try registerFilter(for: node.appearance.effects) {
                attrs.append("filter=\"url(#\(filterID))\"")
            }
            return attrs
        }

        private func fillAttributes(_ fill: Fill?, fillRule: FillRule) throws -> [String] {
            guard let fill else { return ["fill=\"none\""] }
            var attrs: [String] = []
            switch fill.paint {
            case .solid(let c):
                attrs.append("fill=\"\(try sRGBHex(for: c))\"")
                if let inks = c.inks {
                    attrs.append("data-vecta-fill-ink=\"\(escapeXMLAttr(SVGColor.formatInk(inks)))\"")
                }
                let effAlpha = clamp(c.a * fill.opacity, 0, 1)
                if effAlpha < 1 - 1e-6 {
                    attrs.append("fill-opacity=\"\(scalar(effAlpha))\"")
                }
            case .gradient(let g):
                let id = try registerGradient(g)
                attrs.append("fill=\"url(#\(id))\"")
                if fill.opacity < 1 - 1e-6 {
                    attrs.append("fill-opacity=\"\(scalar(clamp(fill.opacity, 0, 1)))\"")
                }
            }
            if fillRule == .evenOdd {
                attrs.append("fill-rule=\"evenodd\"")
            }
            return attrs
        }

        private func strokeAttributes(_ stroke: Stroke?) throws -> [String] {
            guard let stroke else { return [] }
            var attrs: [String] = []
            switch stroke.paint {
            case .solid(let c):
                attrs.append("stroke=\"\(try sRGBHex(for: c))\"")
                if let inks = c.inks {
                    attrs.append("data-vecta-stroke-ink=\"\(escapeXMLAttr(SVGColor.formatInk(inks)))\"")
                }
                let effAlpha = clamp(c.a * stroke.opacity, 0, 1)
                if effAlpha < 1 - 1e-6 {
                    attrs.append("stroke-opacity=\"\(scalar(effAlpha))\"")
                }
            case .gradient(let g):
                let id = try registerGradient(g)
                attrs.append("stroke=\"url(#\(id))\"")
                if stroke.opacity < 1 - 1e-6 {
                    attrs.append("stroke-opacity=\"\(scalar(clamp(stroke.opacity, 0, 1)))\"")
                }
            }
            attrs.append("stroke-width=\"\(scalar(stroke.width))\"")
            if stroke.cap != .butt {
                attrs.append("stroke-linecap=\"\(stroke.cap.rawValue)\"")
            }
            if stroke.join != .miter {
                attrs.append("stroke-linejoin=\"\(stroke.join.rawValue)\"")
            }
            if stroke.join == .miter && abs(stroke.miterLimit - 4) > 1e-6 {
                attrs.append("stroke-miterlimit=\"\(scalar(stroke.miterLimit))\"")
            }
            if !stroke.dashes.isEmpty {
                let dashStr = stroke.dashes.map { scalar($0) }.joined(separator: " ")
                attrs.append("stroke-dasharray=\"\(dashStr)\"")
                if abs(stroke.dashPhase) > 1e-6 {
                    attrs.append("stroke-dashoffset=\"\(scalar(stroke.dashPhase))\"")
                }
            }
            return attrs
        }

        private func registerGradient(_ gradient: Gradient) throws -> String {
            let id = nextUniqueID(prefix: "grad")
            var lines: [String] = []

            switch gradient.kind {
            case .linear:
                lines.append("    <linearGradient id=\"\(id)\" gradientUnits=\"userSpaceOnUse\" x1=\"\(fmt(gradient.start.x))\" y1=\"\(fmt(gradient.start.y))\" x2=\"\(fmt(gradient.end.x))\" y2=\"\(fmt(gradient.end.y))\">")
            case .radial:
                let dx = gradient.end.x - gradient.start.x
                let dy = gradient.end.y - gradient.start.y
                let r = hypot(dx, dy)
                if abs(gradient.aspectRatio - 1) < 1e-5 {
                    lines.append("    <radialGradient id=\"\(id)\" gradientUnits=\"userSpaceOnUse\" cx=\"\(fmt(gradient.start.x))\" cy=\"\(fmt(gradient.start.y))\" r=\"\(fmt(r))\">")
                } else {
                    let deg = atan2(dy, dx) * 180.0 / .pi
                    let gt = "translate(\(fmt(gradient.start.x)) \(fmt(gradient.start.y))) rotate(\(scalar(deg))) scale(1 \(scalar(max(gradient.aspectRatio, 0.0001))))"
                    lines.append("    <radialGradient id=\"\(id)\" gradientUnits=\"userSpaceOnUse\" cx=\"0\" cy=\"0\" r=\"\(fmt(r))\" gradientTransform=\"\(gt)\">")
                }
            }

            // Expand stop midpoints (matching QuartzRenderer.Gradient.cgGradient) so SVG viewers render identically.
            for (i, stop) in gradient.stops.enumerated() {
                lines.append(try stopElement(offset: stop.offset, color: stop.color))
                if i + 1 < gradient.stops.count, abs(stop.midpoint - 0.5) > 0.001 {
                    let next = gradient.stops[i + 1]
                    let at = stop.offset + (next.offset - stop.offset) * stop.midpoint
                    lines.append(try stopElement(offset: at, color: stop.color.mixed(with: next.color, 0.5)))
                }
            }

            lines.append(gradient.kind == .linear ? "    </linearGradient>" : "    </radialGradient>")
            defs.append(lines.joined(separator: "\n"))
            return id
        }

        private func stopElement(offset: Double, color: RGBAColor) throws -> String {
            var attrs = ["offset=\"\(scalar(clamp(offset, 0, 1)))\"", "stop-color=\"\(try sRGBHex(for: color))\""]
            if let inks = color.inks {
                attrs.append("data-vecta-stop-ink=\"\(escapeXMLAttr(SVGColor.formatInk(inks)))\"")
            }
            if color.a < 1 - 1e-6 {
                attrs.append("stop-opacity=\"\(scalar(clamp(color.a, 0, 1)))\"")
            }
            return "      <stop \(attrs.joined(separator: " "))/>"
        }

        private func registerFilter(for effects: [Effect]) throws -> String? {
            var primitives: [String] = []
            for effect in effects {
                switch effect {
                case .gaussianBlur(let radius) where radius > 0:
                    primitives.append("      <feGaussianBlur in=\"SourceGraphic\" stdDeviation=\"\(scalar(radius))\"/>")
                case .dropShadow(let offset, let blur, let color):
                    var attrs = [
                        "dx=\"\(fmt(offset.x))\"",
                        "dy=\"\(fmt(offset.y))\"",
                        "stdDeviation=\"\(scalar(max(0, blur)))\"",
                        "flood-color=\"\(try sRGBHex(for: color))\"",
                    ]
                    if let inks = color.inks {
                        attrs.append("data-vecta-flood-ink=\"\(escapeXMLAttr(SVGColor.formatInk(inks)))\"")
                    }
                    if color.a < 1 - 1e-6 {
                        attrs.append("flood-opacity=\"\(scalar(clamp(color.a, 0, 1)))\"")
                    }
                    primitives.append("      <feDropShadow \(attrs.joined(separator: " "))/>")
                case .outerGlow(let blur, let color):
                    var attrs = [
                        "dx=\"0\"",
                        "dy=\"0\"",
                        "stdDeviation=\"\(scalar(max(0, blur)))\"",
                        "flood-color=\"\(try sRGBHex(for: color))\"",
                    ]
                    if let inks = color.inks {
                        attrs.append("data-vecta-flood-ink=\"\(escapeXMLAttr(SVGColor.formatInk(inks)))\"")
                    }
                    if color.a < 1 - 1e-6 {
                        attrs.append("flood-opacity=\"\(scalar(clamp(color.a, 0, 1)))\"")
                    }
                    primitives.append("      <feDropShadow \(attrs.joined(separator: " "))/>")
                default:
                    break
                }
            }
            guard !primitives.isEmpty else { return nil }
            let id = nextUniqueID(prefix: "filter")
            var lines = ["    <filter id=\"\(id)\" x=\"-50%\" y=\"-50%\" width=\"200%\" height=\"200%\">"]
            lines.append(contentsOf: primitives)
            lines.append("    </filter>")
            defs.append(lines.joined(separator: "\n"))
            return id
        }

        // MARK: - Path serialization & formatting

        private func pathData(for path: VectorPath) -> String {
            var parts: [String] = []
            for sub in path.subpaths where !sub.anchors.isEmpty {
                let first = sub.anchors[0]
                parts.append("M\(fmt(first.point.x)) \(fmt(first.point.y))")
                for i in 0..<sub.segmentCount {
                    let seg = sub.segment(at: i)
                    if seg.isLine {
                        // Skip redundant closing line back to start when closed.
                        if sub.isClosed && i == sub.segmentCount - 1 { continue }
                        parts.append("L\(fmt(seg.p3.x)) \(fmt(seg.p3.y))")
                    } else {
                        parts.append("C\(fmt(seg.c1.x)) \(fmt(seg.c1.y)) \(fmt(seg.c2.x)) \(fmt(seg.c2.y)) \(fmt(seg.p3.x)) \(fmt(seg.p3.y))")
                    }
                }
                if sub.isClosed { parts.append("Z") }
            }
            return parts.joined(separator: " ")
        }

        private func fmt(_ value: Double) -> String {
            decimal(value, places: precision)
        }

        // Decimal Places controls drawing coordinates. Rounding paint and transform values
        // to whole numbers can hide artwork or collapse a transform.
        private func scalar(_ value: Double) -> String {
            decimal(value, places: 12)
        }

        private func decimal(_ value: Double, places: Int) -> String {
            guard value.isFinite else { return "0" }
            if let integer = Int64(exactly: value) { return String(integer) }
            let scale = pow(10.0, Double(places))
            let scaled = value * scale
            let rounded = scaled.isFinite ? scaled.rounded() / scale : value
            if rounded == 0 { return "0" }
            var s = String(format: "%.*f", places, rounded)
            if s.contains(".") {
                while s.last == "0" { s.removeLast() }
                if s.last == "." { s.removeLast() }
            }
            return s == "-0" ? "0" : s
        }

        private func fmt(_ value: CGFloat) -> String {
            fmt(Double(value))
        }

        private func nextUniqueID(prefix: String) -> String {
            while true {
                let candidate = "\(prefix)-\(nextID)"
                nextID += 1
                if usedIDs.insert(candidate).inserted { return candidate }
            }
        }

        private func uniqueID(from rawName: String, fallback: String) -> String {
            var cleaned = ""
            for scalar in rawName.unicodeScalars {
                if CharacterSet.alphanumerics.contains(scalar) || scalar == "_" || scalar == "-" {
                    cleaned.unicodeScalars.append(scalar)
                } else if scalar == " " {
                    cleaned.append("_")
                }
            }
            if cleaned.isEmpty || !(cleaned.first!.isLetter || cleaned.first == "_") {
                cleaned = "\(fallback)_\(cleaned)"
            }
            if usedIDs.insert(cleaned).inserted { return cleaned }
            return nextUniqueID(prefix: cleaned)
        }

        private func escapeXML(_ s: String) -> String {
            var out = ""
            out.reserveCapacity(s.count)
            for ch in s {
                switch ch {
                case "&": out += "&amp;"
                case "<": out += "&lt;"
                case ">": out += "&gt;"
                case "\"": out += "&quot;"
                case "'": out += "&#39;"
                default: out.append(ch)
                }
            }
            return out
        }

        /// Escapes double-quoted XML attribute values without escaping single quotes (keeps `spot('...')` readable).
        private func escapeXMLAttr(_ s: String) -> String {
            var out = ""
            out.reserveCapacity(s.count)
            for ch in s {
                switch ch {
                case "&": out += "&amp;"
                case "<": out += "&lt;"
                case ">": out += "&gt;"
                case "\"": out += "&quot;"
                default: out.append(ch)
                }
            }
            return out
        }
    }
}
