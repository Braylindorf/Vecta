// Edit ▸ Cut, Copy, Paste, Paste in Front / Back / Place.
//
// Copy writes Vecta's own fragment (full fidelity) eagerly and promises PDF, SVG and PNG lazily: other apps get
// those only when they ask, so copying a large selection costs one fragment encode. Paste prefers the fragment,
// then SVG, PDF and image data from other apps, then files copied in Finder, then plain text (a new text object).
import AppKit
import VectaCore
import VectaIO

nonisolated public enum PasteKind: Sendable, CaseIterable {
    case paste, inPlace, front, back
    public var actionName: String {
        switch self {
        case .paste: "Paste"
        case .inPlace: "Paste in Place"
        case .front: "Paste in Front"
        case .back: "Paste in Back"
        }
    }
}

extension NSPasteboard.PasteboardType {
    nonisolated static let vectaFragment = NSPasteboard.PasteboardType(DocumentFragment.pasteboardType)
    nonisolated static let svgImage = NSPasteboard.PasteboardType("public.svg-image")
    nonisolated static let jpeg = NSPasteboard.PasteboardType("public.jpeg")
}

extension NSPasteboard {
    /// The editor uses the Mac's clipboard except in the isolated app walkthrough.
    @MainActor public static var vectaClipboard: NSPasteboard {
        #if DEBUG
        if ProcessInfo.processInfo.environment["VECTA_SELFTEST"] != nil {
            return ShellSelfTest.clipboard
        }
        #endif
        return .general
    }

    fileprivate func replaceArtwork(_ item: NSPasteboardItem) -> Bool {
        clearContents()
        return writeObjects([item])
    }
}

public extension EditorSession {
    /// Copies the selected objects. Returns false when nothing is selected.
    @discardableResult
    func copySelection(to pasteboard: NSPasteboard = .vectaClipboard) -> Bool {
        copySelection(writing: pasteboard.replaceArtwork)
    }

    private func copySelection(writing write: (NSPasteboardItem) -> Bool) -> Bool {
        endPendingToolEdits()
        guard !selection.isEmpty else { showMessage("Select the artwork to copy."); return false }
        let fragment = DocumentFragment(copying: selection.nodes, from: document)
        guard !fragment.nodes.isEmpty else { return false }
        let data: Data
        do { data = try fragment.encoded() } catch {
            showMessage("The selection couldn't be copied.")
            return false
        }
        let item = NSPasteboardItem()
        let exports = ClipboardExports(document: document, nodes: Set(document.topLevel(selection.nodes)))
        guard item.setData(data, forType: .vectaFragment),
              item.setDataProvider(exports, forTypes: ClipboardExports.formats.map(\.type)),
              write(item) else {
            showMessage("The selection couldn't be copied.")
            return false
        }
        ClipboardExports.current = exports
        return true
    }

    /// Edit ▸ Cut: copies, then deletes as one history step named "Cut".
    @discardableResult
    func cutSelection(to pasteboard: NSPasteboard = .vectaClipboard) -> Bool {
        cutSelection(writing: pasteboard.replaceArtwork)
    }

    internal func cutSelection(writing write: (NSPasteboardItem) -> Bool) -> Bool {
        guard copySelection(writing: write) else { return false }
        return perform("Cut") { doc, sel in
            doc.removeNodes(sel.nodes)
            sel.clear()
            return true
        }
    }

    /// Edit ▸ Paste and its variants. Returns the IDs of the pasted top-level objects.
    @discardableResult
    func paste(_ kind: PasteKind, from pasteboard: NSPasteboard = .vectaClipboard) -> [NodeID] {
        endPendingToolEdits()
        switch Self.clipboardContent(in: pasteboard) {
        case .artwork(let artwork):
            let mode: PlacementMode = switch kind {
            case .paste: .centered(viewCenterInDocument)
            case .inPlace: .inPlace
            case .front: .front
            case .back: .back
            }
            return insert(artwork, mode: mode, actionName: kind.actionName)
        case .text(let string):
            insertText(string, centeredAt: viewCenterInDocument, actionName: kind.actionName)
            return selection.nodes
        case nil:
            showMessage("There's nothing on the clipboard Vecta can paste.")
            return []
        }
    }

    /// What a paste would insert from `pasteboard`, best representation first.
    static func clipboardContent(in pasteboard: NSPasteboard) -> ClipboardContent? {
        if let data = pasteboard.data(forType: .vectaFragment), let fragment = try? DocumentFragment(decoding: data) {
            return .artwork(ImportedArtwork(fragment: fragment))
        }
        let vector: [(NSPasteboard.PasteboardType, DocumentFormat)] = [(.svgImage, .svg), (.pdf, .pdf)]
        for (type, format) in vector {
            if let data = pasteboard.data(forType: type), let result = try? DocumentIO.read(data, format: format, name: "Pasted Artwork") {
                let artwork = ImportedArtwork(document: result.document, name: "Pasted Artwork", warnings: result.warnings)
                if !artwork.nodes.isEmpty { return .artwork(artwork) }
            }
        }
        for type in [NSPasteboard.PasteboardType.png, .tiff, .jpeg] {
            if let data = pasteboard.data(forType: type), let artwork = try? ImportedArtwork.image(data) { return .artwork(artwork) }
        }
        // Files copied in Finder: artwork and images Place accepts, all in one paste.
        let fileURLs = (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        let files = fileURLs.compactMap { try? ImportedArtwork.read(from: $0) }.filter { !$0.nodes.isEmpty }
        if !files.isEmpty {
            var assets: [AssetID: ImageAsset] = [:]
            for file in files { assets.merge(file.assets) { a, _ in a } }
            return .artwork(ImportedArtwork(nodes: files.flatMap(\.nodes), assets: assets, warnings: files.flatMap(\.warnings)))
        }
        if let string = pasteboard.string(forType: .string), !string.isEmpty { return .text(string) }
        return nil
    }
}

nonisolated public enum ClipboardContent: Sendable {
    case artwork(ImportedArtwork)
    case text(String)
}

/// Produces the PDF, SVG and PNG flavours of a copy when another app asks for them. Holds a value copy of
/// the document, so later edits don't change what was copied.
nonisolated final class ClipboardExports: NSObject, NSPasteboardItemDataProvider, @unchecked Sendable {
    nonisolated static let formats: [(type: NSPasteboard.PasteboardType, format: DocumentFormat)] = [
        (.pdf, .pdf), (.svgImage, .svg), (.png, .png),
    ]
    /// The provider behind the current clipboard item (kept alive until the next copy).
    @MainActor static var current: ClipboardExports?

    let document: Document
    let nodes: Set<NodeID>

    nonisolated init(document: Document, nodes: Set<NodeID>) {
        self.document = document
        self.nodes = nodes
    }

    nonisolated func data(for type: NSPasteboard.PasteboardType) -> Data? {
        guard let format = Self.formats.first(where: { $0.type == type })?.format else { return nil }
        // Raster copies at 2× so they stay sharp on Retina displays.
        let options = ExportOptions(scope: .selection(nodes), scale: format == .png ? 2 : 1)
        return try? DocumentIO.data(for: document, format: format, options: options).first
    }

    nonisolated func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        if let data = data(for: type) { item.setData(data, forType: type) }
    }
}
