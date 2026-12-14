import CoreGraphics
import Foundation
import VectaCore

final class PDFImporter {
    static func read(_ pdf: CGPDFDocument, name: String) throws -> ImportResult {
        guard let table = makeOperatorTable() else { throw IOError.unreadable("The PDF reader could not be initialized.") }
        defer { CGPDFOperatorTableRelease(table) }
        let importer = PDFImporter(table: table)
        if let catalog = pdf.catalog, let intents = PDFObject.array(PDFObject.object(catalog, "OutputIntents")) {
            for index in 0..<min(CGPDFArrayGetCount(intents), 256) {
                guard let intent = PDFObject.dictionary(PDFObject.item(intents, index)),
                      let stream = PDFObject.stream(PDFObject.object(intent, "DestOutputProfile")),
                      let profile = PDFColorSpace.cmykProfile(in: stream) else { continue }
                importer.pressProfile = profile
                break
            }
        }
        var boards: [Artboard] = []
        var layers: [Layer] = []
        var x: CGFloat = 0
        guard pdf.numberOfPages <= 10_000 else { throw IOError.unreadable("The PDF has too many pages to open.") }
        if let catalog = pdf.catalog, PDFObject.object(catalog, "OCProperties") != nil {
            importer.warn("PDF layer visibility was ignored.")
        }
        for index in 1...pdf.numberOfPages {
            guard let page = pdf.page(at: index) else {
                importer.warn("Page \(index) could not be read.")
                continue
            }
            let box = page.getBoxRect(.cropBox)
            guard !box.isEmpty, box.minX.isFinite, box.minY.isFinite, box.width.isFinite, box.height.isFinite,
                  box.width <= 1e8, box.height <= 1e8 else {
                importer.warn("Page \(index) has an invalid page box and was skipped.")
                continue
            }
            let unit = page.dictionary.flatMap { PDFObject.number(PDFObject.object($0, "UserUnit")) } ?? 1
            guard unit > 0, unit <= 75_000 else {
                importer.warn("Page \(index) has an invalid scale and was skipped.")
                continue
            }
            let rotated = abs(page.rotationAngle % 180) == 90
            let size = CGSize(width: (rotated ? box.height : box.width) * unit,
                              height: (rotated ? box.width : box.height) * unit)
            let frame = CGRect(origin: CGPoint(x: x, y: 0), size: size)
            let toPage = page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size),
                                                  rotate: 0, preserveAspectRatio: true)
            let flip = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: x, ty: size.height)
            let title = pdf.numberOfPages == 1 ? name : "\(name) — Page \(index)"
            if let dictionary = page.dictionary, PDFObject.object(dictionary, "Annots") != nil {
                importer.warn("PDF annotations and interactive fields were skipped.")
            }
            let stream = CGPDFContentStreamCreateWithPage(page)
            let parser = PDFStreamParser(importer: importer, stream: stream,
                                         state: PDFGraphicsState(transform: toPage.concatenating(flip)),
                                         bounds: frame, depth: 0)
            defer { CGPDFContentStreamRelease(stream) }
            var nodes = parser.scan()
            if nodes.contains(where: { node in
                let painted = PDFCleanup.paintedBounds(node)
                return !painted.isNull && !frame.contains(painted)
            }) {
                nodes = [Node.group(nodes + [Node.path(.rect(frame), appearance: Appearance())], isClipGroup: true)]
            }
            layers.append(Layer(name: title, children: nodes))
            boards.append(Artboard(name: title, frame: frame))
            x += size.width + 40
        }
        guard !boards.isEmpty else { throw IOError.unreadable("No valid PDF pages could be read.") }
        var document = Document(artboards: boards, layers: layers, assets: importer.assets)
        let usage = PDFColorUsage(document, images: importer.imageModels)
        if usage.process > usage.rgb { document.colorSettings.mode = .cmyk }
        if let profile = importer.pressProfile {
            document.colorSettings.cmykProfile = profile
        } else if usage.hasInks {
            importer.warn("The PDF did not specify a usable CMYK profile. Generic CMYK was assumed for its inks.")
        }
        if usage.hasInks { document = try document.refreshingColorPreviews() }
        return ImportResult(document: document, warnings: importer.warnings)
    }

    let table: CGPDFOperatorTableRef
    var assets: [AssetID: ImageAsset] = [:]
    var imageModels: [AssetID: ImageColorModel] = [:]
    var imageCache: [CGPDFStreamRef: AssetID] = [:]
    var fonts: [CGPDFDictionaryRef: PDFFont] = [:]
    var activeForms: Set<CGPDFStreamRef> = []
    private var colorSpaces: [CGPDFObjectRef: PDFColorSpace] = [:]
    var pressProfile: ColorProfile?
    var remainingOperators = 2_000_000
    var remainingNodes = 200_000
    var remainingImageBytes = 512 * 1024 * 1024
    private(set) var warnings: [String] = []
    private var warningSet: Set<String> = []

    private init(table: CGPDFOperatorTableRef) { self.table = table }

    func colorSpace(_ object: CGPDFObjectRef?) -> PDFColorSpace? {
        guard let object else { return nil }
        if let cached = colorSpaces[object] { return cached }
        guard let profile = PDFColorSpace(object) else { return nil }
        colorSpaces[object] = profile
        return profile
    }

    func useProfile(_ profile: ColorProfile?) {
        guard let profile else { return }
        guard let pressProfile else { self.pressProfile = profile; return }
        if profile != pressProfile, (try? profile.resolved()) != (try? pressProfile.resolved()) {
            warn("The PDF uses several CMYK profiles. Ink values were kept and previewed using “\(pressProfile.name)”.")
        }
    }

    func warn(_ message: String) {
        if warningSet.count >= 256 {
            if warnings.count == 256 { warnings.append("Additional PDF import warnings were omitted.") }
        } else if warningSet.insert(message).inserted {
            warnings.append(message)
        }
    }
}

struct PDFGraphicsState {
    var transform: CGAffineTransform
    var fill = PDFInk()
    var stroke = PDFInk()
    var blendMode = BlendMode.normal
    var width: CGFloat = 1
    var cap = LineCap.butt
    var join = LineJoin.miter
    var miter: CGFloat = 10
    var dashes: [CGFloat] = []
    var phase: CGFloat = 0
    var text = PDFTextStyle()
}

struct PDFInk {
    var space: PDFColorSpace? = .gray
    var paint: Paint = .solid(RGBAColor(inks: .gray(k: 1), preview: .black))
    var opacity: CGFloat = 1
    var pattern = false
}

/// A clipping scope shares its path across consecutive PDF painting operators.
final class PDFClipScope {
    enum Entry { case node(Node), clip(PDFClipScope) }
    var entries: [Entry] = []
    let shape: Node?
    let depth: Int
    let bounds: CGRect

    init(bounds: CGRect, shape: Node? = nil, depth: Int = 0) {
        self.shape = shape
        self.depth = depth
        self.bounds = bounds
    }

    func nodes() -> [Node] {
        var children = [Node]()
        children.reserveCapacity(entries.count)
        for entry in entries {
            switch entry {
            case .node(let node): children.append(node)
            case .clip(let clip): children.append(contentsOf: PDFCleanup.clip(clip.nodes(), to: clip.shape))
            }
        }
        return PDFCleanup.joinText(children)
    }
}

final class PDFStreamParser {
    let importer: PDFImporter
    let stream: CGPDFContentStreamRef
    let depth: Int
    let root: PDFClipScope
    let initialTransform: CGAffineTransform
    var scope: PDFClipScope
    var state: PDFGraphicsState
    var saved: [(PDFGraphicsState, PDFClipScope)] = []
    var path = CGMutablePath()
    var pathHasPoint = false
    var pendingClip: FillRule?
    var textMatrix = CGAffineTransform.identity
    var lineMatrix = CGAffineTransform.identity
    var textClip = CGMutablePath()
    var usesTextClip = false

    init(importer: PDFImporter, stream: CGPDFContentStreamRef, state: PDFGraphicsState, bounds: CGRect, depth: Int) {
        self.importer = importer
        self.stream = stream
        self.state = state
        initialTransform = state.transform
        self.depth = depth
        root = PDFClipScope(bounds: bounds)
        scope = root
    }

    func scan() -> [Node] {
        let scanner = CGPDFScannerCreate(stream, importer.table, Unmanaged.passUnretained(self).toOpaque())
        defer { CGPDFScannerRelease(scanner) }
        if !CGPDFScannerScan(scanner) { importer.warn("Part of a damaged PDF content stream was skipped.") }
        return root.nodes()
    }

    func resource(_ category: String, _ name: String) -> CGPDFObjectRef? {
        CGPDFContentStreamGetResource(stream, category, name)
    }

    func append(_ node: Node) {
        guard importer.remainingNodes > 0 else {
            importer.warn("The PDF has too many objects. Some artwork was skipped.")
            return
        }
        importer.remainingNodes -= 1
        scope.entries.append(.node(node))
    }

    func clip(_ path: CGPath, rule: FillRule) {
        guard scope.depth < 96 else {
            importer.warn("Some deeply nested PDF clipping paths were ignored.")
            return
        }
        // The page bounds (or an enclosing clip) already limit this scope.
        var rect = CGRect.zero
        if path.isRect(&rect), rect.contains(scope.bounds) { return }
        let shape = Node.path(VectorPath(cgPath: path), appearance: Appearance(), name: "Clipping Path", fillRule: rule)
        let child = PDFClipScope(bounds: scope.bounds.intersection(path.boundingBoxOfPath), shape: shape, depth: scope.depth + 1)
        scope.entries.append(.clip(child))
        scope = child
    }

    func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y).applying(state.transform) }

    func rectangle(_ values: [CGFloat]) -> CGPath {
        let (x, y, w, h) = (values[0], values[1], values[2], values[3])
        let result = CGMutablePath()
        result.move(to: point(x, y))
        result.addLine(to: point(x + w, y))
        result.addLine(to: point(x + w, y + h))
        result.addLine(to: point(x, y + h))
        result.closeSubpath()
        return result
    }

    func finishPath(fill: Bool, stroke: Bool, rule: FillRule = .nonZero, close: Bool = false) {
        if close, pathHasPoint { path.closeSubpath() }
        if pathHasPoint, !scope.bounds.isNull, fill || stroke {
            let appearance = Appearance(fills: fill ? [Fill(state.fill.paint, opacity: state.fill.opacity)] : [])
            var node = Node.path(VectorPath(cgPath: path), appearance: appearance, fillRule: rule)
            node.blendMode = state.blendMode
            if stroke {
                let sx = hypot(state.transform.a, state.transform.b)
                let sy = hypot(state.transform.c, state.transform.d)
                let dot = state.transform.a * state.transform.c + state.transform.b * state.transform.d
                if state.width == 0 { importer.warn("Zero-width PDF lines were imported as thin fixed-width strokes.") }
                if (abs(sx - sy) > 1e-6 * max(sx, sy) || abs(dot) > 1e-6 * sx * sy),
                   state.width > 0, abs(state.transform.a * state.transform.d - state.transform.b * state.transform.c) > 1e-12 {
                    if fill { append(node) }
                    strokeAsPath()
                } else {
                    node.appearance.strokes = [Stroke(state.stroke.paint, width: state.width == 0 ? 0.25 : state.width * sx,
                                                       cap: state.cap, join: state.join, miterLimit: state.miter,
                                                       dashes: state.dashes.map { $0 * sx }, dashPhase: state.phase * sx,
                                                       opacity: state.stroke.opacity)]
                    append(node)
                }
            } else { append(node) }
        }
        if let pendingClip, pathHasPoint { clip(path, rule: pendingClip) }
        self.pendingClip = nil
        path = CGMutablePath()
        pathHasPoint = false
    }

    private func strokeAsPath() {
        var inverse = state.transform.inverted()
        guard var local = path.copy(using: &inverse) else { return }
        if !state.dashes.isEmpty { local = local.copy(dashingWithPhase: state.phase, lengths: state.dashes) }
        let cap: CGLineCap = state.cap == .round ? .round : (state.cap == .square ? .square : .butt)
        let join: CGLineJoin = state.join == .round ? .round : (state.join == .bevel ? .bevel : .miter)
        let outline = local.copy(strokingWithWidth: state.width, lineCap: cap, lineJoin: join, miterLimit: state.miter,
                                 transform: state.transform)
        var node = Node.path(VectorPath(cgPath: outline),
                             appearance: Appearance(fills: [Fill(state.stroke.paint, opacity: state.stroke.opacity)]))
        node.blendMode = state.blendMode
        append(node)
        importer.warn("Some PDF strokes under a nonuniform transform were converted to editable outlines.")
    }

    func applyState(_ name: String) {
        guard let dictionary = PDFObject.dictionary(resource("ExtGState", name)) else {
            importer.warn("A PDF graphics state could not be read.")
            return
        }
        func number(_ key: String) -> CGFloat? { PDFObject.number(PDFObject.object(dictionary, key)) }
        if let a = number("ca") { state.fill.opacity = min(max(a, 0), 1) }
        if let a = number("CA") { state.stroke.opacity = min(max(a, 0), 1) }
        if let w = number("LW"), w >= 0 { state.width = w }
        if let j = number("LC") { setCap(j) }
        if let j = number("LJ") { setJoin(j) }
        if let m = number("ML"), m >= 1 { state.miter = m }
        if let dash = PDFObject.array(PDFObject.object(dictionary, "D")),
           let lengths = PDFObject.numbers(PDFObject.item(dash, 0)), let phase = PDFObject.number(PDFObject.item(dash, 1)) {
            setDash(lengths, phase: phase)
        }
        if let mode = PDFObject.object(dictionary, "BM") {
            let name = PDFObject.name(mode) ?? PDFObject.array(mode).flatMap { PDFObject.name(PDFObject.item($0, 0)) }
            if let name, let first = name.first,
               let blend = BlendMode(rawValue: first.lowercased() + name.dropFirst()) {
                state.blendMode = blend
            } else if name == "Compatible" {
                state.blendMode = .normal
            } else { importer.warn("An unsupported PDF blend mode was ignored.") }
        }
        if let mask = PDFObject.object(dictionary, "SMask"), PDFObject.name(mask) != "None" {
            importer.warn("A PDF transparency soft mask was ignored.")
        }
        if ["TR", "TR2", "HT", "OP", "op", "OPM"].contains(where: { PDFObject.object(dictionary, $0) != nil }) {
            importer.warn("PDF print-specific graphics settings were ignored.")
        }
    }

    func setCap(_ number: CGFloat) { state.cap = number == 1 ? .round : (number == 2 ? .square : .butt) }
    func setJoin(_ number: CGFloat) { state.join = number == 1 ? .round : (number == 2 ? .bevel : .miter) }
    func setDash(_ lengths: [CGFloat], phase: CGFloat) {
        state.dashes = lengths.allSatisfy { $0 >= 0 } && lengths.contains { $0 > 0 } ? lengths : []
        state.phase = phase
    }

    func deviceSpace(_ name: String) -> PDFColorSpace? {
        guard let device = PDFColorSpace(name: name) else { return nil }
        let defaultName = switch device.space.model {
        case .cmyk: "DefaultCMYK"
        case .rgb: "DefaultRGB"
        default: "DefaultGray"
        }
        return importer.colorSpace(resource("ColorSpace", defaultName)) ?? device
    }

    func setColorSpace(_ named: String, stroke: Bool) {
        var ink = stroke ? state.stroke : state.fill
        let object = resource("ColorSpace", named)
        let space = deviceSpace(named) ?? importer.colorSpace(object)
        let pattern = named == "Pattern" || PDFObject.array(object).map { PDFObject.name(PDFObject.item($0, 0)) == "Pattern" } == true
        importer.useProfile(space?.profile)
        ink.space = space
        ink.pattern = pattern
        ink.paint = .solid(space?.initialColor ?? .black)
        if space == nil, !pattern { importer.warn("The PDF color space “\(named)” was replaced with black.") }
        if stroke { state.stroke = ink } else { state.fill = ink }
    }

    func setColor(_ components: [CGFloat], space: PDFColorSpace? = nil, stroke: Bool) {
        var ink = stroke ? state.stroke : state.fill
        if let space {
            ink.space = space
            ink.pattern = false
        }
        if let colorSpace = ink.space, let color = colorSpace.color(components) {
            importer.useProfile(colorSpace.profile)
            if let tint = components.first, colorSpace.approximatesSpotTint(tint) {
                importer.warn("A PDF spot tint used a nonlinear alternate recipe. Its name, tint and full-strength recipe were kept.")
            }
            ink.paint = .solid(color)
        } else {
            importer.warn("Some PDF paint colors could not be converted.")
        }
        if stroke { state.stroke = ink } else { state.fill = ink }
    }

    func drawXObject(_ name: String) {
        guard let object = PDFObject.stream(resource("XObject", name)), let dictionary = CGPDFStreamGetDictionary(object) else {
            importer.warn("A PDF object could not be read.")
            return
        }
        switch PDFObject.name(PDFObject.object(dictionary, "Subtype")) {
        case "Form": drawForm(object, dictionary: dictionary, name: name)
        case "Image": drawImage(object, dictionary: dictionary)
        default: importer.warn("An unsupported PDF external object was skipped.")
        }
    }

    private func drawForm(_ form: CGPDFStreamRef, dictionary: CGPDFDictionaryRef, name: String) {
        guard depth < 32, importer.activeForms.insert(form).inserted else {
            importer.warn("A recursive or deeply nested PDF form was skipped.")
            return
        }
        defer { importer.activeForms.remove(form) }
        var local = state
        if let matrix = PDFObject.numbers(PDFObject.object(dictionary, "Matrix")), matrix.count == 6 {
            let transform = PDFObject.transform(matrix).concatenating(state.transform)
            guard [transform.a, transform.b, transform.c, transform.d, transform.tx, transform.ty]
                .allSatisfy({ $0.isFinite && abs($0) <= 1e15 }) else {
                importer.warn("A PDF form had an invalid transform and was skipped.")
                return
            }
            local.transform = transform
        }
        let group = PDFObject.dictionary(PDFObject.object(dictionary, "Group"))
        let transparent = group.flatMap { PDFObject.name(PDFObject.object($0, "S")) } == "Transparency"
        if transparent {
            local.fill.opacity = 1
            local.stroke.opacity = 1
            local.blendMode = .normal
            if let group, PDFObject.bool(PDFObject.object(group, "K")) == true {
                importer.warn("PDF knockout groups were imported with regular blending.")
            }
        }
        // An empty resource dictionary lets the content stream inherit from its parent. CoreGraphics
        // promises a nonnullable resources argument, so supply a dictionary from an ancestor when absent.
        let resources = PDFObject.dictionary(PDFObject.object(dictionary, "Resources"))
            ?? PDFObject.dictionary(PDFObject.object(dictionary, "Group")) ?? dictionary
        let childStream = CGPDFContentStreamCreateWithStream(form, resources, stream)
        defer { CGPDFContentStreamRelease(childStream) }
        let child = PDFStreamParser(importer: importer, stream: childStream, state: local, bounds: scope.bounds, depth: depth + 1)
        if let box = PDFObject.numbers(PDFObject.object(dictionary, "BBox")), box.count == 4 {
            let rect = child.rectangle([box[0], box[1], box[2] - box[0], box[3] - box[1]])
            child.clip(rect, rule: .nonZero)
        }
        let nodes = child.scan()
        guard !nodes.isEmpty else { return }
        if transparent {
            var node = Node.group(nodes, name: name)
            node.opacity = state.fill.opacity
            node.blendMode = state.blendMode
            append(PDFCleanup.singleChildGroup(node) ?? node)
        } else {
            // The child parser already counted these nodes against the import limit.
            scope.entries.append(contentsOf: nodes.map(PDFClipScope.Entry.node))
        }
    }
}
