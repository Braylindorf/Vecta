// File flows end to end through DocumentActions with the real codecs: open every format, place, export every
// format with colour options, save and reopen. Everything happens in a temporary folder.
import AppKit
import ImageIO
import Testing
import VectaCore
import VectaIO
@testable import VectaUI

@MainActor @Suite struct SessionFileFlowTests {
    /// Two artboards, a blue rectangle on the first and an orange ellipse on the second.
    static func artwork() -> Document {
        var doc = Document(size: CGSize(width: 300, height: 200))
        doc.artboards.append(Artboard(name: "Back", frame: CGRect(x: 400, y: 0, width: 200, height: 200)))
        doc.layers[0].children = [
            Node.path(.rect(CGRect(x: 20, y: 20, width: 120, height: 80)), appearance: Appearance(fill: .solid(RGBAColor(hex: 0x2F63C7)))),
            Node.path(.ellipse(in: CGRect(x: 450, y: 50, width: 100, height: 100)), appearance: Appearance(fill: .solid(RGBAColor(hex: 0xF28C28)))),
        ]
        return doc
    }

    static let maskedSVG = ##"<svg xmlns="http://www.w3.org/2000/svg" width="120" height="80"><defs><mask id="m"><rect width="60" height="80" fill="#fff"/></mask></defs><rect width="120" height="80" fill="#2f63c7" mask="url(#m)"/><circle cx="90" cy="40" r="20" fill="#f28c28"/></svg>"##

    private func image(at url: URL) throws -> (CGImage, CFDictionary?) {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil), "\(url.lastPathComponent)")
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil), "\(url.lastPathComponent)")
        return (image, CGImageSourceCopyPropertiesAtIndex(source, 0, nil))
    }

    @Test func opensVectaSVGPDFIllustratorAndImageFiles() async throws {
        ShellTestSupport.isolateRecents()
        let dir = try ShellTestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let doc = Self.artwork()
        let pdf = try #require(DocumentIO.data(for: doc, format: .pdf, options: ExportOptions(scope: .artboards([0, 1]))).first)
        let files: [(String, Data)] = [
            ("Native.vecta", try #require(DocumentIO.data(for: doc, format: .vecta).first)),
            ("Masked.svg", Data(Self.maskedSVG.utf8)),
            ("Pages.pdf", pdf),
            ("Legacy.ai", pdf),
            ("Photo.png", try #require(SessionFileTests.pngData())),
        ]
        let app = AppModel()
        for (name, data) in files {
            let url = dir.appendingPathComponent(name)
            try data.write(to: url)
            let session = try #require(await DocumentActions.openNow(url, app: app, alerts: false), "\(name)")
            #expect(session.displayName == url.deletingPathExtension().lastPathComponent)
            #expect(!session.document.layers.flatMap(\.children).isEmpty, "\(name)")
            #expect(!session.isDirty, "\(name)")
            // Only Vecta documents keep their file; everything else saves as a new document.
            #expect((session.fileURL == url) == (name.hasSuffix(".vecta")), "\(name)")
            switch name {
            case "Native.vecta":
                #expect(session.document.layers[0].children.map(\.id) == doc.layers[0].children.map(\.id))
            case "Pages.pdf", "Legacy.ai":
                #expect(session.document.artboards.count == 2, "\(name): one artboard per page")
            case "Photo.png":
                #expect(session.document.layers.flatMap(\.children).first?.image != nil)
            default: break
            }
        }
        #expect(app.sessions.count == files.count)
        // The importer's warnings show once, then never again for that window.
        let svg = try #require(app.sessions.first { $0.displayName == "Masked" })
        let warnings = try #require(svg.shell.takeImportWarnings())
        #expect(warnings.1 == "Masked.svg")
        #expect(warnings.0.contains { $0.contains("mask") })
        #expect(svg.shell.takeImportWarnings() == nil)
        #expect(RecentDocuments.shared.urls.contains(dir.appendingPathComponent("Native.vecta")))
    }

    @Test func nativeInkPreviewsOpenAsTheCleanUndoBaseline() async throws {
        ShellTestSupport.isolateRecents()
        let dir = try ShellTestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("Stale.vecta")
        var doc = Self.artwork()
        doc.colorSettings.rgbProfile = ColorProfile(name: "Embedded P3", iccData: try ColorProfile.displayP3.resolved().data)
        let inks = InkComponents.cmyk(c: 0.0003, m: 0.3, y: 0.7, k: 0.9998)
        let stale = RGBAColor(inks: inks, preview: .white, a: 0.4)
        doc.swatches = [Swatch(name: "Ink", paint: .solid(stale))]
        try DocumentIO.write(doc, to: url, format: .vecta)
        let original = try Data(contentsOf: url)
        let expected = try doc.colorEngine().refreshed(stale)
        let app = AppModel()
        let session = try #require(await DocumentActions.openNow(url, app: app, alerts: false))
        #expect(expected != stale && expected.inks == inks && expected.a == stale.a)
        #expect(session.document.swatches[0].paint.solidColor == expected)
        #expect(!session.canUndo && !session.isDirty)
        session.perform("Remove Swatches") { document, _ in document.swatches.removeAll(); return true }
        session.undo()
        #expect(!session.canUndo && !session.isDirty)
        #expect(session.document.swatches[0].paint.solidColor == expected)
        app.close(session)
        #expect(try Data(contentsOf: url) == original)
    }

    @Test func aFileThatCannotBeReadOpensNothing() async throws {
        ShellTestSupport.isolateRecents()
        let dir = try ShellTestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("Broken.pdf")
        try Data("not a pdf".utf8).write(to: url)
        let app = AppModel()
        #expect(await DocumentActions.openNow(url, app: app, alerts: false) == nil)
        #expect(app.sessions.isEmpty)
    }

    @Test func placesImagesAndVectorFilesAsOneStepEach() async throws {
        let dir = try ShellTestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let svgURL = dir.appendingPathComponent("Mark.svg")
        try Data(Self.maskedSVG.utf8).write(to: svgURL)
        let pdfURL = dir.appendingPathComponent("Art.pdf")
        try DocumentIO.write(Self.artwork(), to: pdfURL, format: .pdf)
        let pngURL = dir.appendingPathComponent("Photo.png")
        try #require(SessionFileTests.pngData()).write(to: pngURL)
        let (doc, _, _) = ShellTestSupport.document()
        let session = ShellTestSupport.session(doc)
        let target = CGPoint(x: 200, y: 150)
        for url in [svgURL, pdfURL, pngURL] {
            let before = session.document.layers[0].children.count
            let ids = await session.placeNow(url, at: target, alerts: false)
            #expect(ids.count == 1, "\(url.lastPathComponent)")
            #expect(session.document.layers[0].children.count == before + 1)
            #expect(session.undoName == "Place")
            let node = try #require(session.document.node(ids[0]))
            #expect(abs(node.geometryBounds.midX - target.x) < 0.01, "\(url.lastPathComponent) \(node.geometryBounds)")
        }
        // A file Vecta can't read places nothing and says why.
        let bad = dir.appendingPathComponent("notes.txt")
        try Data("hello".utf8).write(to: bad)
        #expect(await session.placeNow(bad, at: target, alerts: false).isEmpty)
        #expect(session.message?.isEmpty == false)
    }

    @Test func exportsEveryFormatAndEachFileDecodes() async throws {
        let dir = try ShellTestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let session = ShellTestSupport.session(Self.artwork())
        for format in DocumentFormat.exportable {
            let url = dir.appendingPathComponent("One." + format.fileExtension)
            let result = await DocumentActions.exportNow(session, format: format, options: ExportOptions(scope: .artboards([0]), scale: 2),
                                                         to: url, alerts: false)
            let urls = try result.get()
            #expect(urls == [url], "\(format)")
            switch format {
            case .svg, .pdf:
                let doc = try DocumentIO.read(from: url).document
                #expect(!doc.layers.flatMap(\.children).isEmpty, "\(format)")
            default:
                let (image, _) = try image(at: url)
                #expect(image.width == 600 && image.height == 400, "\(format) \(image.width)×\(image.height)")
            }
        }
        // Several artboards: numbered files for one-image formats, pages for PDF.
        let pngs = try await DocumentActions.exportNow(session, format: .png, options: ExportOptions(scope: .artboards([0, 1])),
                                                       to: dir.appendingPathComponent("Both.png"), alerts: false).get()
        #expect(pngs.map(\.lastPathComponent) == ["Both-1.png", "Both-2.png"])
        #expect(try image(at: pngs[1]).0.width == 200)
        let pdfs = try await DocumentActions.exportNow(session, format: .pdf, options: ExportOptions(scope: .artboards([0, 1])),
                                                       to: dir.appendingPathComponent("Both.pdf"), alerts: false).get()
        #expect(pdfs.count == 1)
        #expect(CGPDFDocument(pdfs[0] as CFURL)?.numberOfPages == 2)
        #expect(session.message == "Exported “Both.pdf”")
    }

    @Test func numberedExportPreservesUnconfirmedDestinations() async throws {
        let dir = try ShellTestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let session = ShellTestSupport.session(Self.artwork())
        let base = dir.appendingPathComponent("Poster.png")
        let first = dir.appendingPathComponent("Poster-1.png")
        let second = dir.appendingPathComponent("Poster-2.png")
        let original = Data("Existing artwork".utf8)
        try original.write(to: second)
        let result = await DocumentActions.exportNow(session, format: .png, options: ExportOptions(scope: .artboards([0, 1])),
                                                      to: base, alerts: false)
        #expect(throws: IOError.self) { try result.get() }
        #expect(try Data(contentsOf: second) == original)
        #expect(!FileManager.default.fileExists(atPath: first.path))

        // The save panel can still authorize replacement of the exact name the user chose.
        let urls = try await DocumentActions.exportNow(session, format: .png, options: ExportOptions(),
                                                       to: second, alerts: false).get()
        #expect(urls == [second])
        #expect(try image(at: second).0.width == 300)
    }

    @Test func exportColourOptionsReachTheEncoderUnchanged() async throws {
        let dir = try ShellTestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let session = ShellTestSupport.session(Self.artwork())
        #expect(session.convertColorMode(to: .cmyk))
        var options = ExportOptions(scope: .artboards([0, 1]), scale: 3)
        options.colorConversion = .toCMYK
        options.embedProfiles = false
        options.includeOutputIntent = true
        options.bitsPerComponent = 16
        let seen = Captured<ExportOptions>()
        let urls = try await DocumentActions.exportNow(session, format: .tiff, options: options,
                                                       to: dir.appendingPathComponent("Press.tiff"), alerts: false) { doc, format, options in
            seen.set(options)
            #expect(format == .tiff && doc.colorSettings.mode == .cmyk)
            return try DocumentIO.data(for: doc, format: format, options: options)
        }.get()
        #expect(urls.map(\.lastPathComponent) == ["Press-1.tiff", "Press-2.tiff"])
        let passed = try #require(seen.value)
        #expect(passed.colorConversion == .toCMYK && !passed.embedProfiles && passed.includeOutputIntent)
        #expect(passed.bitsPerComponent == 16 && passed.scale == 3 && passed.scope == .artboards([0, 1]))
    }

    @Test func savedDocumentsReopenUnchanged() async throws {
        ShellTestSupport.isolateRecents()
        let dir = try ShellTestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let session = ShellTestSupport.session(Self.artwork())
        #expect(session.convertColorMode(to: .cmyk))
        let url = dir.appendingPathComponent("Poster.vecta")
        DocumentActions.write(session, to: url, completion: nil)
        await DocumentActions.waitForWrites()
        #expect(!session.isDirty)
        let app = AppModel()
        let reopened = try #require(await DocumentActions.openNow(url, app: app, alerts: false))
        #expect(reopened.fileURL == url && reopened.displayName == "Poster")
        let saved = session.committedDocument
        #expect(reopened.document.layers.map(\.id) == saved.layers.map(\.id))
        for (a, b) in zip(reopened.document.layers[0].children, saved.layers[0].children) {
            #expect(a.id == b.id && a.appearance == b.appearance && a.path == b.path)
        }
        #expect(reopened.document.artboards == session.committedDocument.artboards)
        #expect(reopened.colorMode == .cmyk)
    }
}

/// A value a @Sendable closure records for the test to read afterwards.
final class Captured<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value?
    var value: Value? { lock.lock(); defer { lock.unlock() }; return stored }
    func set(_ value: Value) { lock.lock(); stored = value; lock.unlock() }
}
