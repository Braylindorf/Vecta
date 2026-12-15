// SVG importer: converts an SVGDOMDocument into a Vecta Document with warnings for unsupported features.
import CoreGraphics
import CoreText
import Foundation
import VectaCore

enum SVGImporter {
    static let maxUseDepth = 16
    static let maxMarkerDepth = 4
    static let maxExpandedNodes = 200_000

    static func read(_ data: Data, name: String) throws -> ImportResult {
        let dom = try SVGXMLParser.parse(data)
        let importer = Importer(dom: dom, documentName: name)
        return try importer.run()
    }

    // MARK: - Computed SVG style

    private struct Style {
        // Inherited properties
        var fill: SVGPaintValue = .color(.black)
        var fillOpacity: Double = 1
        var fillRule: FillRule = .nonZero
        var stroke: SVGPaintValue = .none
        var strokeOpacity: Double = 1
        var strokeWidth: Double = 1
        var strokeLineCap: LineCap = .butt
        var strokeLineJoin: LineJoin = .miter
        var strokeMiterLimit: Double = 4
        var strokeDashArray: [Double] = []
        var strokeDashOffset: Double = 0
        var color: RGBAColor = .black
        var visibility: Bool = true
        var clipRule: FillRule = .nonZero
        var fontFamily: String = "HelveticaNeue"
        var fontSize: Double = 16
        var fontWeight: String = "normal"
        var fontStyle: String = "normal"
        var textAnchor: TextAlignment = .left
        var letterSpacing: Double = 0
        var textDecoration: String = "none"
        var xmlSpacePreserve: Bool = false
        var markerStart: String?
        var markerMid: String?
        var markerEnd: String?

        // Non-inherited properties
        var opacity: Double = 1
        var displayNone: Bool = false
        var blendMode: BlendMode = .normal
        var clipPathRef: String?
        var filterValue: String?
        var maskRef: String?
        var nonScalingStroke: Bool = false
        var stopColor: RGBAColor = .black
        var stopOpacity: Double = 1

        func inheritedForChild() -> Style {
            var child = self
            child.opacity = 1
            child.displayNone = false
            child.blendMode = .normal
            child.clipPathRef = nil
            child.filterValue = nil
            child.maskRef = nil
            child.nonScalingStroke = false
            child.stopColor = .black
            child.stopOpacity = 1
            return child
        }
    }

    private enum MarkerRole {
        case start, mid, end
    }

    // MARK: - Importer state

    private final class Importer {
        let dom: SVGDOMDocument
        let documentName: String
        let colorSettings: ColorSettings
        let colorEngine: ColorEngine?

        var assets: [AssetID: ImageAsset] = [:]
        var expandedNodeCount = 0
        var activeUseIDs: Set<String> = []
        var useDepth = 0
        var activeMarkerIDs: Set<String> = []
        var markerDepth = 0
        var contextFillPaint: Paint?
        var contextStrokePaint: Paint?

        // Caches for throughput on large documents
        var inkPreviewCache: [InkComponents: RGBAColor] = [:]
        var fontNameCache: [String: String] = [:]

        // Warning counters
        var nonUniformStrokeCount = 0
        var maskCount = 0
        var patternCount = 0
        var vanishedPatternOnlyCount = 0
        var foreignObjectCount = 0
        var animationCount = 0
        var unsupportedFilterNames: [String] = []
        var unsupportedFilterSet: Set<String> = []
        var externalImageCount = 0
        var textPathFallbackCount = 0
        var focalGradientCount = 0
        var spreadMethodCount = 0
        var scriptCount = 0
        var cyclicUseCount = 0

        init(dom: SVGDOMDocument, documentName: String) {
            self.dom = dom
            self.documentName = documentName
            let settings = Self.parseColorSettings(from: dom.root)
            self.colorSettings = settings
            self.colorEngine = (try? ColorEngine(settings: settings))
                ?? (try? ColorEngine(settings: ColorSettings(mode: settings.mode)))
            if dom.hasAnimationKeyframes {
                animationCount += 1
            }
        }

        private static func parseColorSettings(from root: SVGElement) -> ColorSettings {
            var settings = ColorSettings()
            if let modeStr = root.attributes["data-vecta-color-mode"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                if modeStr == "cmyk" { settings.mode = .cmyk }
                else if modeStr == "rgb" { settings.mode = .rgb }
            }
            if let rgbStr = root.attributes["data-vecta-rgb-profile"]?.trimmingCharacters(in: .whitespacesAndNewlines),
               let std = ColorProfile.Standard(rawValue: rgbStr), std != .genericCMYK {
                settings.rgbProfile = ColorProfile(std)
            }
            if let intentStr = root.attributes["data-vecta-color-intent"]?.trimmingCharacters(in: .whitespacesAndNewlines),
               let intent = RenderingIntent(rawValue: intentStr) {
                settings.intent = intent
            }
            if let bpcStr = root.attributes["data-vecta-bpc"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                if bpcStr == "false" { settings.blackPointCompensation = false }
                else if bpcStr == "true" { settings.blackPointCompensation = true }
            }
            return settings
        }

        private func inkColor(_ inks: InkComponents, alpha: Double = 1) -> RGBAColor {
            if let cached = inkPreviewCache[inks] {
                return RGBAColor(inks: inks, preview: cached, a: alpha)
            }
            let preview: RGBAColor
            if let computed = try? colorEngine?.preview(inks) {
                preview = computed
            } else {
                let p = inks.process
                preview = RGBAColor(r: (1 - p.c) * (1 - p.k), g: (1 - p.m) * (1 - p.k), b: (1 - p.y) * (1 - p.k))
            }
            inkPreviewCache[inks] = preview
            return RGBAColor(inks: inks, preview: preview, a: alpha)
        }

        private func refreshIfInk(_ color: RGBAColor) -> RGBAColor {
            guard let inks = color.inks else { return color }
            return inkColor(inks, alpha: color.a)
        }

        private func refreshPaintIfInk(_ paint: SVGPaintValue) -> SVGPaintValue {
            switch paint {
            case .color(let c):
                return .color(refreshIfInk(c))
            case .url(let id, let fallback):
                return .url(id: id, fallback: fallback.map(refreshIfInk))
            default:
                return paint
            }
        }

        func run() throws -> ImportResult {
            let root = dom.root
            let rootFontSize = 16.0
            let initialUnits = SVGUnitContext(viewportWidth: 300, viewportHeight: 150, fontSize: rootFontSize)

            let viewBox = SVGTransform.parseViewBox(root.attributes["viewBox"])
            let widthAttr = root.attributes["width"]
            let heightAttr = root.attributes["height"]

            // Resolve artboard dimensions (1 CSS px = 1 Vecta document point).
            let artboardWidth: Double
            let artboardHeight: Double

            let parsedW = isPercentage(widthAttr) ? nil : SVGUnits.parseLength(widthAttr, axis: .x, context: initialUnits)
            let parsedH = isPercentage(heightAttr) ? nil : SVGUnits.parseLength(heightAttr, axis: .y, context: initialUnits)

            if let w = parsedW, let h = parsedH, w > 0, h > 0 {
                artboardWidth = w
                artboardHeight = h
            } else if let vb = viewBox, vb.width > 0, vb.height > 0 {
                if let w = parsedW, w > 0 {
                    artboardWidth = w
                    artboardHeight = w * (vb.height / vb.width)
                } else if let h = parsedH, h > 0 {
                    artboardHeight = h
                    artboardWidth = h * (vb.width / vb.height)
                } else {
                    let pctW = percentageFactor(widthAttr) ?? 1.0
                    let pctH = percentageFactor(heightAttr) ?? 1.0
                    artboardWidth = vb.width * pctW
                    artboardHeight = vb.height * pctH
                }
            } else {
                artboardWidth = parsedW ?? (percentageFactor(widthAttr).map { 300.0 * $0 } ?? 300.0)
                artboardHeight = parsedH ?? (percentageFactor(heightAttr).map { 150.0 * $0 } ?? 150.0)
            }

            let artboardFrame = CGRect(x: 0, y: 0, width: max(artboardWidth, 1), height: max(artboardHeight, 1))
            let rootCTM: CGAffineTransform
            let rootUnits: SVGUnitContext
            if let vb = viewBox, vb.width > 0, vb.height > 0 {
                rootCTM = SVGTransform.viewBoxTransform(
                    viewBox: vb,
                    viewport: artboardFrame,
                    preserveAspectRatio: root.attributes["preserveAspectRatio"]
                )
                rootUnits = SVGUnitContext(viewportWidth: vb.width, viewportHeight: vb.height, fontSize: rootFontSize)
            } else {
                rootCTM = .identity
                rootUnits = SVGUnitContext(viewportWidth: artboardFrame.width, viewportHeight: artboardFrame.height, fontSize: rootFontSize)
            }

            let rootStyle = computeStyle(for: root, parent: Style(), units: rootUnits)

            var layers: [Layer] = []
            var looseNodes: [Node] = []
            var paletteIndex = 0

            func flushLooseNodes() {
                guard !looseNodes.isEmpty else { return }
                let layerName = layers.isEmpty ? (documentName.isEmpty ? "Layer 1" : documentName) : "Layer \(layers.count + 1)"
                layers.append(Layer(
                    name: layerName,
                    children: looseNodes,
                    color: Layer.palette[paletteIndex % Layer.palette.count]
                ))
                paletteIndex += 1
                looseNodes = []
            }

            for childItem in root.children {
                guard case .element(let child) = childItem else { continue }
                let tag = child.localTag
                if tag == "g", isTopLevelLayerGroup(child) {
                    flushLooseNodes()
                    let childStyle = computeStyle(for: child, parent: rootStyle.inheritedForChild(), units: rootUnits)
                    let groupTransform = SVGTransform.parse(child.attributes["transform"])
                    let groupCTM = groupTransform.concatenating(rootCTM)
                    let layerName = layerGroupName(child, fallbackIndex: layers.count + 1)

                    let children = importChildren(of: child, parentStyle: childStyle, ctm: groupCTM, units: rootUnits)
                    var finalChildren = children
                    // Preserve blendMode / clipPath / filter if a layer group had them by wrapping inside a group.
                    let effects = resolveEffects(style: childStyle, ctm: groupCTM)
                    let hasGroupOnlyProps = childStyle.blendMode != .normal || childStyle.clipPathRef != nil || !effects.isEmpty
                    if hasGroupOnlyProps && !children.isEmpty {
                        var wrapper = Node.group(children, name: layerName)
                        wrapper.blendMode = childStyle.blendMode
                        wrapper.appearance.effects = effects
                        if let clipRef = childStyle.clipPathRef {
                            wrapper = applyClipPath(ref: clipRef, to: wrapper, localBounds: { wrapper.geometryBounds }, ctm: groupCTM, units: rootUnits)
                        }
                        finalChildren = [wrapper]
                    }
                    if childStyle.maskRef != nil { maskCount += 1 }
                    let visible = !childStyle.displayNone && (childStyle.visibility || hasAnyVisibleDescendant(finalChildren))
                    layers.append(Layer(
                        name: layerName,
                        children: finalChildren,
                        isVisible: visible,
                        color: Layer.palette[paletteIndex % Layer.palette.count],
                        opacity: clamp(childStyle.opacity, 0, 1)
                    ))
                    paletteIndex += 1
                } else {
                    let nodes = importElement(child, parentStyle: rootStyle, ctm: rootCTM, units: rootUnits)
                    looseNodes.append(contentsOf: nodes)
                }
            }
            flushLooseNodes()

            if layers.isEmpty {
                layers = [Layer(name: documentName.isEmpty ? "Layer 1" : documentName)]
            }

            let warnings = buildWarnings()
            let totalVisualNodes = countRenderableNodes(in: layers)

            if totalVisualNodes == 0 {
                var vanishReasons: [String] = []
                if foreignObjectCount > 0 { vanishReasons.append("<foreignObject> HTML content") }
                if externalImageCount > 0 { vanishReasons.append("external linked images") }
                if vanishedPatternOnlyCount > 0 { vanishReasons.append("unsupported <pattern> fills") }
                if scriptCount > 0 { vanishReasons.append("script-generated content") }
                if !vanishReasons.isEmpty {
                    throw IOError.unreadable("This SVG's artwork relies on unsupported features (\(vanishReasons.joined(separator: ", "))) and would import blank.")
                }
            }

            let boardName = documentName.isEmpty ? "Artboard 1" : documentName
            // SVG paint attributes are sRGB even when Vecta metadata names another working
            // space. Convert RGB paints into that space and refresh ink previews from their recipes.
            var inputSettings = colorSettings
            inputSettings.rgbProfile = .sRGB
            var doc = Document(
                artboards: [Artboard(name: boardName, frame: artboardFrame)],
                layers: layers,
                assets: assets,
                colorSettings: inputSettings
            )
            if colorSettings.rgbProfile != .sRGB {
                doc = try doc.convertedToRGBProfile(colorSettings.rgbProfile)
            }
            return ImportResult(document: doc, warnings: warnings)
        }

        // MARK: - Layer detection

        private func isTopLevelLayerGroup(_ el: SVGElement) -> Bool {
            if el.attributes["inkscape:groupmode"]?.lowercased() == "layer" { return true }
            if el.attributes["data-vecta-layer"]?.lowercased() == "true" { return true }
            if let dataName = el.attributes["data-name"], !dataName.isEmpty { return true }
            if let id = el.id, isIllustratorLayerID(id) { return true }
            return false
        }

        private func isIllustratorLayerID(_ id: String) -> Bool {
            let lower = id.lowercased()
            return lower.hasPrefix("layer_") || lower.hasPrefix("layer-") || lower.hasPrefix("layer ")
                || (lower.hasPrefix("layer") && lower.dropFirst(5).allSatisfy(\.isNumber) && lower.count > 5)
        }

        private func layerGroupName(_ el: SVGElement, fallbackIndex: Int) -> String {
            if let label = el.attributes["inkscape:label"], !label.isEmpty { return label }
            if let dataName = el.attributes["data-name"], !dataName.isEmpty { return dataName }
            if let id = el.id, !id.isEmpty { return id }
            return "Layer \(fallbackIndex)"
        }

        // MARK: - Element traversal

        private func importChildren(of element: SVGElement, parentStyle: Style, ctm: CGAffineTransform,
                                    units: SVGUnitContext) -> [Node] {
            var out: [Node] = []
            if element.children.count > 8 {
                out.reserveCapacity(element.children.count)
            }
            for item in element.children {
                guard case .element(let child) = item else { continue }
                let nodes = importElement(child, parentStyle: parentStyle, ctm: ctm, units: units)
                if nodes.count == 1 {
                    out.append(nodes[0])
                } else if !nodes.isEmpty {
                    out.append(contentsOf: nodes)
                }
            }
            return out
        }

        private func isAnimationTag(_ tag: String) -> Bool {
            switch tag {
            case "animate", "animatetransform", "animatemotion", "animatecolor", "set": true
            default: false
            }
        }

        private func importElement(_ el: SVGElement, parentStyle: Style, ctm: CGAffineTransform,
                                   units: SVGUnitContext) -> [Node] {
            guard expandedNodeCount < SVGImporter.maxExpandedNodes else { return [] }
            let tag = el.localTag

            // Non-rendering metadata / definitions / animation elements.
            switch tag {
            case "defs", "symbol", "clippath", "lineargradient", "radialgradient",
                 "filter", "style", "title", "desc", "metadata", "namedview", "marker",
                 "mask", "pattern":
                return []
            case "animate", "animatetransform", "animatemotion", "animatecolor", "set":
                animationCount += 1
                return []
            case "foreignobject":
                foreignObjectCount += 1
                return []
            case "script":
                scriptCount += 1
                return []
            default:
                break
            }

            let style = computeStyle(for: el, parent: parentStyle.inheritedForChild(), units: units)
            if style.maskRef != nil { maskCount += 1 }

            let nextCTM: CGAffineTransform
            if let rawTransform = el.attributes["transform"], !rawTransform.isEmpty {
                nextCTM = SVGTransform.parse(rawTransform).concatenating(ctm)
            } else {
                nextCTM = ctm
            }
            let localUnits = SVGUnitContext(viewportWidth: units.viewportWidth, viewportHeight: units.viewportHeight, fontSize: style.fontSize)

            // Scan direct animation children on leaf/non-container elements without extra allocations.
            if tag != "g" && tag != "a" && tag != "svg" && !el.children.isEmpty {
                for item in el.children {
                    if case .element(let sub) = item, isAnimationTag(sub.localTag) {
                        animationCount += 1
                    }
                }
            }

            var produced: [Node] = []
            var lazyLocalBounds: () -> CGRect = { .null }

            switch tag {
            case "g", "a":
                let children = importChildren(of: el, parentStyle: style, ctm: nextCTM, units: localUnits)
                if !children.isEmpty {
                    var group = Node.group(children, name: el.attributes["data-name"] ?? el.attributes["inkscape:label"] ?? el.id ?? "")
                    group.opacity = clamp(style.opacity, 0, 1)
                    group.blendMode = style.blendMode
                    group.appearance.effects = resolveEffects(style: style, ctm: nextCTM)
                    if style.displayNone {
                        group.isVisible = false
                    } else if !style.visibility && !hasAnyVisibleDescendant(children) {
                        group.isVisible = false
                    }
                    if style.clipPathRef != nil {
                        lazyLocalBounds = { children.reduce(CGRect.null) { $0.unionIgnoringNull($1.geometryBounds) } }
                    }
                    produced = [group]
                }

            case "svg":
                produced = importNestedSVG(el, style: style, ctm: nextCTM, units: localUnits)

            case "use":
                produced = importUse(el, style: style, ctm: nextCTM, units: localUnits)

            case "path":
                if let d = el.attributes["d"], !d.isEmpty {
                    let path = SVGPathParser.parsePath(d)
                    if !path.isEmpty {
                        if style.clipPathRef != nil { lazyLocalBounds = { path.bounds } }
                        produced = makeMarkablePathNodes(path: path, liveShape: nil, knownBounds: nil, element: el, style: style, ctm: nextCTM, units: localUnits)
                    }
                }

            case "rect":
                if let (path, live, bounds) = buildRect(el, units: localUnits) {
                    lazyLocalBounds = { bounds }
                    if let node = makePathNode(path: path, liveShape: live, knownBounds: bounds, element: el, style: style, ctm: nextCTM, units: localUnits) {
                        produced = [node]
                    }
                }

            case "circle":
                if let (path, live, bounds) = buildCircle(el, units: localUnits) {
                    lazyLocalBounds = { bounds }
                    if let node = makePathNode(path: path, liveShape: live, knownBounds: bounds, element: el, style: style, ctm: nextCTM, units: localUnits) {
                        produced = [node]
                    }
                }

            case "ellipse":
                if let (path, live, bounds) = buildEllipse(el, units: localUnits) {
                    lazyLocalBounds = { bounds }
                    if let node = makePathNode(path: path, liveShape: live, knownBounds: bounds, element: el, style: style, ctm: nextCTM, units: localUnits) {
                        produced = [node]
                    }
                }

            case "line":
                if let (path, live, bounds) = buildLine(el, units: localUnits) {
                    lazyLocalBounds = { bounds }
                    produced = makeMarkablePathNodes(path: path, liveShape: live, knownBounds: bounds, element: el, style: style, ctm: nextCTM, units: localUnits)
                }

            case "polyline":
                if let ptsStr = el.attributes["points"] {
                    let pts = SVGPathParser.parsePoints(ptsStr)
                    if pts.count >= 2 {
                        let path = VectorPath.polygon(pts, closed: false)
                        if style.clipPathRef != nil { lazyLocalBounds = { path.bounds } }
                        produced = makeMarkablePathNodes(path: path, liveShape: nil, knownBounds: nil, element: el, style: style, ctm: nextCTM, units: localUnits)
                    }
                }

            case "polygon":
                if let ptsStr = el.attributes["points"] {
                    let pts = SVGPathParser.parsePoints(ptsStr)
                    if pts.count >= 2 {
                        let live = detectRegularLiveShape(points: pts)
                        let path = live?.path ?? VectorPath.polygon(pts, closed: true)
                        if style.clipPathRef != nil { lazyLocalBounds = { path.bounds } }
                        produced = makeMarkablePathNodes(path: path, liveShape: live, knownBounds: nil, element: el, style: style, ctm: nextCTM, units: localUnits)
                    }
                }

            case "text":
                produced = importText(el, style: style, ctm: nextCTM, units: localUnits)
                if style.clipPathRef != nil {
                    let captured = produced
                    lazyLocalBounds = { captured.reduce(CGRect.null) { $0.unionIgnoringNull($1.geometryBounds) } }
                }

            case "image":
                if let (node, bounds) = importImage(el, style: style, ctm: nextCTM, units: localUnits) {
                    lazyLocalBounds = { bounds }
                    produced = [node]
                }

            default:
                // Unknown container-like elements: visit children if any.
                produced = importChildren(of: el, parentStyle: style, ctm: nextCTM, units: localUnits)
            }

            if let clipRef = style.clipPathRef, !produced.isEmpty {
                let target: Node = produced.count == 1 ? produced[0] : Node.group(produced)
                produced = [applyClipPath(ref: clipRef, to: target, localBounds: lazyLocalBounds, ctm: nextCTM, units: localUnits)]
            }

            expandedNodeCount += produced.count
            return produced
        }

        // MARK: - Basic shapes

        private func buildRect(_ el: SVGElement, units: SVGUnitContext) -> (VectorPath, LiveShape?, CGRect)? {
            let x = SVGUnits.parseLength(el.attributes["x"], axis: .x, context: units) ?? 0
            let y = SVGUnits.parseLength(el.attributes["y"], axis: .y, context: units) ?? 0
            guard let w = SVGUnits.parseLength(el.attributes["width"], axis: .x, context: units),
                  let h = SVGUnits.parseLength(el.attributes["height"], axis: .y, context: units),
                  w > 0, h > 0 else { return nil }

            let rawRx = SVGUnits.parseLength(el.attributes["rx"], axis: .x, context: units)
            let rawRy = SVGUnits.parseLength(el.attributes["ry"], axis: .y, context: units)
            var rx = max(0, rawRx ?? rawRy ?? 0)
            var ry = max(0, rawRy ?? rawRx ?? 0)
            rx = min(rx, w * 0.5)
            ry = min(ry, h * 0.5)

            let frame = CGRect(x: x, y: y, width: w, height: h)
            if rx < 1e-6 && ry < 1e-6 {
                let live = LiveShape.rectangle(frame: frame, cornerRadii: [0, 0, 0, 0], rotation: 0)
                return (live.path, live, frame)
            }
            if abs(rx - ry) < 1e-6 {
                let live = LiveShape.rectangle(frame: frame, cornerRadii: [rx, rx, rx, rx], rotation: 0)
                return (live.path, live, frame)
            }
            // Elliptical rounded corners: exact cubic Bézier path, no LiveShape.
            return (ellipticalRoundedRect(frame, rx: rx, ry: ry), nil, frame)
        }

        private func ellipticalRoundedRect(_ r: CGRect, rx: Double, ry: Double) -> VectorPath {
            let kx = rx * Double(kappa)
            let ky = ry * Double(kappa)
            let x0 = r.minX, x1 = r.maxX, y0 = r.minY, y1 = r.maxY
            let anchors: [Anchor] = [
                Anchor(point: CGPoint(x: x0 + rx, y: y0),
                       handleIn: CGPoint(x: x0 + rx - kx, y: y0),
                       handleOut: CGPoint(x: x0 + rx, y: y0)),
                Anchor(point: CGPoint(x: x1 - rx, y: y0),
                       handleIn: CGPoint(x: x1 - rx, y: y0),
                       handleOut: CGPoint(x: x1 - rx + kx, y: y0)),
                Anchor(point: CGPoint(x: x1, y: y0 + ry),
                       handleIn: CGPoint(x: x1, y: y0 + ry - ky),
                       handleOut: CGPoint(x: x1, y: y0 + ry)),
                Anchor(point: CGPoint(x: x1, y: y1 - ry),
                       handleIn: CGPoint(x: x1, y: y1 - ry),
                       handleOut: CGPoint(x: x1, y: y1 - ry + ky)),
                Anchor(point: CGPoint(x: x1 - rx, y: y1),
                       handleIn: CGPoint(x: x1 - rx + kx, y: y1),
                       handleOut: CGPoint(x: x1 - rx, y: y1)),
                Anchor(point: CGPoint(x: x0 + rx, y: y1),
                       handleIn: CGPoint(x: x0 + rx, y: y1),
                       handleOut: CGPoint(x: x0 + rx - kx, y: y1)),
                Anchor(point: CGPoint(x: x0, y: y1 - ry),
                       handleIn: CGPoint(x: x0, y: y1 - ry + ky),
                       handleOut: CGPoint(x: x0, y: y1 - ry)),
                Anchor(point: CGPoint(x: x0, y: y0 + ry),
                       handleIn: CGPoint(x: x0, y: y0 + ry),
                       handleOut: CGPoint(x: x0, y: y0 + ry - ky)),
            ]
            return VectorPath(Subpath(anchors: anchors, isClosed: true))
        }

        private func buildCircle(_ el: SVGElement, units: SVGUnitContext) -> (VectorPath, LiveShape?, CGRect)? {
            let cx = SVGUnits.parseLength(el.attributes["cx"], axis: .x, context: units) ?? 0
            let cy = SVGUnits.parseLength(el.attributes["cy"], axis: .y, context: units) ?? 0
            guard let r = SVGUnits.parseLength(el.attributes["r"], axis: .other, context: units), r > 0 else { return nil }
            let frame = CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)
            let live = LiveShape.ellipse(frame: frame, rotation: 0)
            return (live.path, live, frame)
        }

        private func buildEllipse(_ el: SVGElement, units: SVGUnitContext) -> (VectorPath, LiveShape?, CGRect)? {
            let cx = SVGUnits.parseLength(el.attributes["cx"], axis: .x, context: units) ?? 0
            let cy = SVGUnits.parseLength(el.attributes["cy"], axis: .y, context: units) ?? 0
            guard let rx = SVGUnits.parseLength(el.attributes["rx"], axis: .x, context: units),
                  let ry = SVGUnits.parseLength(el.attributes["ry"], axis: .y, context: units),
                  rx > 0, ry > 0 else { return nil }
            let frame = CGRect(x: cx - rx, y: cy - ry, width: rx * 2, height: ry * 2)
            let live = LiveShape.ellipse(frame: frame, rotation: 0)
            return (live.path, live, frame)
        }

        private func buildLine(_ el: SVGElement, units: SVGUnitContext) -> (VectorPath, LiveShape?, CGRect)? {
            let x1 = SVGUnits.parseLength(el.attributes["x1"], axis: .x, context: units) ?? 0
            let y1 = SVGUnits.parseLength(el.attributes["y1"], axis: .y, context: units) ?? 0
            let x2 = SVGUnits.parseLength(el.attributes["x2"], axis: .x, context: units) ?? 0
            let y2 = SVGUnits.parseLength(el.attributes["y2"], axis: .y, context: units) ?? 0
            let a = CGPoint(x: x1, y: y1), b = CGPoint(x: x2, y: y2)
            let live = LiveShape.line(from: a, to: b)
            return (live.path, live, CGRect(from: a, to: b))
        }

        private func shapePath(for el: SVGElement, units: SVGUnitContext) -> VectorPath? {
            switch el.localTag {
            case "path":
                guard let d = el.attributes["d"], !d.isEmpty else { return nil }
                let p = SVGPathParser.parsePath(d)
                return p.isEmpty ? nil : p
            case "rect":
                return buildRect(el, units: units)?.0
            case "circle":
                return buildCircle(el, units: units)?.0
            case "ellipse":
                return buildEllipse(el, units: units)?.0
            case "line":
                return buildLine(el, units: units)?.0
            case "polyline":
                guard let raw = el.attributes["points"] else { return nil }
                let pts = SVGPathParser.parsePoints(raw)
                return pts.count >= 2 ? VectorPath.polygon(pts, closed: false) : nil
            case "polygon":
                guard let raw = el.attributes["points"] else { return nil }
                let pts = SVGPathParser.parsePoints(raw)
                return pts.count >= 2 ? VectorPath.polygon(pts, closed: true) : nil
            default:
                return nil
            }
        }

        /// Detects exact regular polygons and regular stars from `<polygon>` points so round-trips stay live.
        private func detectRegularLiveShape(points: [CGPoint]) -> LiveShape? {
            let n = points.count
            guard n >= 3 else { return nil }
            let cx = points.reduce(0.0) { $0 + $1.x } / Double(n)
            let cy = points.reduce(0.0) { $0 + $1.y } / Double(n)
            let center = CGPoint(x: cx, y: cy)
            let radii = points.map { hypot($0.x - cx, $0.y - cy) }
            guard let maxR = radii.max(), maxR > 1e-6 else { return nil }
            let tol = max(1e-3, maxR * 1e-3)

            // Regular polygon check
            let r0 = radii[0]
            if radii.allSatisfy({ abs($0 - r0) < tol }) {
                let rotation = atan2(points[0].y - cy, points[0].x - cx) + .pi / 2
                let candidate = LiveShape.polygon(center: center, radius: r0, sides: n, rotation: rotation)
                if pathMatchesPoints(candidate.path, points: points, tolerance: tol) {
                    return candidate
                }
            }

            // Regular star check (even vertex count >= 6, alternating radii)
            if n >= 6 && n.isMultiple(of: 2) {
                let outer = radii[0], inner = radii[1]
                if abs(outer - inner) > tol {
                    var ok = true
                    for i in 0..<n {
                        let expected = i.isMultiple(of: 2) ? outer : inner
                        if abs(radii[i] - expected) >= tol { ok = false; break }
                    }
                    if ok {
                        let rotation = atan2(points[0].y - cy, points[0].x - cx) + .pi / 2
                        let candidate = LiveShape.star(center: center, outerRadius: outer, innerRadius: inner,
                                                       points: n / 2, rotation: rotation)
                        if pathMatchesPoints(candidate.path, points: points, tolerance: tol) {
                            return candidate
                        }
                    }
                }
            }

            return nil
        }

        private func pathMatchesPoints(_ path: VectorPath, points: [CGPoint], tolerance: Double) -> Bool {
            guard let sub = path.subpaths.first, sub.anchors.count == points.count else { return false }
            for i in 0..<points.count {
                if hypot(sub.anchors[i].point.x - points[i].x, sub.anchors[i].point.y - points[i].y) > tolerance {
                    return false
                }
            }
            return true
        }

        // MARK: - Path node construction, transform baking & <marker> resolution

        private func makePathNode(path: VectorPath, liveShape: LiveShape?, knownBounds: CGRect?, element: SVGElement,
                                  style: Style, ctm: CGAffineTransform, units: SVGUnitContext) -> Node? {
            let localBounds: () -> CGRect = { knownBounds ?? path.bounds }
            let (appearance, vanishedByPattern) = buildAppearance(style: style, localBounds: localBounds, ctm: ctm, units: units)
            if vanishedByPattern {
                vanishedPatternOnlyCount += 1
            }

            // Warn when a stroked path undergoes a non-uniform scale or shear transform.
            let hasVisibleStroke = appearance.strokes.contains { $0.isVisible && $0.width > 0 }
            let scaleStrokes = !style.nonScalingStroke
            if hasVisibleStroke && scaleStrokes && !ctm.isIdentity && SVGTransform.isNonUniformOrSheared(ctm) {
                nonUniformStrokeCount += 1
            }

            var node = Node(
                name: element.attributes["data-name"] ?? element.id ?? "",
                content: .path(PathContent(path: path, fillRule: style.fillRule, liveShape: liveShape)),
                appearance: appearance,
                opacity: clamp(style.opacity, 0, 1),
                blendMode: style.blendMode,
                isVisible: !style.displayNone && style.visibility
            )

            // Gradients were already resolved in document space (incorporating `ctm`), so only apply `ctm` to
            // geometry, liveShape, and (if scaling strokes) stroke widths/dashes.
            if !ctm.isIdentity {
                let savedFills = node.appearance.fills
                let savedStrokes = node.appearance.strokes
                node.apply(ctm, scaleStrokes: scaleStrokes)
                // Restore already-document-space gradient coordinates while keeping scaled stroke widths/dashes.
                for i in node.appearance.fills.indices where i < savedFills.count {
                    node.appearance.fills[i].paint = savedFills[i].paint
                }
                for i in node.appearance.strokes.indices where i < savedStrokes.count {
                    node.appearance.strokes[i].paint = savedStrokes[i].paint
                }
            }

            return node
        }

        private func makeMarkablePathNodes(path: VectorPath, liveShape: LiveShape?, knownBounds: CGRect?,
                                           element: SVGElement, style: Style, ctm: CGAffineTransform,
                                           units: SVGUnitContext) -> [Node] {
            guard var mainNode = makePathNode(path: path, liveShape: liveShape, knownBounds: knownBounds,
                                              element: element, style: style, ctm: ctm, units: units) else {
                return []
            }
            guard style.markerStart != nil || style.markerMid != nil || style.markerEnd != nil else {
                return [mainNode]
            }
            return applyMarkers(to: &mainNode, localPath: path, style: style, ctm: ctm, units: units)
        }

        private struct MarkerVertex {
            var point: CGPoint
            var inDir: CGVector?
            var outDir: CGVector?
        }

        private func applyMarkers(to node: inout Node, localPath: VectorPath, style: Style,
                                  ctm: CGAffineTransform, units: SVGUnitContext) -> [Node] {
            let canUseArrowheads = !localPath.subpaths.isEmpty
                && localPath.subpaths.allSatisfy { !$0.isClosed && $0.anchors.count >= 2 }
                && !node.appearance.strokes.isEmpty
                && node.appearance.strokes[0].isVisible
                && node.appearance.strokes[0].width > 0

            let refFillPaint = node.appearance.fills.first?.paint
            let refStrokePaint = node.appearance.strokes.first?.paint

            var startArrowMatch: (kind: Arrowhead, scale: Double)?
            var endArrowMatch: (kind: Arrowhead, scale: Double)?

            let startMarkerEl = style.markerStart.flatMap { id -> SVGElement? in
                guard let el = dom.elementsByID[id], el.localTag == "marker" else { return nil }
                return el
            }
            let midMarkerEl = style.markerMid.flatMap { id -> SVGElement? in
                guard let el = dom.elementsByID[id], el.localTag == "marker" else { return nil }
                return el
            }
            let endMarkerEl = style.markerEnd.flatMap { id -> SVGElement? in
                guard let el = dom.elementsByID[id], el.localTag == "marker" else { return nil }
                return el
            }

            if canUseArrowheads {
                if let startMarkerEl {
                    startArrowMatch = classifyArrowhead(markerEl: startMarkerEl, role: .start, style: style,
                                                        strokePaint: refStrokePaint, units: units)
                }
                if let endMarkerEl {
                    endArrowMatch = classifyArrowhead(markerEl: endMarkerEl, role: .end, style: style,
                                                      strokePaint: refStrokePaint, units: units)
                }
                // Stroke shares one arrowScale; only expand one end if the two marker scales differ dramatically.
                if let s = startArrowMatch, let e = endArrowMatch,
                   max(s.scale, e.scale) / max(min(s.scale, e.scale), 1e-6) > 2.5 {
                    startArrowMatch = nil
                }
            }

            if let s = startArrowMatch {
                node.appearance.strokes[0].startArrow = s.kind
                node.appearance.strokes[0].arrowScale = s.scale
            }
            if let e = endArrowMatch {
                node.appearance.strokes[0].endArrow = e.kind
                node.appearance.strokes[0].arrowScale = startArrowMatch.map { ($0.scale + e.scale) * 0.5 } ?? e.scale
            }

            var extraMarkerNodes: [Node] = []

            if let startMarkerEl, startArrowMatch == nil {
                let verts = collectMarkerVertices(for: localPath, role: .start)
                extraMarkerNodes.append(contentsOf: expandMarker(
                    startMarkerEl, role: .start, vertices: verts, style: style,
                    fillPaint: refFillPaint, strokePaint: refStrokePaint, ctm: ctm, units: units
                ))
            }
            if let midMarkerEl {
                let verts = collectMarkerVertices(for: localPath, role: .mid)
                extraMarkerNodes.append(contentsOf: expandMarker(
                    midMarkerEl, role: .mid, vertices: verts, style: style,
                    fillPaint: refFillPaint, strokePaint: refStrokePaint, ctm: ctm, units: units
                ))
            }
            if let endMarkerEl, endArrowMatch == nil {
                let verts = collectMarkerVertices(for: localPath, role: .end)
                extraMarkerNodes.append(contentsOf: expandMarker(
                    endMarkerEl, role: .end, vertices: verts, style: style,
                    fillPaint: refFillPaint, strokePaint: refStrokePaint, ctm: ctm, units: units
                ))
            }

            guard !extraMarkerNodes.isEmpty else { return [node] }

            // Group the main path and expanded marker paths so opacity, blendMode, visibility, and clipPath stay intact.
            let groupName = node.name
            let groupOpacity = node.opacity
            let groupBlend = node.blendMode
            let groupVisible = node.isVisible
            node.name = ""
            node.opacity = 1
            node.blendMode = .normal
            node.isVisible = true

            var group = Node.group([node] + extraMarkerNodes, name: groupName)
            group.opacity = groupOpacity
            group.blendMode = groupBlend
            group.isVisible = groupVisible
            return [group]
        }

        private func collectMarkerVertices(for path: VectorPath, role: MarkerRole) -> [MarkerVertex] {
            var verts: [MarkerVertex] = []
            for sub in path.subpaths where sub.anchors.count >= 2 && sub.segmentCount > 0 {
                let segCount = sub.segmentCount
                switch role {
                case .start:
                    let first = sub.segment(at: 0)
                    let outDir = segmentStartTangent(first)
                    let inDir = sub.isClosed ? segmentEndTangent(sub.segment(at: segCount - 1)) : nil
                    verts.append(MarkerVertex(point: sub.anchors[0].point, inDir: inDir, outDir: outDir))

                case .end:
                    let last = sub.segment(at: segCount - 1)
                    let inDir = segmentEndTangent(last)
                    let outDir = sub.isClosed ? segmentStartTangent(sub.segment(at: 0)) : nil
                    let pt = sub.isClosed ? sub.anchors[0].point : sub.anchors[sub.anchors.count - 1].point
                    verts.append(MarkerVertex(point: pt, inDir: inDir, outDir: outDir))

                case .mid:
                    let lastIndex = sub.isClosed ? sub.anchors.count - 1 : sub.anchors.count - 2
                    guard lastIndex >= 1 else { continue }
                    for i in 1...lastIndex {
                        let prevSeg = sub.segment(at: i - 1)
                        let nextSeg = sub.segment(at: i)
                        verts.append(MarkerVertex(
                            point: sub.anchors[i].point,
                            inDir: segmentEndTangent(prevSeg),
                            outDir: segmentStartTangent(nextSeg)
                        ))
                    }
                }
            }
            return verts
        }

        private func segmentStartTangent(_ seg: CubicSegment) -> CGVector {
            for t in [0.001, 0.01, 0.05, 0.5] {
                let v = seg.tangent(at: t)
                if hypot(v.dx, v.dy) > 1e-9 { return v }
            }
            return CGVector(dx: seg.p3.x - seg.p0.x, dy: seg.p3.y - seg.p0.y)
        }

        private func segmentEndTangent(_ seg: CubicSegment) -> CGVector {
            for t in [0.999, 0.99, 0.95, 0.5] {
                let v = seg.tangent(at: t)
                if hypot(v.dx, v.dy) > 1e-9 { return v }
            }
            return CGVector(dx: seg.p3.x - seg.p0.x, dy: seg.p3.y - seg.p0.y)
        }

        private func markerBaseTransform(_ markerEl: SVGElement, strokeWidth: Double, units: SVGUnitContext) -> (transform: CGAffineTransform, markerUnits: SVGUnitContext)? {
            let mw = SVGUnits.parseLength(markerEl.attributes["markerWidth"], axis: .x, context: units) ?? 3
            let mh = SVGUnits.parseLength(markerEl.attributes["markerHeight"], axis: .y, context: units) ?? 3
            guard mw > 0, mh > 0 else { return nil }

            let viewport = CGRect(x: 0, y: 0, width: mw, height: mh)
            let vb = SVGTransform.parseViewBox(markerEl.attributes["viewBox"])
            let vbT: CGAffineTransform
            let innerUnits: SVGUnitContext
            if let vb, vb.width > 0, vb.height > 0 {
                vbT = SVGTransform.viewBoxTransform(
                    viewBox: vb,
                    viewport: viewport,
                    preserveAspectRatio: markerEl.attributes["preserveAspectRatio"]
                )
                innerUnits = SVGUnitContext(viewportWidth: vb.width, viewportHeight: vb.height, fontSize: units.fontSize)
            } else {
                vbT = .identity
                innerUnits = SVGUnitContext(viewportWidth: mw, viewportHeight: mh, fontSize: units.fontSize)
            }

            let refX = parseMarkerRef(markerEl.attributes["refX"], axis: .x, viewBox: vb, units: innerUnits)
            let refY = parseMarkerRef(markerEl.attributes["refY"], axis: .y, viewBox: vb, units: innerUnits)
            let refInViewport = CGPoint(x: refX, y: refY).applying(vbT)

            let markerUnitsAttr = markerEl.attributes["markerUnits"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "strokeWidth"
            let unitScale = (markerUnitsAttr == "userSpaceOnUse") ? 1.0 : strokeWidth
            guard unitScale > 0 else { return nil }

            let t = vbT
                .concatenating(CGAffineTransform(translationX: -refInViewport.x, y: -refInViewport.y))
                .concatenating(CGAffineTransform(scaleX: unitScale, y: unitScale))
            return (t, innerUnits)
        }

        private func parseMarkerRef(_ raw: String?, axis: SVGLengthAxis, viewBox: CGRect?, units: SVGUnitContext) -> Double {
            guard let raw else { return 0 }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let box = viewBox ?? CGRect(x: 0, y: 0, width: units.viewportWidth, height: units.viewportHeight)
            switch (axis, trimmed) {
            case (.x, "left"): return box.minX
            case (.x, "center"): return box.midX
            case (.x, "right"): return box.maxX
            case (.y, "top"): return box.minY
            case (.y, "center"): return box.midY
            case (.y, "bottom"): return box.maxY
            default:
                return SVGUnits.parseLength(raw, axis: axis, context: units) ?? 0
            }
        }

        private func markerOrientationAngle(orientAttr: String?, role: MarkerRole, vertex: MarkerVertex) -> Double {
            let raw = (orientAttr ?? "0").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if raw == "auto" || raw == "auto-start-reverse" {
                let baseAngle: Double
                switch role {
                case .start:
                    let v = vertex.outDir ?? vertex.inDir ?? CGVector(dx: 1, dy: 0)
                    baseAngle = atan2(v.dy, v.dx)
                    return raw == "auto-start-reverse" ? baseAngle + .pi : baseAngle
                case .end:
                    let v = vertex.inDir ?? vertex.outDir ?? CGVector(dx: 1, dy: 0)
                    return atan2(v.dy, v.dx)
                case .mid:
                    let uIn = normalizeVector(vertex.inDir)
                    let uOut = normalizeVector(vertex.outDir)
                    if let uIn, let uOut {
                        let sum = CGVector(dx: uIn.dx + uOut.dx, dy: uIn.dy + uOut.dy)
                        if hypot(sum.dx, sum.dy) > 1e-6 {
                            return atan2(sum.dy, sum.dx)
                        }
                        return atan2(uOut.dy, uOut.dx) + .pi * 0.5
                    }
                    let v = uOut ?? uIn ?? CGVector(dx: 1, dy: 0)
                    return atan2(v.dy, v.dx)
                }
            }
            if raw.hasSuffix("deg"), let d = Double(raw.dropLast(3)), d.isFinite { return d * .pi / 180.0 }
            if raw.hasSuffix("rad"), let r = Double(raw.dropLast(3)), r.isFinite { return r }
            if raw.hasSuffix("grad"), let g = Double(raw.dropLast(4)), g.isFinite { return g * .pi / 200.0 }
            if raw.hasSuffix("turn"), let t = Double(raw.dropLast(4)), t.isFinite { return t * 2.0 * .pi }
            if let d = Double(raw), d.isFinite { return d * .pi / 180.0 }
            return 0
        }

        private func normalizeVector(_ v: CGVector?) -> CGVector? {
            guard let v else { return nil }
            let len = hypot(v.dx, v.dy)
            guard len > 1e-9 else { return nil }
            return CGVector(dx: v.dx / len, dy: v.dy / len)
        }

        private func expandMarker(_ markerEl: SVGElement, role: MarkerRole, vertices: [MarkerVertex],
                                  style: Style, fillPaint: Paint?, strokePaint: Paint?,
                                  ctm: CGAffineTransform, units: SVGUnitContext) -> [Node] {
            guard !vertices.isEmpty, markerDepth < SVGImporter.maxMarkerDepth else { return [] }
            let markerID = markerEl.id ?? ""
            if !markerID.isEmpty && activeMarkerIDs.contains(markerID) { return [] }

            guard let (baseT, innerUnits) = markerBaseTransform(markerEl, strokeWidth: style.strokeWidth, units: units) else {
                return []
            }

            if !markerID.isEmpty { activeMarkerIDs.insert(markerID) }
            markerDepth += 1
            let savedFill = contextFillPaint
            let savedStroke = contextStrokePaint
            contextFillPaint = fillPaint
            contextStrokePaint = strokePaint
            defer {
                if !markerID.isEmpty { activeMarkerIDs.remove(markerID) }
                markerDepth -= 1
                contextFillPaint = savedFill
                contextStrokePaint = savedStroke
            }

            let markerStyle = computeStyle(for: markerEl, parent: Style(), units: innerUnits)
            let orientAttr = markerEl.attributes["orient"]

            var out: [Node] = []
            for vertex in vertices {
                let angle = markerOrientationAngle(orientAttr: orientAttr, role: role, vertex: vertex)
                let vertexCTM = baseT
                    .concatenating(CGAffineTransform(rotationAngle: angle))
                    .concatenating(CGAffineTransform(translationX: vertex.point.x, y: vertex.point.y))
                    .concatenating(ctm)
                out.append(contentsOf: importChildren(of: markerEl, parentStyle: markerStyle, ctm: vertexCTM, units: innerUnits))
            }
            return out
        }

        /// Maps standard SVG arrow `<marker>` shapes onto Vecta's native `Arrowhead` cases when
        /// geometry, orientation, and colour match cleanly; returns `nil` for custom markers so they
        /// fall back to exact path expansion.
        private func classifyArrowhead(markerEl: SVGElement, role: MarkerRole, style: Style,
                                       strokePaint: Paint?, units: SVGUnitContext) -> (kind: Arrowhead, scale: Double)? {
            guard let strokePaint, style.strokeWidth > 0 else { return nil }
            let orient = (markerEl.attributes["orient"] ?? "0").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let isAuto = orient == "auto"
            let isAutoReverse = orient == "auto-start-reverse"
            guard isAuto || isAutoReverse else { return nil }

            guard let (baseT, innerUnits) = markerBaseTransform(markerEl, strokeWidth: style.strokeWidth, units: units) else {
                return nil
            }
            // Reject sheared/reflected marker transforms.
            let det = baseT.a * baseT.d - baseT.b * baseT.c
            guard det > 1e-9 else { return nil }

            // Unwrap a single shape element (allowing trivial single-child `<g>`).
            let markerBaseStyle = computeStyle(for: markerEl, parent: Style(), units: innerUnits)
            var currentEl = markerEl
            var currentStyle = markerBaseStyle
            var currentT = baseT
            var depth = 0
            while depth < 4 {
                let elems = currentEl.elementChildren.filter {
                    let t = $0.localTag
                    return t != "title" && t != "desc" && t != "metadata"
                }
                guard elems.count == 1 else { return nil }
                let only = elems[0]
                let st = computeStyle(for: only, parent: currentStyle.inheritedForChild(), units: innerUnits)
                if st.displayNone || !st.visibility || st.opacity < 0.99 || st.blendMode != .normal || st.clipPathRef != nil || st.filterValue != nil {
                    return nil
                }
                let childT = SVGTransform.parse(only.attributes["transform"]).concatenating(currentT)
                if only.localTag == "g" {
                    currentEl = only
                    currentStyle = st
                    currentT = childT
                    depth += 1
                    continue
                }
                currentEl = only
                currentStyle = st
                currentT = childT
                break
            }

            let tag = currentEl.localTag
            let baseUnit = max(style.strokeWidth, 0.25) * 4.0

            // Verify colour matches the referencing element's stroke paint.
            func paintMatchesStroke(_ pv: SVGPaintValue, opacity: Double) -> Bool {
                guard abs(opacity - style.strokeOpacity) < 0.05 || pv == .contextStroke else { return false }
                switch pv {
                case .contextStroke:
                    return true
                case .color(let c):
                    guard case .solid(let sc) = strokePaint else { return false }
                    return colorsApproximatelyEqual(c, sc)
                case .currentColor:
                    guard case .solid(let sc) = strokePaint else { return false }
                    return colorsApproximatelyEqual(currentStyle.color, sc)
                default:
                    return false
                }
            }

            let isFilledMatch = currentStyle.fill != .none && paintMatchesStroke(currentStyle.fill, opacity: currentStyle.fillOpacity)
            let isStrokedMatch = currentStyle.stroke != .none && currentStyle.strokeWidth > 0 && paintMatchesStroke(currentStyle.stroke, opacity: currentStyle.strokeOpacity)
            let hasConflictingStroke = currentStyle.stroke != .none && currentStyle.strokeWidth > 0 && !isStrokedMatch
            let hasConflictingFill = currentStyle.fill != .none && !isFilledMatch

            // Helper to check directional alignment for start/end arrows.
            func directionMatches(pointsPositiveX: Bool) -> Bool {
                switch role {
                case .end:
                    return pointsPositiveX
                case .start:
                    return (pointsPositiveX && isAutoReverse) || (!pointsPositiveX && isAuto)
                case .mid:
                    return false
                }
            }

            // 1. Circle: <circle> or circular <ellipse>
            if (tag == "circle" || tag == "ellipse"), isFilledMatch, !hasConflictingStroke {
                guard let (_, live, _) = (tag == "circle" ? buildCircle(currentEl, units: innerUnits) : buildEllipse(currentEl, units: innerUnits)),
                      case .ellipse(let frame, _) = live else { return nil }
                let transformed = frame.applying(currentT)
                let w = transformed.width, h = transformed.height
                guard w > 1e-6, h > 1e-6, abs(w - h) / max(w, h) < 0.12 else { return nil }
                // Must sit near origin (refX/refY near center).
                guard hypot(transformed.midX, transformed.midY) < max(w, h) * 0.6 else { return nil }
                let scale = clamp((w + h) * 0.5 / baseUnit, 0.2, 5.0)
                return (.circle, scale)
            }

            // 2. Square or Bar: <rect> or vertical <line>
            if tag == "rect", isFilledMatch, !hasConflictingStroke {
                guard let (_, live, _) = buildRect(currentEl, units: innerUnits),
                      case .rectangle(let frame, let radii, _) = live,
                      radii.allSatisfy({ $0 < 1e-4 }) else { return nil }
                let corners = [
                    CGPoint(x: frame.minX, y: frame.minY), CGPoint(x: frame.maxX, y: frame.minY),
                    CGPoint(x: frame.maxX, y: frame.maxY), CGPoint(x: frame.minX, y: frame.maxY),
                ].map { $0.applying(currentT) }
                let xs = corners.map(\.x), ys = corners.map(\.y)
                let w = (xs.max()! - xs.min()!), h = (ys.max()! - ys.min()!)
                guard w > 1e-6, h > 1e-6 else { return nil }
                let cx = (xs.min()! + xs.max()!) * 0.5
                let cy = (ys.min()! + ys.max()!) * 0.5
                guard abs(cy) < h * 0.35, abs(cx) < max(w, h) * 0.65 else { return nil }
                if abs(w - h) / max(w, h) < 0.15 {
                    let scale = clamp((w + h) * 0.5 / baseUnit, 0.2, 5.0)
                    return (.square, scale)
                }
                if h > w * 2.0 {
                    let scale = clamp((h / 1.2) / baseUnit, 0.2, 5.0)
                    return (.bar, scale)
                }
                return nil
            }

            if tag == "line", isStrokedMatch, !hasConflictingFill {
                guard let (_, live, _) = buildLine(currentEl, units: innerUnits),
                      case .line(let a0, let b0) = live else { return nil }
                let a = a0.applying(currentT), b = b0.applying(currentT)
                let dx = abs(b.x - a.x), dy = abs(b.y - a.y)
                if dy > 1e-6 && dx < dy * 0.15 && abs((a.y + b.y) * 0.5) < dy * 0.35 {
                    let scale = clamp((dy / 1.2) / baseUnit, 0.2, 5.0)
                    return (.bar, scale)
                }
                return nil
            }

            // 3. Polygon / Polyline / Path: triangle, stealth, openTriangle, or square
            guard tag == "path" || tag == "polygon" || tag == "polyline",
                  let rawPath = shapePath(for: currentEl, units: innerUnits) else {
                return nil
            }
            let path = rawPath.applying(currentT)
            guard path.subpaths.count == 1 else { return nil }
            let sub = path.subpaths[0]
            // Must consist of straight line segments only.
            guard sub.segmentCount >= 2, sub.segments.allSatisfy(\.isLine) else { return nil }

            // Deduplicate consecutive identical vertices.
            var pts: [CGPoint] = []
            for a in sub.anchors {
                if let last = pts.last, hypot(a.point.x - last.x, a.point.y - last.y) < 1e-4 { continue }
                pts.append(a.point)
            }
            if sub.isClosed, pts.count > 1, hypot(pts.first!.x - pts.last!.x, pts.first!.y - pts.last!.y) < 1e-4 {
                pts.removeLast()
            }

            // Open 3-vertex V-shape -> .openTriangle
            if !sub.isClosed, pts.count == 3, isStrokedMatch, currentStyle.fill == .none {
                let w1 = pts[0], tip = pts[1], w2 = pts[2]
                let len = abs(tip.x - (w1.x + w2.x) * 0.5)
                let spanY = abs(w1.y - w2.y)
                if len > 1e-6, spanY > 1e-6,
                   abs(w1.x - w2.x) < len * 0.15,
                   abs(tip.y - (w1.y + w2.y) * 0.5) < spanY * 0.15,
                   abs(tip.y) < spanY * 0.35 {
                    let pointsPosX = tip.x > (w1.x + w2.x) * 0.5
                    if directionMatches(pointsPositiveX: pointsPosX) {
                        let scale = clamp(len / baseUnit, 0.2, 5.0)
                        return (.openTriangle, scale)
                    }
                }
                return nil
            }

            // Closed 3-vertex filled triangle -> .triangle
            if (sub.isClosed || isFilledMatch), pts.count == 3, isFilledMatch, !hasConflictingStroke {
                // Find the pair of vertices that share (approximately) the same x (the base).
                for tipIdx in 0..<3 {
                    let tip = pts[tipIdx]
                    let b1 = pts[(tipIdx + 1) % 3]
                    let b2 = pts[(tipIdx + 2) % 3]
                    let baseX = (b1.x + b2.x) * 0.5
                    let baseMidY = (b1.y + b2.y) * 0.5
                    let len = abs(tip.x - baseX)
                    let spanY = abs(b1.y - b2.y)
                    if len > 1e-6, spanY > 1e-6,
                       abs(b1.x - b2.x) < len * 0.15,
                       abs(tip.y - baseMidY) < spanY * 0.15,
                       abs(tip.y) < spanY * 0.35 {
                        let pointsPosX = tip.x > baseX
                        if directionMatches(pointsPositiveX: pointsPosX) {
                            let scale = clamp((len / 1.35) / baseUnit, 0.2, 5.0)
                            return (.triangle, scale)
                        }
                    }
                }
                return nil
            }

            // Closed 4-vertex filled dart -> .stealth, or axis-aligned square -> .square
            if (sub.isClosed || isFilledMatch), pts.count == 4, isFilledMatch, !hasConflictingStroke {
                // Check stealth dart: two opposite vertices on y≈0 (tip & notch), two symmetric wings.
                for tipIdx in 0..<4 {
                    let tip = pts[tipIdx]
                    let w1 = pts[(tipIdx + 1) % 4]
                    let notch = pts[(tipIdx + 2) % 4]
                    let w2 = pts[(tipIdx + 3) % 4]
                    let wingX = (w1.x + w2.x) * 0.5
                    let wingMidY = (w1.y + w2.y) * 0.5
                    let len = abs(tip.x - wingX)
                    let spanY = abs(w1.y - w2.y)
                    if len > 1e-6, spanY > 1e-6,
                       abs(w1.x - w2.x) < len * 0.15,
                       abs(tip.y - wingMidY) < spanY * 0.15,
                       abs(notch.y - wingMidY) < spanY * 0.15,
                       abs(tip.y) < spanY * 0.35 {
                        let pointsPosX = tip.x > wingX
                        // Notch must be indented strictly between wingX and tip.x.
                        let isIndented = pointsPosX ? (notch.x > wingX + len * 0.05 && notch.x < tip.x - len * 0.05)
                                                    : (notch.x < wingX - len * 0.05 && notch.x > tip.x + len * 0.05)
                        if isIndented && directionMatches(pointsPositiveX: pointsPosX) {
                            let scale = clamp((len / 1.35) / baseUnit, 0.2, 5.0)
                            return (.stealth, scale)
                        }
                    }
                }

                // Check axis-aligned square polygon.
                let xs = pts.map(\.x), ys = pts.map(\.y)
                let minX = xs.min()!, maxX = xs.max()!, minY = ys.min()!, maxY = ys.max()!
                let w = maxX - minX, h = maxY - minY
                if w > 1e-6, h > 1e-6, abs(w - h) / max(w, h) < 0.15,
                   pts.allSatisfy({ (abs($0.x - minX) < w * 0.05 || abs($0.x - maxX) < w * 0.05)
                                 && (abs($0.y - minY) < h * 0.05 || abs($0.y - maxY) < h * 0.05) }) {
                    let scale = clamp((w + h) * 0.5 / baseUnit, 0.2, 5.0)
                    return (.square, scale)
                }
            }

            return nil
        }

        private func colorsApproximatelyEqual(_ a: RGBAColor, _ b: RGBAColor) -> Bool {
            if a.inks != b.inks { return false }
            return abs(a.r - b.r) < 0.02 && abs(a.g - b.g) < 0.02 && abs(a.b - b.b) < 0.02 && abs(a.a - b.a) < 0.05
        }

        // MARK: - Nested <svg> and <use>

        private func importNestedSVG(_ el: SVGElement, style: Style, ctm: CGAffineTransform, units: SVGUnitContext) -> [Node] {
            let x = SVGUnits.parseLength(el.attributes["x"], axis: .x, context: units) ?? 0
            let y = SVGUnits.parseLength(el.attributes["y"], axis: .y, context: units) ?? 0
            let w = SVGUnits.parseLength(el.attributes["width"], axis: .x, context: units) ?? units.viewportWidth
            let h = SVGUnits.parseLength(el.attributes["height"], axis: .y, context: units) ?? units.viewportHeight
            let viewport = CGRect(x: x, y: y, width: w, height: h)

            let innerTransform: CGAffineTransform
            let innerUnits: SVGUnitContext
            if let vb = SVGTransform.parseViewBox(el.attributes["viewBox"]), vb.width > 0, vb.height > 0 {
                innerTransform = SVGTransform.viewBoxTransform(
                    viewBox: vb,
                    viewport: viewport,
                    preserveAspectRatio: el.attributes["preserveAspectRatio"]
                )
                innerUnits = SVGUnitContext(viewportWidth: vb.width, viewportHeight: vb.height, fontSize: style.fontSize)
            } else {
                innerTransform = CGAffineTransform(translationX: x, y: y)
                innerUnits = SVGUnitContext(viewportWidth: w, viewportHeight: h, fontSize: style.fontSize)
            }

            let nestedCTM = innerTransform.concatenating(ctm)
            let children = importChildren(of: el, parentStyle: style, ctm: nestedCTM, units: innerUnits)
            guard !children.isEmpty else { return [] }
            var group = Node.group(children, name: el.id ?? "")
            group.opacity = clamp(style.opacity, 0, 1)
            group.blendMode = style.blendMode
            group.isVisible = !style.displayNone && style.visibility
            return [group]
        }

        private func importUse(_ el: SVGElement, style: Style, ctm: CGAffineTransform, units: SVGUnitContext) -> [Node] {
            guard let ref = fragmentID(from: el.href), let target = dom.elementsByID[ref] else { return [] }
            guard useDepth < SVGImporter.maxUseDepth, !activeUseIDs.contains(ref) else {
                cyclicUseCount += 1
                return []
            }

            let x = SVGUnits.parseLength(el.attributes["x"], axis: .x, context: units) ?? 0
            let y = SVGUnits.parseLength(el.attributes["y"], axis: .y, context: units) ?? 0
            let useCTM = CGAffineTransform(translationX: x, y: y).concatenating(ctm)

            activeUseIDs.insert(ref)
            useDepth += 1
            defer {
                activeUseIDs.remove(ref)
                useDepth -= 1
            }

            let targetTag = target.localTag
            let nodes: [Node]
            if targetTag == "symbol" {
                let w = SVGUnits.parseLength(el.attributes["width"], axis: .x, context: units)
                    ?? SVGUnits.parseLength(target.attributes["width"], axis: .x, context: units)
                let h = SVGUnits.parseLength(el.attributes["height"], axis: .y, context: units)
                    ?? SVGUnits.parseLength(target.attributes["height"], axis: .y, context: units)

                var symbolCTM = useCTM
                var symbolUnits = units
                if let vb = SVGTransform.parseViewBox(target.attributes["viewBox"]), vb.width > 0, vb.height > 0 {
                    let vp = CGRect(x: 0, y: 0, width: w ?? vb.width, height: h ?? vb.height)
                    let vbT = SVGTransform.viewBoxTransform(
                        viewBox: vb,
                        viewport: vp,
                        preserveAspectRatio: target.attributes["preserveAspectRatio"]
                    )
                    symbolCTM = vbT.concatenating(useCTM)
                    symbolUnits = SVGUnitContext(viewportWidth: vb.width, viewportHeight: vb.height, fontSize: style.fontSize)
                }
                let symStyle = computeStyle(for: target, parent: style.inheritedForChild(), units: symbolUnits)
                nodes = importChildren(of: target, parentStyle: symStyle, ctm: symbolCTM, units: symbolUnits)
            } else {
                nodes = importElement(target, parentStyle: style, ctm: useCTM, units: units)
            }

            guard !nodes.isEmpty else { return [] }
            let needsGroup = nodes.count > 1 || style.opacity < 1 || style.blendMode != .normal || style.displayNone || !style.visibility
            if needsGroup {
                var group = Node.group(nodes, name: el.id ?? ref)
                group.opacity = clamp(style.opacity, 0, 1)
                group.blendMode = style.blendMode
                group.appearance.effects = resolveEffects(style: style, ctm: useCTM)
                group.isVisible = !style.displayNone && style.visibility
                return [group]
            }
            return nodes
        }

        // MARK: - ClipPath

        private func applyClipPath(ref: String, to target: Node, localBounds: () -> CGRect,
                                   ctm: CGAffineTransform, units: SVGUnitContext) -> Node {
            guard let clipEl = dom.elementsByID[ref], clipEl.localTag == "clippath" else {
                return target
            }
            let obb = clipEl.attributes["clipPathUnits"] == "objectBoundingBox"
            let clipOwnTransform = SVGTransform.parse(clipEl.attributes["transform"])
            let clipCTM: CGAffineTransform
            if obb {
                let bounds = localBounds()
                if !bounds.isNull {
                    let bboxT = CGAffineTransform(
                        a: bounds.width, b: 0, c: 0, d: bounds.height,
                        tx: bounds.minX, ty: bounds.minY
                    )
                    clipCTM = clipOwnTransform.concatenating(bboxT).concatenating(ctm)
                } else {
                    clipCTM = clipOwnTransform.concatenating(ctm)
                }
            } else {
                clipCTM = clipOwnTransform.concatenating(ctm)
            }

            var combined = VectorPath()
            var clipRule: FillRule = .nonZero
            let clipStyle = computeStyle(for: clipEl, parent: Style(), units: units)

            func collectClipShapes(from container: SVGElement, parentStyle: Style, curCTM: CGAffineTransform) {
                for item in container.children {
                    guard case .element(let child) = item else { continue }
                    let st = computeStyle(for: child, parent: parentStyle.inheritedForChild(), units: units)
                    let t = SVGTransform.parse(child.attributes["transform"]).concatenating(curCTM)
                    let tag = child.localTag
                    switch tag {
                    case "path":
                        if let d = child.attributes["d"] {
                            combined = combined + SVGPathParser.parsePath(d).applying(t)
                            clipRule = st.clipRule
                        }
                    case "rect":
                        if let (p, _, _) = buildRect(child, units: units) {
                            combined = combined + p.applying(t)
                            clipRule = st.clipRule
                        }
                    case "circle":
                        if let (p, _, _) = buildCircle(child, units: units) {
                            combined = combined + p.applying(t)
                            clipRule = st.clipRule
                        }
                    case "ellipse":
                        if let (p, _, _) = buildEllipse(child, units: units) {
                            combined = combined + p.applying(t)
                            clipRule = st.clipRule
                        }
                    case "polygon":
                        if let pts = child.attributes["points"].map(SVGPathParser.parsePoints), pts.count >= 2 {
                            combined = combined + VectorPath.polygon(pts, closed: true).applying(t)
                            clipRule = st.clipRule
                        }
                    case "use":
                        if let targetRef = fragmentID(from: child.href), let targetEl = dom.elementsByID[targetRef],
                           !activeUseIDs.contains(targetRef), useDepth < SVGImporter.maxUseDepth {
                            activeUseIDs.insert(targetRef); useDepth += 1
                            let ux = SVGUnits.parseLength(child.attributes["x"], axis: .x, context: units) ?? 0
                            let uy = SVGUnits.parseLength(child.attributes["y"], axis: .y, context: units) ?? 0
                            let ut = CGAffineTransform(translationX: ux, y: uy).concatenating(t)
                            let wrapper = SVGElement(tag: "g", attributes: [:], parent: nil)
                            wrapper.children = [.element(targetEl)]
                            collectClipShapes(from: wrapper, parentStyle: st, curCTM: ut)
                            activeUseIDs.remove(targetRef); useDepth -= 1
                        }
                    case "g":
                        collectClipShapes(from: child, parentStyle: st, curCTM: t)
                    default:
                        break
                    }
                }
            }

            collectClipShapes(from: clipEl, parentStyle: clipStyle, curCTM: clipCTM)
            guard !combined.isEmpty else { return target }

            let clipNode = Node.path(combined, appearance: Appearance(), fillRule: clipRule)
            let clippedChildren: [Node]
            if case .group(let g) = target.content, !g.isClipGroup,
               target.opacity == 1, target.blendMode == .normal, target.appearance.effects.isEmpty {
                clippedChildren = g.children + [clipNode]
            } else {
                clippedChildren = [target, clipNode]
            }
            var clipGroup = Node.group(clippedChildren, name: target.name, isClipGroup: true)
            clipGroup.isVisible = target.isVisible
            return clipGroup
        }

        // MARK: - Text, <tspan> & <textPath>

        private func importText(_ el: SVGElement, style: Style, ctm: CGAffineTransform, units: SVGUnitContext) -> [Node] {
            // Handle `<textPath>` elements by mapping them directly to `TextFrame.onPath`.
            let textPathElements = el.elementChildren.filter { $0.localTag == "textpath" }
            if !textPathElements.isEmpty {
                var pathTextNodes: [Node] = []
                for tpEl in textPathElements {
                    if let node = importTextPath(tpEl, textElement: el, textStyle: style, ctm: ctm, units: units) {
                        pathTextNodes.append(node)
                    }
                }
                if !pathTextNodes.isEmpty {
                    if pathTextNodes.count == 1 { return pathTextNodes }
                    var group = Node.group(pathTextNodes, name: el.attributes["data-name"] ?? el.id ?? "")
                    group.opacity = clamp(style.opacity, 0, 1)
                    group.blendMode = style.blendMode
                    group.isVisible = !style.displayNone && style.visibility
                    return [group]
                }
            }

            let baseX = firstCoordinate(el.attributes["x"], axis: .x, units: units) ?? 0
            let baseY = firstCoordinate(el.attributes["y"], axis: .y, units: units) ?? 0
            let baseDX = firstCoordinate(el.attributes["dx"], axis: .x, units: units) ?? 0
            let baseDY = firstCoordinate(el.attributes["dy"], axis: .y, units: units) ?? 0

            struct RunEntry {
                var run: TextRun
                var preserveSpace: Bool
            }

            struct PositionedChunk {
                var x: Double
                var y: Double
                var runs: [TextRun]
                var alignment: TextAlignment
                var isExplicitLine: Bool
            }

            var chunks: [PositionedChunk] = []
            var currentX = baseX + baseDX
            var currentY = baseY + baseDY
            var currentRuns: [RunEntry] = []
            var chunkEndsWithSpace = false
            var currentChunkHasExplicitPos = false

            func flushChunk(keepEmptyIfExplicit: Bool) {
                var entries = currentRuns
                if !entries.isEmpty {
                    if !entries[0].preserveSpace {
                        entries[0].run.text = trimLeadingSpace(entries[0].run.text)
                    }
                    let last = entries.count - 1
                    if !entries[last].preserveSpace {
                        entries[last].run.text = trimTrailingSpace(entries[last].run.text)
                    }
                    entries.removeAll { $0.run.text.isEmpty }
                }
                let finalRuns = entries.map(\.run)
                if !finalRuns.isEmpty || (keepEmptyIfExplicit && currentChunkHasExplicitPos) {
                    chunks.append(PositionedChunk(
                        x: currentX,
                        y: currentY,
                        runs: finalRuns,
                        alignment: style.textAnchor,
                        isExplicitLine: currentChunkHasExplicitPos
                    ))
                }
                currentRuns = []
                chunkEndsWithSpace = false
                currentChunkHasExplicitPos = false
            }

            func collect(_ node: SVGElement, nodeStyle: Style, isRoot: Bool) {
                for child in node.children {
                    switch child {
                    case .text(let raw):
                        let text: String
                        if nodeStyle.xmlSpacePreserve {
                            text = normalizeTextWhitespace(raw, preserve: true, collapseLeading: false)
                        } else {
                            let collapseLeading = currentRuns.isEmpty || chunkEndsWithSpace
                            text = normalizeTextWhitespace(raw, preserve: false, collapseLeading: collapseLeading)
                        }
                        guard !text.isEmpty else { continue }
                        let charStyle = makeCharacterStyle(
                            for: nodeStyle, baseStyle: style, isOverride: !isRoot,
                            approxBounds: CGRect(x: currentX, y: currentY - nodeStyle.fontSize, width: max(nodeStyle.fontSize * 4, 1), height: nodeStyle.fontSize),
                            ctm: ctm, units: units
                        )
                        currentRuns.append(RunEntry(run: TextRun(text, style: charStyle), preserveSpace: nodeStyle.xmlSpacePreserve))
                        chunkEndsWithSpace = text.hasSuffix(" ")

                    case .element(let sub):
                        let subTag = sub.localTag
                        if subTag == "textpath" {
                            // Unresolvable <textPath> fallback: import text runs as plain text and warn.
                            textPathFallbackCount += 1
                            let subStyle = computeStyle(for: sub, parent: nodeStyle.inheritedForChild(), units: units)
                            collect(sub, nodeStyle: subStyle, isRoot: false)
                            continue
                        }
                        guard subTag == "tspan" else { continue }
                        let subStyle = computeStyle(for: sub, parent: nodeStyle.inheritedForChild(), units: units)
                        if subStyle.displayNone { continue }
                        let subUnits = SVGUnitContext(viewportWidth: units.viewportWidth, viewportHeight: units.viewportHeight, fontSize: subStyle.fontSize)
                        let tx = firstCoordinate(sub.attributes["x"], axis: .x, units: subUnits)
                        let ty = firstCoordinate(sub.attributes["y"], axis: .y, units: subUnits)
                        let dx = firstCoordinate(sub.attributes["dx"], axis: .x, units: subUnits)
                        let dy = firstCoordinate(sub.attributes["dy"], axis: .y, units: subUnits)

                        if tx != nil || ty != nil || (dy != nil && abs(dy!) > 1e-6) {
                            let newX = (tx ?? currentX) + (dx ?? 0)
                            let newY = (ty ?? currentY) + (dy ?? 0)
                            if !currentRuns.isEmpty || currentChunkHasExplicitPos {
                                flushChunk(keepEmptyIfExplicit: true)
                            }
                            currentX = newX
                            currentY = newY
                            currentChunkHasExplicitPos = true
                        }
                        collect(sub, nodeStyle: subStyle, isRoot: false)
                    }
                }
            }

            collect(el, nodeStyle: style, isRoot: true)
            flushChunk(keepEmptyIfExplicit: true)

            // Drop solitary empty chunk (nothing to render).
            if chunks.count <= 1 && chunks.allSatisfy({ $0.runs.isEmpty }) {
                return []
            }

            // Check if all chunks form a single evenly-spaced vertical column -> merge into one multiline TextContent!
            if chunks.count > 1,
               chunks.allSatisfy({ abs($0.x - chunks[0].x) < 1e-3 }) {
                let deltas = (1..<chunks.count).map { chunks[$0].y - chunks[$0 - 1].y }
                let firstDelta = deltas[0]
                if firstDelta > 0, deltas.allSatisfy({ abs($0 - firstDelta) < 0.5 }) {
                    let fallbackStyle = chunks.compactMap { $0.runs.first?.style }.first
                        ?? makeCharacterStyle(for: style, baseStyle: style, isOverride: false,
                                              approxBounds: CGRect(x: chunks[0].x, y: chunks[0].y - style.fontSize, width: style.fontSize, height: style.fontSize),
                                              ctm: ctm, units: units)
                    var mergedRuns: [TextRun] = []
                    for (idx, chunk) in chunks.enumerated() {
                        if idx > 0 {
                            let nlStyle = chunk.runs.first?.style ?? mergedRuns.last?.style ?? fallbackStyle
                            mergedRuns.append(TextRun("\n", style: nlStyle))
                        }
                        mergedRuns.append(contentsOf: chunk.runs)
                    }
                    let paragraph = ParagraphStyle(alignment: style.textAnchor, leading: firstDelta)
                    let transform = CGAffineTransform(translationX: chunks[0].x, y: chunks[0].y).concatenating(ctm)
                    let content = TextContent(runs: mergedRuns, paragraph: paragraph, frame: .point, transform: transform)
                    let (appearance, _) = buildAppearance(style: style, localBounds: { TextLayout(content).bounds }, ctm: ctm, units: units)
                    let node = Node(
                        name: el.attributes["data-name"] ?? el.id ?? "",
                        content: .text(content),
                        appearance: appearance,
                        opacity: clamp(style.opacity, 0, 1),
                        blendMode: style.blendMode,
                        isVisible: !style.displayNone && style.visibility
                    )
                    return [node]
                }
            }

            // Otherwise emit one TextContent per non-empty positioned chunk (grouped if > 1).
            let nonEmptyChunks = chunks.filter { !$0.runs.isEmpty }
            guard !nonEmptyChunks.isEmpty else { return [] }

            var textNodes: [Node] = []
            for chunk in nonEmptyChunks {
                let paragraph = ParagraphStyle(alignment: chunk.alignment)
                let transform = CGAffineTransform(translationX: chunk.x, y: chunk.y).concatenating(ctm)
                let content = TextContent(runs: chunk.runs, paragraph: paragraph, frame: .point, transform: transform)
                let approxBounds = CGRect(x: chunk.x, y: chunk.y - style.fontSize, width: max(style.fontSize * 4, 1), height: style.fontSize * 1.2)
                let (appearance, _) = buildAppearance(style: style, localBounds: { approxBounds }, ctm: ctm, units: units)
                let node = Node(
                    name: nonEmptyChunks.count == 1 ? (el.attributes["data-name"] ?? el.id ?? "") : "",
                    content: .text(content),
                    appearance: appearance,
                    opacity: nonEmptyChunks.count == 1 ? clamp(style.opacity, 0, 1) : 1,
                    blendMode: nonEmptyChunks.count == 1 ? style.blendMode : .normal,
                    isVisible: !style.displayNone && style.visibility
                )
                textNodes.append(node)
            }
            if textNodes.count == 1 { return textNodes }
            var group = Node.group(textNodes, name: el.attributes["data-name"] ?? el.id ?? "")
            group.opacity = clamp(style.opacity, 0, 1)
            group.blendMode = style.blendMode
            group.isVisible = !style.displayNone && style.visibility
            return [group]
        }

        private func importTextPath(_ tpEl: SVGElement, textElement: SVGElement, textStyle: Style,
                                    ctm: CGAffineTransform, units: SVGUnitContext) -> Node? {
            let tpStyle = computeStyle(for: tpEl, parent: textStyle.inheritedForChild(), units: units)
            if tpStyle.displayNone { return nil }
            let tpUnits = SVGUnitContext(viewportWidth: units.viewportWidth, viewportHeight: units.viewportHeight, fontSize: tpStyle.fontSize)

            // Resolve path geometry from `href` / `xlink:href` or SVG 2 inline `path` attribute.
            var resolvedPath: VectorPath?
            if let ref = fragmentID(from: tpEl.href), let targetEl = dom.elementsByID[ref] {
                if var raw = shapePath(for: targetEl, units: tpUnits) {
                    let refT = SVGTransform.parse(targetEl.attributes["transform"])
                    if !refT.isIdentity { raw.apply(refT) }
                    resolvedPath = raw
                }
            } else if let inlineD = tpEl.attributes["path"], !inlineD.isEmpty {
                let p = SVGPathParser.parsePath(inlineD)
                if !p.isEmpty { resolvedPath = p }
            }

            guard var path = resolvedPath, !path.isEmpty else { return nil }

            if tpEl.attributes["side"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "right" {
                path = path.reversed()
            }

            // Parse `startOffset` (percentage of path length or absolute length).
            let offset: Double
            if let rawOffset = tpEl.attributes["startOffset"]?.trimmingCharacters(in: .whitespacesAndNewlines), !rawOffset.isEmpty {
                if rawOffset.hasSuffix("%"), let pct = Double(rawOffset.dropLast().trimmingCharacters(in: .whitespacesAndNewlines)), pct.isFinite {
                    offset = (pct / 100.0) * path.length
                } else {
                    offset = SVGUnits.parseLength(rawOffset, axis: .other, context: tpUnits) ?? 0
                }
            } else {
                offset = 0
            }

            // Collect styled runs inside `<textPath>` (honouring nested `<tspan>` and whitespace rules).
            struct RunEntry { var run: TextRun; var preserveSpace: Bool }
            var entries: [RunEntry] = []
            var endsWithSpace = false

            func collectTP(_ node: SVGElement, nodeStyle: Style, isRoot: Bool) {
                for child in node.children {
                    switch child {
                    case .text(let raw):
                        let text: String
                        if nodeStyle.xmlSpacePreserve {
                            text = normalizeTextWhitespace(raw, preserve: true, collapseLeading: false)
                        } else {
                            text = normalizeTextWhitespace(raw, preserve: false, collapseLeading: entries.isEmpty || endsWithSpace)
                        }
                        guard !text.isEmpty else { continue }
                        let charStyle = makeCharacterStyle(
                            for: nodeStyle, baseStyle: tpStyle, isOverride: !isRoot,
                            approxBounds: path.bounds, ctm: ctm, units: tpUnits
                        )
                        entries.append(RunEntry(run: TextRun(text, style: charStyle), preserveSpace: nodeStyle.xmlSpacePreserve))
                        endsWithSpace = text.hasSuffix(" ")
                    case .element(let sub):
                        guard sub.localTag == "tspan" else { continue }
                        let subStyle = computeStyle(for: sub, parent: nodeStyle.inheritedForChild(), units: tpUnits)
                        if subStyle.displayNone { continue }
                        collectTP(sub, nodeStyle: subStyle, isRoot: false)
                    }
                }
            }

            collectTP(tpEl, nodeStyle: tpStyle, isRoot: true)
            if !entries.isEmpty {
                if !entries[0].preserveSpace {
                    entries[0].run.text = trimLeadingSpace(entries[0].run.text)
                }
                let last = entries.count - 1
                if !entries[last].preserveSpace {
                    entries[last].run.text = trimTrailingSpace(entries[last].run.text)
                }
                entries.removeAll { $0.run.text.isEmpty }
            }
            let runs = entries.map(\.run)
            guard !runs.isEmpty else { return nil }

            let paragraph = ParagraphStyle(alignment: tpStyle.textAnchor)
            let content = TextContent(runs: runs, paragraph: paragraph, frame: .onPath(path, offset: offset), transform: ctm)
            let (appearance, _) = buildAppearance(style: tpStyle, localBounds: { path.bounds }, ctm: ctm, units: tpUnits)
            return Node(
                name: textElement.attributes["data-name"] ?? textElement.id ?? "",
                content: .text(content),
                appearance: appearance,
                opacity: clamp(textStyle.opacity * tpStyle.opacity, 0, 1),
                blendMode: tpStyle.blendMode != .normal ? tpStyle.blendMode : textStyle.blendMode,
                isVisible: !textStyle.displayNone && textStyle.visibility && tpStyle.visibility
            )
        }

        private func makeCharacterStyle(for st: Style, baseStyle: Style, isOverride: Bool,
                                        approxBounds: CGRect, ctm: CGAffineTransform,
                                        units: SVGUnitContext) -> CharacterStyle {
            let fontName = resolveFontName(family: st.fontFamily, weight: st.fontWeight, style: st.fontStyle)
            let tracking = st.fontSize > 0 ? (st.letterSpacing / st.fontSize) * 1000.0 : 0
            let deco = st.textDecoration.lowercased()
            var runFill: Paint? = nil
            if isOverride && (st.fill != baseStyle.fill || abs(st.fillOpacity - baseStyle.fillOpacity) > 1e-6) {
                if let paint = resolvePaint(st.fill, opacity: st.fillOpacity, currentColor: st.color,
                                            localBounds: { approxBounds }, ctm: ctm, units: units).paint {
                    if case .solid(let c) = paint, abs(st.fillOpacity - 1) > 1e-6 {
                        runFill = .solid(c.withAlpha(clamp(c.a * st.fillOpacity, 0, 1)))
                    } else {
                        runFill = paint
                    }
                }
            }
            return CharacterStyle(
                fontName: fontName,
                size: max(st.fontSize, 0.1),
                tracking: tracking,
                baselineShift: 0,
                fill: runFill,
                underline: deco.contains("underline"),
                strikethrough: deco.contains("line-through")
            )
        }

        private func firstCoordinate(_ raw: String?, axis: SVGLengthAxis, units: SVGUnitContext) -> Double? {
            guard let raw else { return nil }
            let first = raw.split(whereSeparator: { $0.isWhitespace || $0 == "," }).first.map(String.init)
            return SVGUnits.parseLength(first, axis: axis, context: units)
        }

        private func normalizeTextWhitespace(_ raw: String, preserve: Bool, collapseLeading: Bool) -> String {
            if preserve {
                // Per SVG 1.1 §10.15 xml:space="preserve": convert CR/LF to space, keep all spaces intact.
                guard raw.contains("\r") || raw.contains("\n") else { return raw }
                return raw.replacingOccurrences(of: "\r\n", with: " ")
                    .replacingOccurrences(of: "\r", with: " ")
                    .replacingOccurrences(of: "\n", with: " ")
            }
            var out = ""
            out.reserveCapacity(raw.count)
            var inSpace = collapseLeading
            for ch in raw {
                if ch.isWhitespace {
                    if !inSpace {
                        out.append(" ")
                        inSpace = true
                    }
                } else {
                    out.append(ch)
                    inSpace = false
                }
            }
            return out
        }

        private func trimLeadingSpace(_ s: String) -> String {
            var idx = s.startIndex
            while idx < s.endIndex && s[idx] == " " { idx = s.index(after: idx) }
            return String(s[idx...])
        }

        private func trimTrailingSpace(_ s: String) -> String {
            var end = s.endIndex
            while end > s.startIndex && s[s.index(before: end)] == " " { end = s.index(before: end) }
            return String(s[..<end])
        }

        private func resolveFontName(family: String, weight: String, style: String) -> String {
            let cacheKey = "\(family)\u{0}\(weight)\u{0}\(style)"
            if let cached = fontNameCache[cacheKey] { return cached }

            let candidates = family.split(separator: ",").map { raw -> String in
                var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if (s.hasPrefix("\"") && s.hasSuffix("\"")) || (s.hasPrefix("'") && s.hasSuffix("'")) {
                    s = String(s.dropFirst().dropLast())
                }
                return s
            }.filter { !$0.isEmpty }

            let lowerWeight = weight.lowercased()
            let numericWeight = Int(lowerWeight)
            let isBold = lowerWeight == "bold" || lowerWeight == "bolder" || (numericWeight != nil && numericWeight! >= 600)
            let lowerStyle = style.lowercased()
            let isItalic = lowerStyle == "italic" || lowerStyle == "oblique"

            var desiredTraits: CTFontSymbolicTraits = []
            if isBold { desiredTraits.insert(.boldTrait) }
            if isItalic { desiredTraits.insert(.italicTrait) }

            for candidate in candidates {
                let mapped: String
                switch candidate.lowercased() {
                case "sans-serif", "system-ui", "-apple-system", "ui-sans-serif": mapped = "Helvetica Neue"
                case "serif", "ui-serif": mapped = "Times New Roman"
                case "monospace", "ui-monospace": mapped = "Menlo"
                case "cursive": mapped = "Snell Roundhand"
                case "fantasy": mapped = "Papyrus"
                default: mapped = candidate
                }

                // Try matching via CoreText descriptor for family name or PostScript name.
                let attrs: [CFString: Any] = [kCTFontFamilyNameAttribute: mapped]
                let desc = CTFontDescriptorCreateWithAttributes(attrs as CFDictionary)
                if let matched = CTFontDescriptorCreateMatchingFontDescriptor(desc, nil) {
                    var font = CTFontCreateWithFontDescriptor(matched, 12, nil)
                    if !desiredTraits.isEmpty,
                       let styled = CTFontCreateCopyWithSymbolicTraits(font, 12, nil, desiredTraits, desiredTraits) {
                        font = styled
                    }
                    let ps = CTFontCopyPostScriptName(font) as String
                    fontNameCache[cacheKey] = ps
                    return ps
                }

                // Also try PostScript name directly (e.g., "HelveticaNeue-Bold").
                let psAttrs: [CFString: Any] = [kCTFontNameAttribute: mapped]
                let psDesc = CTFontDescriptorCreateWithAttributes(psAttrs as CFDictionary)
                if let matched = CTFontDescriptorCreateMatchingFontDescriptor(psDesc, nil) {
                    var font = CTFontCreateWithFontDescriptor(matched, 12, nil)
                    if !desiredTraits.isEmpty,
                       let styled = CTFontCreateCopyWithSymbolicTraits(font, 12, nil, desiredTraits, desiredTraits) {
                        font = styled
                    }
                    let ps = CTFontCopyPostScriptName(font) as String
                    fontNameCache[cacheKey] = ps
                    return ps
                }
            }

            // Fallback to HelveticaNeue with traits.
            let fallback: String = switch (isBold, isItalic) {
            case (true, true): "HelveticaNeue-BoldItalic"
            case (true, false): "HelveticaNeue-Bold"
            case (false, true): "HelveticaNeue-Italic"
            case (false, false): "HelveticaNeue"
            }
            fontNameCache[cacheKey] = fallback
            return fallback
        }

        // MARK: - Images (`data:` URIs)

        private func importImage(_ el: SVGElement, style: Style, ctm: CGAffineTransform,
                                 units: SVGUnitContext) -> (Node, CGRect)? {
            guard let href = el.href?.trimmingCharacters(in: .whitespacesAndNewlines), !href.isEmpty else { return nil }
            guard href.lowercased().hasPrefix("data:") else {
                externalImageCount += 1
                return nil
            }
            guard let imageBytes = decodeDataURI(href), let asset = ImageAsset(data: imageBytes) else {
                externalImageCount += 1
                return nil
            }

            assets[asset.id] = asset
            let x = SVGUnits.parseLength(el.attributes["x"], axis: .x, context: units) ?? 0
            let y = SVGUnits.parseLength(el.attributes["y"], axis: .y, context: units) ?? 0
            let w = SVGUnits.parseLength(el.attributes["width"], axis: .x, context: units) ?? asset.pixelSize.width
            let h = SVGUnits.parseLength(el.attributes["height"], axis: .y, context: units) ?? asset.pixelSize.height
            guard w > 0, h > 0, asset.pixelSize.width > 0, asset.pixelSize.height > 0 else { return nil }

            let targetRect = CGRect(x: x, y: y, width: w, height: h)
            let naturalRect = CGRect(origin: .zero, size: asset.pixelSize)
            let fitTransform = SVGTransform.viewBoxTransform(
                viewBox: naturalRect,
                viewport: targetRect,
                preserveAspectRatio: el.attributes["preserveAspectRatio"]
            )
            let finalTransform = fitTransform.concatenating(ctm)

            let node = Node(
                name: el.attributes["data-name"] ?? el.id ?? "",
                content: .image(ImageContent(asset: asset.id, size: asset.pixelSize, transform: finalTransform)),
                appearance: Appearance(fills: [], strokes: [], effects: resolveEffects(style: style, ctm: ctm)),
                opacity: clamp(style.opacity, 0, 1),
                blendMode: style.blendMode,
                isVisible: !style.displayNone && style.visibility
            )
            return (node, targetRect)
        }

        private func decodeDataURI(_ uri: String) -> Data? {
            guard let comma = uri.firstIndex(of: ",") else { return nil }
            let header = uri[uri.index(uri.startIndex, offsetBy: 5)..<comma].lowercased()
            let payload = String(uri[uri.index(after: comma)...])
            if header.contains(";base64") {
                return Data(base64Encoded: payload, options: .ignoreUnknownCharacters)
            }
            return payload.removingPercentEncoding?.data(using: .utf8)
        }

        // MARK: - Appearance, gradients, filters

        private func buildAppearance(style: Style, localBounds: () -> CGRect, ctm: CGAffineTransform,
                                     units: SVGUnitContext) -> (Appearance, Bool) {
            var fills: [Fill] = []
            var strokes: [Stroke] = []
            var fillWasUnsupportedPattern = false

            let fillRes = resolvePaint(style.fill, opacity: style.fillOpacity, currentColor: style.color,
                                       localBounds: localBounds, ctm: ctm, units: units)
            if let paint = fillRes.paint {
                fills.append(Fill(paint, opacity: clamp(style.fillOpacity, 0, 1)))
            } else if fillRes.wasUnsupportedPattern {
                fillWasUnsupportedPattern = true
            }

            let strokeRes = resolvePaint(style.stroke, opacity: style.strokeOpacity, currentColor: style.color,
                                         localBounds: localBounds, ctm: ctm, units: units)
            if let paint = strokeRes.paint, style.strokeWidth > 0 {
                strokes.append(Stroke(
                    paint,
                    width: style.strokeWidth,
                    cap: style.strokeLineCap,
                    join: style.strokeLineJoin,
                    miterLimit: max(style.strokeMiterLimit, 1),
                    dashes: style.strokeDashArray,
                    dashPhase: style.strokeDashOffset,
                    opacity: clamp(style.strokeOpacity, 0, 1)
                ))
            }

            let effects = resolveEffects(style: style, ctm: ctm)
            let vanished = fillWasUnsupportedPattern && fills.isEmpty && strokes.isEmpty
            return (Appearance(fills: fills, strokes: strokes, effects: effects), vanished)
        }

        private func resolvePaint(_ value: SVGPaintValue, opacity: Double, currentColor: RGBAColor,
                                  localBounds: () -> CGRect, ctm: CGAffineTransform,
                                  units: SVGUnitContext) -> (paint: Paint?, wasUnsupportedPattern: Bool) {
            switch value {
            case .none:
                return (nil, false)
            case .color(let c):
                return (.solid(c), false)
            case .currentColor:
                return (.solid(currentColor), false)
            case .contextFill:
                return (contextFillPaint, false)
            case .contextStroke:
                return (contextStrokePaint, false)
            case .url(let id, let fallback):
                guard let el = dom.elementsByID[id] else {
                    return (fallback.map { .solid($0) }, false)
                }
                let tag = el.localTag
                if tag == "lineargradient" || tag == "radialgradient" {
                    if let paint = buildGradientPaint(from: el, localBounds: localBounds, ctm: ctm, units: units) {
                        return (paint, false)
                    }
                    return (fallback.map { .solid($0) }, false)
                }
                if tag == "pattern" {
                    patternCount += 1
                    if let fallback { return (.solid(fallback), false) }
                    return (nil, true)
                }
                return (fallback.map { .solid($0) }, false)
            }
        }

        private func buildGradientPaint(from element: SVGElement, localBounds: () -> CGRect,
                                        ctm: CGAffineTransform, units: SVGUnitContext) -> Paint? {
            // Walk href inheritance chain (child -> parent -> ...).
            var chain: [SVGElement] = []
            var seen: Set<String> = []
            var cursor: SVGElement? = element
            while let cur = cursor, chain.count < 32 {
                if let id = cur.id {
                    if !seen.insert(id).inserted { break }
                }
                chain.append(cur)
                if let ref = fragmentID(from: cur.href), let next = dom.elementsByID[ref] {
                    let nextTag = next.localTag
                    if nextTag == "lineargradient" || nextTag == "radialgradient" {
                        cursor = next
                        continue
                    }
                }
                cursor = nil
            }

            let isRadial = element.localTag == "radialgradient"
            func attr(_ name: String) -> String? {
                for el in chain {
                    if let v = el.attributes[name] { return v }
                }
                return nil
            }

            // Stops come from the first gradient in the chain that defines <stop> elements.
            var stops: [GradientStop] = []
            for el in chain {
                let stopEls = el.elementChildren.filter { $0.localTag == "stop" }
                if !stopEls.isEmpty {
                    let gradStyle = computeStyle(for: el, parent: Style(), units: units)
                    var prevOffset = 0.0
                    for stopEl in stopEls {
                        let st = computeStyle(for: stopEl, parent: gradStyle.inheritedForChild(), units: units)
                        let rawOffset = SVGUnits.parseFractionOrNumber(stopEl.attributes["offset"]) ?? 0
                        let clamped = max(prevOffset, clamp(rawOffset, 0, 1))
                        prevOffset = clamped
                        let color = st.stopColor.withAlpha(clamp(st.stopColor.a * st.stopOpacity, 0, 1))
                        stops.append(GradientStop(offset: clamped, color: color))
                    }
                    break
                }
            }

            guard !stops.isEmpty else { return nil }
            if stops.count == 1 { return .solid(stops[0].color) }

            let spread = (attr("spreadMethod") ?? "pad").lowercased()
            if spread == "reflect" || spread == "repeat" {
                spreadMethodCount += 1
            }

            let userSpaceOnUse = attr("gradientUnits") == "userSpaceOnUse"
            let gradTransform = SVGTransform.parse(attr("gradientTransform"))

            let totalT: CGAffineTransform
            if userSpaceOnUse {
                totalT = gradTransform.concatenating(ctm)
            } else {
                let rawBox = localBounds()
                let box = rawBox.isNull ? CGRect(x: 0, y: 0, width: 1, height: 1) : rawBox
                let bboxT = CGAffineTransform(a: box.width, b: 0, c: 0, d: box.height, tx: box.minX, ty: box.minY)
                totalT = gradTransform.concatenating(bboxT).concatenating(ctm)
            }

            func coord(_ name: String, defaultOBB: Double, axis: SVGLengthAxis) -> Double {
                if userSpaceOnUse {
                    let defaultUSOU: Double = switch axis {
                    case .x: defaultOBB * units.viewportWidth
                    case .y: defaultOBB * units.viewportHeight
                    case .other: defaultOBB * units.diagonalReference
                    }
                    return SVGUnits.parseLength(attr(name), axis: axis, context: units) ?? defaultUSOU
                } else {
                    return SVGUnits.parseFractionOrNumber(attr(name)) ?? defaultOBB
                }
            }

            if !isRadial {
                let x1 = coord("x1", defaultOBB: 0, axis: .x)
                let y1 = coord("y1", defaultOBB: 0, axis: .y)
                let x2 = coord("x2", defaultOBB: 1, axis: .x)
                let y2 = coord("y2", defaultOBB: 0, axis: .y)

                let p0 = CGPoint(x: x1, y: y1).applying(totalT)
                let dx = x2 - x1
                let dy = y2 - y1
                let dLen2 = dx * dx + dy * dy
                let det = totalT.a * totalT.d - totalT.b * totalT.c

                let p1: CGPoint
                if abs(det) > 1e-12 && dLen2 > 1e-12 {
                    // Exact normal-preserving transform under arbitrary affine matrices (including OBB non-square rects).
                    let gx = (totalT.d * dx - totalT.b * dy) / (det * dLen2)
                    let gy = (-totalT.c * dx + totalT.a * dy) / (det * dLen2)
                    let gLen2 = gx * gx + gy * gy
                    if gLen2 > 1e-18 {
                        p1 = CGPoint(x: p0.x + gx / gLen2, y: p0.y + gy / gLen2)
                    } else {
                        p1 = CGPoint(x: x2, y: y2).applying(totalT)
                    }
                } else {
                    p1 = CGPoint(x: x2, y: y2).applying(totalT)
                }

                return .gradient(Gradient(kind: .linear, stops: stops, start: p0, end: p1))
            } else {
                let cx = coord("cx", defaultOBB: 0.5, axis: .x)
                let cy = coord("cy", defaultOBB: 0.5, axis: .y)
                let r = max(0, coord("r", defaultOBB: 0.5, axis: .other))

                var effCenterX = cx
                var effCenterY = cy
                var focalLinear = CGAffineTransform.identity

                if attr("fx") != nil || attr("fy") != nil {
                    var fx = attr("fx") != nil ? coord("fx", defaultOBB: 0.5, axis: .x) : cx
                    var fy = attr("fy") != nil ? coord("fy", defaultOBB: 0.5, axis: .y) : cy
                    let fdx = fx - cx
                    let fdy = fy - cy
                    let fDist = hypot(fdx, fdy)
                    if fDist > max(1e-3 * max(r, 1), 1e-4) {
                        focalGradientCount += 1
                        // Clamp focal point inside outer circle per SVG spec.
                        let clampedDist: Double
                        if r > 1e-9 && fDist >= r * 0.999 {
                            let s = (r * 0.999) / fDist
                            fx = cx + fdx * s
                            fy = cy + fdy * s
                            clampedDist = r * 0.999
                        } else {
                            clampedDist = fDist
                        }
                        // Closest concentric elliptical approximation: place center at the focal point
                        // (exact inner highlight), keep mean radius `r` along the focal axis, and fit
                        // the perpendicular chord half-length `sqrt(r^2 - d^2)` (clamped >= 0.5*r).
                        effCenterX = fx
                        effCenterY = fy
                        if r > 1e-9 {
                            let ratio = clampedDist / r
                            let perpRatio = max(sqrt(max(0, 1.0 - ratio * ratio)), 0.5)
                            let angle = atan2(cy - fy, cx - fx)
                            focalLinear = CGAffineTransform(scaleX: 1.0, y: perpRatio)
                                .concatenating(CGAffineTransform(rotationAngle: angle))
                        }
                    }
                }

                let center = CGPoint(x: effCenterX, y: effCenterY).applying(totalT)
                let totalLinear = CGAffineTransform(a: totalT.a, b: totalT.b, c: totalT.c, d: totalT.d, tx: 0, ty: 0)
                let combinedLinear = focalLinear.concatenating(totalLinear)

                // Decompose the transformed circle of radius `r` into major/minor axes via 2x2 A*A^T eigendecomposition.
                let a00 = combinedLinear.a * r, a01 = combinedLinear.c * r
                let a10 = combinedLinear.b * r, a11 = combinedLinear.d * r
                let b00 = a00 * a00 + a01 * a01
                let b01 = a00 * a10 + a01 * a11
                let b11 = a10 * a10 + a11 * a11
                let trace = b00 + b11
                let diff = b00 - b11
                let disc = hypot(diff, 2 * b01)
                let majorR = sqrt(max(0, (trace + disc) * 0.5))
                let minorR = sqrt(max(0, (trace - disc) * 0.5))
                let theta = 0.5 * atan2(2 * b01, diff)

                let end = CGPoint(x: center.x + cos(theta) * majorR, y: center.y + sin(theta) * majorR)
                let aspect = majorR > 1e-9 ? clamp(minorR / majorR, 0.0001, 1.0) : 1.0

                return .gradient(Gradient(kind: .radial, stops: stops, start: center, end: end, aspectRatio: aspect))
            }
        }

        private func resolveEffects(style: Style, ctm: CGAffineTransform) -> [Effect] {
            guard let raw = style.filterValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty, raw.lowercased() != "none" else { return [] }

            let scale = Double(ctm.meanScale)

            // Handle `url(#filterID)`
            if let id = extractURLFragment(raw) {
                guard let filterEl = dom.elementsByID[id], filterEl.localTag == "filter" else { return [] }
                return parseSVGFilterElement(filterEl, id: id, scale: scale, currentColor: style.color)
            }

            // Handle CSS filter shorthands: `blur(...)` and `drop-shadow(...)`
            var effects: [Effect] = []
            let lower = raw.lowercased()
            if lower.hasPrefix("blur("), let close = raw.firstIndex(of: ")") {
                let inner = String(raw[raw.index(raw.startIndex, offsetBy: 5)..<close])
                let units = SVGUnitContext(viewportWidth: 100, viewportHeight: 100, fontSize: style.fontSize)
                if let r = SVGUnits.parseLength(inner, axis: .other, context: units), r > 0 {
                    effects.append(.gaussianBlur(radius: r * scale))
                    return effects
                }
            }
            if lower.hasPrefix("drop-shadow("), let close = raw.lastIndex(of: ")") {
                let inner = String(raw[raw.index(raw.startIndex, offsetBy: 12)..<close])
                if let ds = parseCSSDropShadow(inner, scale: scale, currentColor: style.color, fontSize: style.fontSize) {
                    effects.append(ds)
                    return effects
                }
            }

            recordUnsupportedFilter(raw)
            return []
        }

        private func resolveFloodColor(on el: SVGElement, currentColor: RGBAColor) -> RGBAColor {
            let parsed = SVGColor.parseColor(el.attributes["flood-color"] ?? "black", currentColor: currentColor) ?? .black
            let floodOpacity = Double(el.attributes["flood-opacity"] ?? "1") ?? 1
            let alpha = clamp(parsed.a * floodOpacity, 0, 1)
            if let rawInk = el.attributes["data-vecta-flood-ink"], let inks = SVGColor.parseInk(rawInk) {
                return inkColor(inks, alpha: alpha)
            }
            return refreshIfInk(parsed).withAlpha(alpha)
        }

        private func parseSVGFilterElement(_ filterEl: SVGElement, id: String, scale: Double,
                                           currentColor: RGBAColor) -> [Effect] {
            let primitives = filterEl.elementChildren
            guard !primitives.isEmpty else { return [] }
            let tags = primitives.map(\.localTag)

            // Simple single Gaussian blur
            if primitives.count == 1 && tags[0] == "fegaussianblur" {
                let nums = SVGUnits.parseNumberList(primitives[0].attributes["stdDeviation"] ?? "0")
                let r = nums.first ?? 0
                if r > 0 { return [.gaussianBlur(radius: r * scale)] }
                return []
            }

            // Single <feDropShadow>
            if primitives.count == 1 && tags[0] == "fedropshadow" {
                let el = primitives[0]
                let dx = (Double(el.attributes["dx"] ?? "2") ?? 2) * scale
                let dy = (Double(el.attributes["dy"] ?? "2") ?? 2) * scale
                let nums = SVGUnits.parseNumberList(el.attributes["stdDeviation"] ?? "2")
                let blur = (nums.first ?? 2) * scale
                let color = resolveFloodColor(on: el, currentColor: currentColor)
                return [.dropShadow(offset: CGPoint(x: dx, y: dy), blur: blur, color: color)]
            }

            // Classic SVG drop-shadow idiom: feGaussianBlur + feOffset + optional feFlood/feComposite/feColorMatrix + feMerge
            let allowedDropShadowTags: Set<String> = [
                "fegaussianblur", "feoffset", "feflood", "fecomposite", "fecolormatrix", "femerge", "feblend",
            ]
            if tags.contains("fegaussianblur") && tags.contains("feoffset") && tags.allSatisfy({ allowedDropShadowTags.contains($0) }) {
                let blurEl = primitives.first { $0.localTag == "fegaussianblur" }
                let offEl = primitives.first { $0.localTag == "feoffset" }
                let floodEl = primitives.first { $0.localTag == "feflood" }
                let blur = (SVGUnits.parseNumberList(blurEl?.attributes["stdDeviation"] ?? "0").first ?? 0) * scale
                let dx = (Double(offEl?.attributes["dx"] ?? "0") ?? 0) * scale
                let dy = (Double(offEl?.attributes["dy"] ?? "0") ?? 0) * scale
                let color = floodEl.map { resolveFloodColor(on: $0, currentColor: currentColor) } ?? RGBAColor(white: 0, a: 0.5)
                return [.dropShadow(offset: CGPoint(x: dx, y: dy), blur: blur, color: color)]
            }

            recordUnsupportedFilter("#\(id)")
            return []
        }

        private func parseCSSDropShadow(_ body: String, scale: Double, currentColor: RGBAColor, fontSize: Double) -> Effect? {
            let units = SVGUnitContext(viewportWidth: 100, viewportHeight: 100, fontSize: fontSize)
            // Split tokens while keeping functional colors like `rgba(0, 0, 0, 0.5)` intact.
            var tokens: [String] = []
            var cur = ""
            var paren = 0
            for ch in body {
                if ch == "(" { paren += 1; cur.append(ch) }
                else if ch == ")" { paren = max(0, paren - 1); cur.append(ch) }
                else if ch.isWhitespace && paren == 0 {
                    if !cur.isEmpty { tokens.append(cur); cur = "" }
                } else {
                    cur.append(ch)
                }
            }
            if !cur.isEmpty { tokens.append(cur) }

            var lengths: [Double] = []
            var color: RGBAColor = currentColor
            for tok in tokens {
                if let len = SVGUnits.parseLength(tok, axis: .other, context: units) {
                    lengths.append(len)
                } else if let c = SVGColor.parseColor(tok, currentColor: currentColor) {
                    color = refreshIfInk(c)
                }
            }
            guard lengths.count >= 2 else { return nil }
            let dx = lengths[0] * scale
            let dy = lengths[1] * scale
            let blur = (lengths.count >= 3 ? lengths[2] : 0) * scale
            return .dropShadow(offset: CGPoint(x: dx, y: dy), blur: blur, color: color)
        }

        private func recordUnsupportedFilter(_ name: String) {
            if unsupportedFilterSet.insert(name).inserted {
                unsupportedFilterNames.append(name)
            }
        }

        // MARK: - Style resolution

        private static let presentationProperties: Set<String> = [
            "fill", "fill-opacity", "fill-rule", "stroke", "stroke-opacity", "stroke-width",
            "stroke-linecap", "stroke-linejoin", "stroke-miterlimit", "stroke-dasharray", "stroke-dashoffset",
            "opacity", "color", "display", "visibility", "mix-blend-mode", "clip-path", "clip-rule",
            "filter", "mask", "vector-effect", "stop-color", "stop-opacity",
            "font-family", "font-size", "font-weight", "font-style", "text-anchor",
            "letter-spacing", "text-decoration",
            "marker", "marker-start", "marker-mid", "marker-end",
        ]

        private func computeStyle(for el: SVGElement, parent: Style, units: SVGUnitContext) -> Style {
            var s = parent

            if let space = el.attributes["xml:space"]?.lowercased() {
                s.xmlSpacePreserve = (space == "preserve")
            }

            let hasInlineStyle = el.attributes["style"]?.isEmpty == false

            // Fast path when there are no CSS stylesheet rules and no inline `style="..."` attribute:
            // avoids allocating intermediate property dictionaries on 50k+ element SVGs.
            if dom.stylesheet.isEmpty && !hasInlineStyle {
                if let rawColor = el.attributes["color"], rawColor.lowercased() != "inherit",
                   let c = SVGColor.parseColor(rawColor, currentColor: parent.color) {
                    s.color = refreshIfInk(c)
                }
                if let rawSize = el.attributes["font-size"], rawSize.lowercased() != "inherit",
                   let sz = parseFontSize(rawSize, parentSize: parent.fontSize, units: units) {
                    s.fontSize = sz
                }
                let elemUnits = SVGUnitContext(viewportWidth: units.viewportWidth, viewportHeight: units.viewportHeight, fontSize: s.fontSize)

                if let rawMarker = el.attributes["marker"] {
                    applyProperty("marker", raw: rawMarker, to: &s, parent: parent, elemUnits: elemUnits)
                }

                for (key, raw) in el.attributes {
                    // Quick skip for geometric/id attributes that are never presentation properties.
                    switch key {
                    case "x", "y", "x1", "y1", "x2", "y2", "cx", "cy", "r", "rx", "ry", "width", "height",
                         "d", "points", "id", "class", "transform", "href", "xlink:href", "viewBox",
                         "data-name", "data-vecta-layer", "xml:space", "preserveAspectRatio",
                         "data-vecta-fill-ink", "data-vecta-stroke-ink", "data-vecta-stop-ink", "data-vecta-flood-ink",
                         "marker":
                        continue
                    default:
                        break
                    }
                    let prop = key.lowercased()
                    if prop == "color" || prop == "font-size" || prop == "marker" { continue }
                    applyProperty(prop, raw: raw, to: &s, parent: parent, elemUnits: elemUnits)
                }
                applyInkAttributes(from: el, to: &s)
                return s
            }

            var props: [String: String] = [:]
            var importantProps: Set<String> = []

            // 1. Presentation attributes (lowest author priority)
            for (key, value) in el.attributes {
                let lower = key.lowercased()
                if Self.presentationProperties.contains(lower) {
                    props[lower] = value
                }
            }

            // 2. Stylesheet `<style>` rules (sorted by specificity + source order)
            if !dom.stylesheet.isEmpty {
                for decl in dom.stylesheet.declarations(for: el) {
                    if decl.important || !importantProps.contains(decl.property) {
                        props[decl.property] = decl.value
                        if decl.important { importantProps.insert(decl.property) }
                    }
                }
            }

            // 3. Inline `style="..."` attribute (highest priority)
            if let inline = el.attributes["style"], !inline.isEmpty {
                for decl in SVGCSSParser.parseDeclarations(inline) {
                    if decl.important || !importantProps.contains(decl.property) {
                        props[decl.property] = decl.value
                        if decl.important { importantProps.insert(decl.property) }
                    }
                }
            }

            // Resolve `color` first so `currentColor` on fill/stroke/stop-color uses this element's color.
            if let rawColor = props["color"], rawColor.lowercased() != "inherit" {
                if let c = SVGColor.parseColor(rawColor, currentColor: parent.color) {
                    s.color = refreshIfInk(c)
                }
            }

            // Resolve `font-size` first so `em`/`ex` lengths on this element use the updated font size.
            if let rawSize = props["font-size"], rawSize.lowercased() != "inherit" {
                if let sz = parseFontSize(rawSize, parentSize: parent.fontSize, units: units) {
                    s.fontSize = sz
                }
            }
            let elemUnits = SVGUnitContext(viewportWidth: units.viewportWidth, viewportHeight: units.viewportHeight, fontSize: s.fontSize)

            // Apply `marker` shorthand before individual `marker-start`/`marker-mid`/`marker-end`.
            if let rawMarker = props["marker"] {
                applyProperty("marker", raw: rawMarker, to: &s, parent: parent, elemUnits: elemUnits)
            }

            for (prop, raw) in props {
                if prop == "color" || prop == "font-size" || prop == "marker" { continue }
                applyProperty(prop, raw: raw, to: &s, parent: parent, elemUnits: elemUnits)
            }

            applyInkAttributes(from: el, to: &s)
            return s
        }

        private func applyInkAttributes(from el: SVGElement, to s: inout Style) {
            if let rawFillInk = el.attributes["data-vecta-fill-ink"], let inks = SVGColor.parseInk(rawFillInk) {
                let alpha: Double = if case .color(let prev) = s.fill { prev.a } else { 1 }
                s.fill = .color(inkColor(inks, alpha: alpha))
            }
            if let rawStrokeInk = el.attributes["data-vecta-stroke-ink"], let inks = SVGColor.parseInk(rawStrokeInk) {
                let alpha: Double = if case .color(let prev) = s.stroke { prev.a } else { 1 }
                s.stroke = .color(inkColor(inks, alpha: alpha))
            }
            if let rawStopInk = el.attributes["data-vecta-stop-ink"], let inks = SVGColor.parseInk(rawStopInk) {
                s.stopColor = inkColor(inks, alpha: s.stopColor.a)
            }
        }

        private func applyProperty(_ prop: String, raw: String, to s: inout Style, parent: Style,
                                   elemUnits: SVGUnitContext) {
            let val = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = val.lowercased()
            if lower == "inherit" {
                switch prop {
                case "opacity": s.opacity = parent.opacity
                case "mix-blend-mode": s.blendMode = parent.blendMode
                case "display": s.displayNone = parent.displayNone
                default: break
                }
                return
            }

            switch prop {
            case "fill":
                if let p = SVGColor.parsePaint(val, currentColor: s.color) { s.fill = refreshPaintIfInk(p) }
            case "fill-opacity":
                if let v = SVGUnits.parseFractionOrNumber(val) { s.fillOpacity = clamp(v, 0, 1) }
            case "fill-rule":
                if lower == "evenodd" { s.fillRule = .evenOdd }
                else if lower == "nonzero" { s.fillRule = .nonZero }
            case "stroke":
                if let p = SVGColor.parsePaint(val, currentColor: s.color) { s.stroke = refreshPaintIfInk(p) }
            case "stroke-opacity":
                if let v = SVGUnits.parseFractionOrNumber(val) { s.strokeOpacity = clamp(v, 0, 1) }
            case "stroke-width":
                if let v = SVGUnits.parseLength(val, axis: .other, context: elemUnits) { s.strokeWidth = max(0, v) }
            case "stroke-linecap":
                switch lower {
                case "butt": s.strokeLineCap = .butt
                case "round": s.strokeLineCap = .round
                case "square": s.strokeLineCap = .square
                default: break
                }
            case "stroke-linejoin":
                switch lower {
                case "miter", "miter-clip", "arcs": s.strokeLineJoin = .miter
                case "round": s.strokeLineJoin = .round
                case "bevel": s.strokeLineJoin = .bevel
                default: break
                }
            case "stroke-miterlimit":
                if let v = Double(val), v.isFinite, v >= 1 { s.strokeMiterLimit = v }
            case "stroke-dasharray":
                if lower == "none" {
                    s.strokeDashArray = []
                } else {
                    let rawTokens = val.split(whereSeparator: { $0.isWhitespace || $0 == "," }).map(String.init)
                    var parsed: [Double] = []
                    var valid = true
                    for tok in rawTokens {
                        if let len = SVGUnits.parseLength(tok, axis: .other, context: elemUnits), len >= 0 {
                            parsed.append(len)
                        } else {
                            valid = false; break
                        }
                    }
                    if valid && !parsed.isEmpty {
                        if !parsed.count.isMultiple(of: 2) { parsed += parsed }
                        s.strokeDashArray = parsed
                    }
                }
            case "stroke-dashoffset":
                if let v = SVGUnits.parseLength(val, axis: .other, context: elemUnits) { s.strokeDashOffset = v }
            case "opacity":
                if let v = SVGUnits.parseFractionOrNumber(val) { s.opacity = clamp(v, 0, 1) }
            case "display":
                s.displayNone = (lower == "none")
            case "visibility":
                if lower == "hidden" || lower == "collapse" { s.visibility = false }
                else if lower == "visible" { s.visibility = true }
            case "mix-blend-mode":
                if let mode = SVGColor.parseBlendMode(lower) { s.blendMode = mode }
            case "clip-path":
                s.clipPathRef = lower == "none" ? nil : extractURLFragment(val)
            case "clip-rule":
                if lower == "evenodd" { s.clipRule = .evenOdd }
                else if lower == "nonzero" { s.clipRule = .nonZero }
            case "filter":
                s.filterValue = lower == "none" ? nil : val
            case "mask":
                s.maskRef = lower == "none" ? nil : val
            case "vector-effect":
                s.nonScalingStroke = lower.contains("non-scaling-stroke")
            case "stop-color":
                if let c = SVGColor.parseColor(val, currentColor: s.color) { s.stopColor = refreshIfInk(c) }
            case "stop-opacity":
                if let v = SVGUnits.parseFractionOrNumber(val) { s.stopOpacity = clamp(v, 0, 1) }
            case "font-family":
                s.fontFamily = val
            case "font-weight":
                s.fontWeight = val
            case "font-style":
                s.fontStyle = val
            case "text-anchor":
                switch lower {
                case "start": s.textAnchor = .left
                case "middle": s.textAnchor = .center
                case "end": s.textAnchor = .right
                default: break
                }
            case "letter-spacing":
                if lower == "normal" { s.letterSpacing = 0 }
                else if let v = SVGUnits.parseLength(val, axis: .x, context: elemUnits) { s.letterSpacing = v }
            case "text-decoration":
                s.textDecoration = val
            case "marker":
                let ref = lower == "none" ? nil : extractURLFragment(val)
                s.markerStart = ref
                s.markerMid = ref
                s.markerEnd = ref
            case "marker-start":
                s.markerStart = lower == "none" ? nil : extractURLFragment(val)
            case "marker-mid":
                s.markerMid = lower == "none" ? nil : extractURLFragment(val)
            case "marker-end":
                s.markerEnd = lower == "none" ? nil : extractURLFragment(val)
            default:
                break
            }
        }

        private func parseFontSize(_ raw: String, parentSize: Double, units: SVGUnitContext) -> Double? {
            switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "xx-small": return 9
            case "x-small": return 10
            case "small": return 13
            case "medium": return 16
            case "large": return 18
            case "x-large": return 24
            case "xx-large": return 32
            case "smaller": return parentSize / 1.2
            case "larger": return parentSize * 1.2
            default:
                if raw.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("%") {
                    if let f = SVGUnits.parseFractionOrNumber(raw) { return parentSize * f }
                }
                let ctx = SVGUnitContext(viewportWidth: units.viewportWidth, viewportHeight: units.viewportHeight, fontSize: parentSize)
                return SVGUnits.parseLength(raw, axis: .other, context: ctx)
            }
        }

        // MARK: - Helpers & warnings

        private func fragmentID(from href: String?) -> String? {
            guard let raw = href?.trimmingCharacters(in: .whitespacesAndNewlines), raw.hasPrefix("#") else { return nil }
            let id = String(raw.dropFirst())
            return id.isEmpty ? nil : id
        }

        private func extractURLFragment(_ raw: String) -> String? {
            let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard s.lowercased().hasPrefix("url("), let close = s.firstIndex(of: ")") else { return nil }
            var inner = String(s[s.index(s.startIndex, offsetBy: 4)..<close]).trimmingCharacters(in: .whitespacesAndNewlines)
            if (inner.hasPrefix("\"") && inner.hasSuffix("\"")) || (inner.hasPrefix("'") && inner.hasSuffix("'")) {
                inner = String(inner.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard inner.hasPrefix("#") else { return nil }
            let id = String(inner.dropFirst())
            return id.isEmpty ? nil : id
        }

        private func isPercentage(_ raw: String?) -> Bool {
            raw?.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("%") == true
        }

        private func percentageFactor(_ raw: String?) -> Double? {
            guard let raw else { return nil }
            let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard s.hasSuffix("%"), let v = Double(s.dropLast()), v > 0 else { return nil }
            return v * 0.01
        }

        private func hasAnyVisibleDescendant(_ nodes: [Node]) -> Bool {
            for node in nodes {
                if node.isVisible {
                    if case .group(let g) = node.content {
                        if hasAnyVisibleDescendant(g.children) { return true }
                    } else {
                        return true
                    }
                }
            }
            return false
        }

        private func countRenderableNodes(in layers: [Layer]) -> Int {
            var count = 0
            func visit(_ nodes: [Node]) {
                for node in nodes {
                    switch node.content {
                    case .group(let g): visit(g.children)
                    case .path, .text, .image: count += 1
                    }
                }
            }
            for layer in layers { visit(layer.children) }
            return count
        }

        private func buildWarnings() -> [String] {
            var out: [String] = []
            if nonUniformStrokeCount > 0 {
                let noun = nonUniformStrokeCount == 1 ? "object has" : "objects have"
                out.append("\(nonUniformStrokeCount) stroked \(noun) a non-uniform scale or shear transform; stroke width was approximated using the geometric mean scale.")
            }
            if !unsupportedFilterNames.isEmpty {
                let list = unsupportedFilterNames.prefix(5).joined(separator: ", ")
                let suffix = unsupportedFilterNames.count > 5 ? " (and \(unsupportedFilterNames.count - 5) more)" : ""
                out.append("Unsupported SVG filter effects (\(list)\(suffix)) were ignored.")
            }
            if maskCount > 0 {
                let noun = maskCount == 1 ? "object uses" : "objects use"
                out.append("\(maskCount) \(noun) SVG masks, which are not supported and were ignored.")
            }
            if patternCount > 0 {
                let noun = patternCount == 1 ? "object uses" : "objects use"
                out.append("\(patternCount) \(noun) SVG pattern paints, which are not supported.")
            }
            if foreignObjectCount > 0 {
                let noun = foreignObjectCount == 1 ? "<foreignObject> element was" : "<foreignObject> elements were"
                out.append("\(foreignObjectCount) \(noun) skipped because embedded HTML is not supported.")
            }
            if animationCount > 0 {
                out.append("SVG animations were ignored; static artwork was imported.")
            }
            if externalImageCount > 0 {
                let noun = externalImageCount == 1 ? "image" : "images"
                out.append("\(externalImageCount) linked or unreadable \(noun) could not be imported (only embedded data URI images are supported).")
            }
            if textPathFallbackCount > 0 {
                out.append("SVG <textPath> referenced a missing path and was imported as plain text.")
            }
            if focalGradientCount > 0 {
                out.append("Radial gradient focal-point offsets (fx/fy) were approximated using a concentric gradient centered at the focal point.")
            }
            if spreadMethodCount > 0 {
                out.append("Gradient spreadMethod 'reflect' or 'repeat' was converted to 'pad'.")
            }
            if cyclicUseCount > 0 {
                out.append("Cyclic or overly deep <use> references were stopped at depth \(SVGImporter.maxUseDepth).")
            }
            return out
        }
    }
}
