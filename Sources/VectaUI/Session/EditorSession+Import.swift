// Bringing outside artwork into the document: pasted fragments, placed images, imported SVG and PDF artwork,
// dropped files and pasted text. Every import is one history step and selects what arrived.
import AppKit
import UniformTypeIdentifiers
import VectaCore
import VectaIO

/// Where imported artwork lands.
nonisolated public enum PlacementMode: Sendable, Equatable {
    /// Centred on a document point (Paste: the view centre; drops: the drop point).
    case centered(CGPoint)
    /// Same coordinates as it had, on top of the insertion layer (Paste in Place).
    case inPlace
    /// Same coordinates, directly in front of the frontmost selected object (Paste in Front).
    case front
    /// Same coordinates, directly behind the backmost selected object (Paste in Back).
    case back
}

/// Artwork read from outside the document, ready to insert: nodes and the image assets they use.
nonisolated public struct ImportedArtwork: Sendable {
    public var nodes: [Node]
    public var assets: [AssetID: ImageAsset]
    public var warnings: [String]
    // A Finder paste can combine files from several working spaces in one undo step.
    private var sources: [(range: Range<Int>, rgb: ColorProfile?)] = []
    public init(nodes: [Node], assets: [AssetID: ImageAsset] = [:], warnings: [String] = []) {
        self.nodes = nodes; self.assets = assets; self.warnings = warnings
    }

    /// The visible artwork of a whole document (an opened SVG or PDF), grouped when there is more than one
    /// top-level object so it moves as one piece.
    public init(document: Document, name: String, warnings: [String] = []) {
        let nodes = document.layers.filter(\.isVisible).flatMap { layer -> [Node] in
            guard layer.opacity != 1, !layer.children.isEmpty else { return layer.children }
            // Layer opacity is applied once to the composite, including where children overlap.
            var group = Node.group(layer.children, name: layer.name)
            group.opacity = layer.opacity
            return [group]
        }
        let grouped: [Node] = nodes.count > 1 ? [Node.group(nodes, name: name)] : nodes
        self.init(nodes: grouped, assets: document.assets, warnings: warnings)
        sources = [(grouped.indices, document.colorSettings.rgbProfile)]
    }

    public init(fragment: DocumentFragment) {
        self.init(nodes: fragment.nodes, assets: fragment.assets)
        sources = [(nodes.indices, fragment.rgbProfile)]
    }

    init(files: [ImportedArtwork]) {
        self.init(nodes: [])
        for file in files {
            let offset = nodes.count
            for (range, profile) in file.sources {
                sources.append(((offset + range.lowerBound)..<(offset + range.upperBound), profile))
            }
            nodes.append(contentsOf: file.nodes)
            assets.merge(file.assets) { a, _ in a }
            warnings.append(contentsOf: file.warnings)
        }
    }

    /// Interpret RGB values in their original space and refresh ink previews with the receiving press profile.
    fileprivate func preparedNodes(for destination: ColorSettings) throws -> [Node] {
        var result = nodes
        for (range, profile) in sources where !range.isEmpty {
            guard range.upperBound <= nodes.count else { throw IOError.unreadable("The artwork changed during import.") }
            var source = destination
            source.rgbProfile = profile ?? destination.rgbProfile
            var fragment = Document(artboards: [], layers: [Layer(name: "", children: Array(nodes[range]))],
                                    swatches: [], colorSettings: source)
            if source.rgbProfile != destination.rgbProfile {
                fragment = try fragment.convertedToRGBProfile(destination.rgbProfile)
            } else {
                // Retain copied previews if the receiving press profile is unavailable.
                try? fragment.refreshColorPreviews()
            }
            result.replaceSubrange(range, with: fragment.layers[0].children)
        }
        return result
    }

    /// Reads a file Place or a drop can bring in: an image is embedded, SVG/PDF/AI artwork is imported.
    /// Runs anywhere (no UI); throws `IOError` with a message for an alert.
    public static func read(from url: URL) throws -> ImportedArtwork {
        let name = url.deletingPathExtension().lastPathComponent
        let format = DocumentFormat(url: url)
        if let format, DocumentFormat.openable.contains(format) {
            let result = try DocumentIO.read(from: url)
            return ImportedArtwork(document: result.document, name: name, warnings: result.warnings)
        }
        guard format != nil || UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true else {
            throw IOError.unsupportedFormat(url.pathExtension.uppercased())
        }
        let data: Data
        do { data = try Data(contentsOf: url, options: .mappedIfSafe) } catch { throw IOError.unreadable(error.localizedDescription) }
        return try image(data, name: name)
    }

    /// An embedded image at its natural size, top-left at the origin (placement moves it).
    public static func image(_ data: Data, name: String = "") throws -> ImportedArtwork {
        var scratch = Document(artboards: [])
        var node = try DocumentIO.placeImage(data, at: .zero, in: &scratch)
        if !name.isEmpty { node.name = name }
        return ImportedArtwork(nodes: [node], assets: scratch.assets)
    }

    /// File types Place and drops accept.
    public static let acceptedTypes: [UTType] =
        (DocumentFormat.openable + DocumentFormat.placeable).map(\.contentType) + [.image]
}

public extension EditorSession {
    /// Inserts artwork as one history step named `actionName`. Nodes get fresh IDs; the inserted top-level
    /// objects become the selection. Returns their IDs (empty when nothing could be inserted).
    @discardableResult
    func insert(_ artwork: ImportedArtwork, mode: PlacementMode, actionName: String) -> [NodeID] {
        do {
            let nodes = try artwork.preparedNodes(for: document.colorSettings)
            return insert(artwork, prepared: nodes, mode: mode, actionName: actionName)
        } catch {
            showMessage("Couldn't convert the artwork’s colors. \(error.localizedDescription)")
            return []
        }
    }

    private func insert(_ artwork: ImportedArtwork, prepared: [Node], mode: PlacementMode,
                        actionName: String) -> [NodeID] {
        guard !prepared.isEmpty else { return [] }
        var nodes = prepared.map { $0.withNewIDs() }
        if case .centered(let point) = mode {
            let bounds = nodes.reduce(CGRect.null) { $0.unionIgnoringNull($1.geometryBounds) }
            if !bounds.isNull {
                let t = CGAffineTransform(translationX: point.x - bounds.midX, y: point.y - bounds.midY)
                nodes = nodes.map { $0.applying(t) }
            }
        }
        let ids = nodes.map(\.id)
        var failure: String?
        perform(actionName) { doc, sel in
            guard let point = insertionPoint(for: mode, in: doc, selection: sel) else {
                failure = "There is no unlocked, visible layer to place artwork on."
                return false
            }
            for (id, asset) in artwork.assets where doc.assets[id] == nil { doc.assets[id] = asset }
            guard doc.insert(nodes, at: point) else { failure = "The artwork couldn't be placed."; return false }
            sel.set(ids)
            return true
        }
        if let failure { showMessage(failure); return [] }
        return ids
    }

    /// Where `mode` puts new nodes in `doc`.
    private func insertionPoint(for mode: PlacementMode, in doc: Document, selection: Selection) -> InsertionPoint? {
        let selected = doc.topLevel(selection.nodes)
        switch mode {
        case .front:
            if let front = selected.last { return .above(front) }
        case .back:
            if let back = selected.first { return .below(back) }
            if isolatedGroup == nil, let layer = doc.insertionLayer(preferred: activeLayerID) { return .layer(layer, index: 0) }
        case .centered, .inPlace:
            break
        }
        if let group = isolatedGroup, let g = doc.node(group)?.group {
            return mode == .back ? .group(group, index: 0) : .group(group, index: g.children.count)
        }
        return doc.insertionLayer(preferred: activeLayerID).map { .topOfLayer($0) }
    }

    /// The document point at the centre of the view.
    var viewCenterInDocument: CGPoint { viewport.center }

    /// File ▸ Place and drops: reads files off the main thread, then inserts each centred on `point` (the view
    /// centre when nil) as its own history step. Errors are reported in one alert per file.
    func place(_ urls: [URL], at point: CGPoint? = nil) {
        let target = point ?? viewCenterInDocument
        for url in urls {
            Task { await placeNow(url, at: target) }
        }
    }

    /// Reads one file off the main thread and inserts it centred on `point` as one "Place" step. Returns the
    /// placed top-level objects (empty after showing why not); importer warnings show once, in an alert.
    @discardableResult
    func placeNow(_ url: URL, at point: CGPoint, alerts: Bool = true) async -> [NodeID] {
        let settings = document.colorSettings
        let result: Result<(ImportedArtwork, [Node]), any Error> = await Task.detached(priority: .userInitiated) {
            Result {
                let artwork = try ImportedArtwork.read(from: url)
                return (artwork, try artwork.preparedNodes(for: settings))
            }
        }.value
        switch result {
        case .success(let (artwork, prepared)):
            // If the user changed profiles while reading, convert again from the original values.
            let ids = settings == document.colorSettings
                ? insert(artwork, prepared: prepared, mode: .centered(point), actionName: "Place")
                : insert(artwork, mode: .centered(point), actionName: "Place")
            if !ids.isEmpty {
                showMessage("Placed “\(url.lastPathComponent)”")
                if alerts, !artwork.warnings.isEmpty {
                    ShellAlerts.showWarnings(artwork.warnings, for: url.lastPathComponent, in: shell.canvas?.window)
                }
            }
            return ids
        case .failure(let error):
            if alerts { ShellAlerts.show(error, title: "Couldn't place “\(url.lastPathComponent)”", in: shell.canvas?.window) }
            else { showMessage((error as? IOError)?.description ?? error.localizedDescription) }
            return []
        }
    }

    /// A point-type text object holding `string`, with its first baseline centred near `center`.
    func insertText(_ string: String, centeredAt center: CGPoint, actionName: String = "Paste") {
        let content = TextContent(string, style: currentCharacterStyle, at: .zero)
        var node = Node(content: .text(content), appearance: Appearance(fill: .solid(.black)))
        let bounds = node.geometryBounds
        if !bounds.isNull {
            node.apply(CGAffineTransform(translationX: center.x - bounds.midX, y: center.y - bounds.midY))
        }
        insert(ImportedArtwork(nodes: [node]), mode: .inPlace, actionName: actionName)
    }
}
