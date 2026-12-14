// Part three of the walkthrough: open SVG and PDF files it generates, export PDF, SVG, PNG and TIFF and decode
// them, save, close, reopen and compare. Also writes a contact sheet of every canvas cursor.
#if DEBUG
import AppKit
import ImageIO
import VectaCore
import VectaIO
import VectaTools

extension ShellSelfTest {
    /// The public sample exercises SVG import in both window appearances.
    func sampleArtwork() async {
        guard let path = ProcessInfo.processInfo.environment["VECTA_SAMPLE"] else { return }
        guard let session = await DocumentActions.openNow(URL(fileURLWithPath: path), alerts: false) else {
            check("opens the sample illustration", false)
            return
        }
        let ready = await waitFor(5) { SessionWindows.shared.window(for: session) != nil }
        check("sample opens as editable artwork", ready && session.document.layers.contains { !$0.children.isEmpty })
        guard let window = SessionWindows.shared.window(for: session) else { return }
        await wait(0.8)
        session.fitArtboardInWindow()
        for (name, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
            NSApp.appearance = NSAppearance(named: appearance)
            await wait(0.8)
            await snap("workspace-" + name, window)
        }
        window.performClose(nil)
    }

    func files() async {
        write("INFO — files pass")
        guard let session = Self.handsOnSession, let w = SessionWindows.shared.window(for: session) else {
            check("the hands-on document is open for the files pass", false)
            return
        }
        let folder = dir.appendingPathComponent("files", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        // Open an SVG and a PDF made here.
        let svgURL = folder.appendingPathComponent("Fixture.svg")
        let svg = ##"""
        <svg xmlns="http://www.w3.org/2000/svg" width="400" height="300" viewBox="0 0 400 300">
          <rect x="20" y="20" width="160" height="120" rx="16" fill="#2f63c7" stroke="#111" stroke-width="4"/>
          <circle cx="280" cy="90" r="70" fill="#f28c28"/>
          <path d="M40 260 C 120 160, 280 360, 360 220" fill="none" stroke="#e5484d" stroke-width="8"/>
          <text x="40" y="200" font-family="Helvetica" font-size="36" fill="#111">SVG</text>
        </svg>
        """##
        try? Data(svg.utf8).write(to: svgURL)
        let pdfURL = folder.appendingPathComponent("Fixture.pdf")
        var pdfSource = Document(size: CGSize(width: 400, height: 300))
        pdfSource.artboards.append(Artboard(name: "Two", frame: CGRect(x: 440, y: 0, width: 300, height: 300)))
        pdfSource.layers[0].children = [
            Node.path(.roundedRect(CGRect(x: 30, y: 30, width: 200, height: 140), radii: [20, 20, 20, 20]),
                      appearance: Appearance(fill: .solid(RGBAColor(hex: 0x1F7A4A)), stroke: Stroke(.solid(.black), width: 3))),
            Node.path(.star(center: CGPoint(x: 590, y: 150), outerRadius: 110, innerRadius: 50, points: 6),
                      appearance: Appearance(fill: .solid(RGBAColor(hex: 0xC8302C)))),
        ]
        do { try DocumentIO.write(pdfSource, to: pdfURL, format: .pdf, options: ExportOptions(scope: .artboards([0, 1]))) }
        catch { write("INFO PDF fixture failed: \(error)") }

        for (url, expected) in [(svgURL, 4), (pdfURL, 2)] {
            guard let opened = await DocumentActions.openNow(url, app: app, alerts: false) else {
                check("opens \(url.lastPathComponent)", false)
                continue
            }
            await wait(1.2)
            let count = opened.document.layers.reduce(0) { $0 + Self.leafCount($1.children) }
            check("opens \(url.lastPathComponent) with its artwork", count >= expected, "\(count) objects")
            if let ow = SessionWindows.shared.window(for: opened) {
                ow.orderFrontRegardless()
                if let warnings = opened.shell.pendingImportWarnings.first { write("INFO \(url.lastPathComponent) warns: \(warnings)") }
                await snap("open-" + url.pathExtension, ow)
                ow.performClose(nil)
                await wait(0.8)
                check("closing an unedited import asks nothing", ow.attachedSheet == nil && !app.sessions.contains { $0 === opened })
            }
        }
        app.activeSession = session
        w.orderFrontRegardless()

        // Export the hands-on document and decode every file.
        let exports: [(DocumentFormat, ExportOptions)] = [
            (.pdf, ExportOptions(scope: .artboards([0, 1]))),
            (.svg, ExportOptions(scope: .artboards([0]))),
            (.png, ExportOptions(scope: .artboards([0]), scale: 2)),
            (.tiff, ExportOptions(scope: .artboards([0]))),
        ]
        for (format, options) in exports {
            let url = folder.appendingPathComponent("Hands-On." + format.fileExtension)
            switch await DocumentActions.exportNow(session, format: format, options: options, to: url, alerts: false) {
            case .success(let urls):
                check("exports \(format.title)", urls == [url] && FileManager.default.fileExists(atPath: url.path), "\(urls)")
                check("the \(format.title) export decodes", Self.decodes(url, format: format, pages: 2), url.lastPathComponent)
            case .failure(let error):
                check("exports \(format.title)", false, "\(error)")
            }
        }

        // Save, close, reopen, compare.
        let saveURL = folder.appendingPathComponent("Hands-On.vecta")
        DocumentActions.write(session, to: saveURL, completion: nil)
        await DocumentActions.waitForWrites()
        await wait(0.3)
        check("Save writes the document", !session.isDirty && FileManager.default.fileExists(atPath: saveURL.path))
        let saved = session.committedDocument
        w.performClose(nil)
        await wait(1.0)
        check("a saved document closes without asking", !app.sessions.contains { $0 === session })
        Self.handsOnSession = nil
        guard let reopened = await DocumentActions.openNow(saveURL, app: app, alerts: false) else {
            check("reopens the saved document", false)
            return
        }
        await wait(1.2)
        check("the reopened document matches what was saved", Self.sameArtwork(reopened.document, saved)
              && reopened.fileURL == saveURL && reopened.document.colorSettings == saved.colorSettings)
        let fitted = await waitFor(3) {
            guard let window = SessionWindows.shared.window(for: reopened),
                  let canvas = self.findCanvas(window.contentView), canvas.framesDrawn > 0 else { return false }
            return reopened.viewport.visibleRect(viewSize: canvas.bounds.size).contains(saved.artboardBounds)
        }
        check("the reopened canvas fits both artboards", fitted, "\(reopened.viewport), \(reopened.viewSize)")
        if let rw = SessionWindows.shared.window(for: reopened) {
            rw.orderFrontRegardless()
            await snap("reopened", rw)
            rw.performClose(nil)
            await wait(0.8)
        }
    }

    static func leafCount(_ nodes: [Node]) -> Int {
        nodes.reduce(0) { $0 + ($1.group.map { leafCount($0.children) } ?? 1) }
    }

    /// Whether an exported file reads back: vector formats as documents (PDF with `pages` pages), images as pixels.
    static func decodes(_ url: URL, format: DocumentFormat, pages: Int) -> Bool {
        switch format {
        case .pdf:
            guard CGPDFDocument(url as CFURL)?.numberOfPages == pages else { return false }
            return (try? DocumentIO.read(from: url))?.document.layers.contains { !$0.children.isEmpty } == true
        case .svg:
            return (try? DocumentIO.read(from: url))?.document.layers.contains { !$0.children.isEmpty } == true
        default:
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return false }
            return image.width > 0 && image.height > 0
        }
    }

    /// Every canvas cursor on one sheet (`cursors.png`), for looking at them side by side.
    func writeCursorSheet() {
        let all: [ToolCursor] = [
            .arrow, .directArrow, .crosshair, .hand, .closedHand, .move, .text, .eyedropper, .zoomIn, .zoomOut, .notAllowed,
            .pen, .penAdd, .penRemove, .penClose, .penContinue, .penConvert,
            .resizeHorizontal, .resizeVertical, .resizeDiagonalDown, .resizeDiagonalUp, .rotate,
            .pencil, .scissors, .eraser,
        ]
        let labels = all.map { NSAttributedString(string: $0.rawValue, attributes: [
            .font: Theme.NS.textLabel, .foregroundColor: NSColor.black,
        ]) }
        let width = ceil(labels.map { $0.size().width }.max() ?? 0) + 16
        let height = 72.0, columns = 5
        let rows = (all.count + columns - 1) / columns
        let size = NSSize(width: width * Double(columns), height: height * Double(rows))
        let sheet = NSImage(size: size, flipped: true) { _ in
            NSColor(white: 0.85, alpha: 1).setFill()
            NSRect(origin: .zero, size: size).fill()
            for (i, request) in all.enumerated() {
                let cursor = CanvasCursors.cursor(for: request)
                let origin = CGPoint(x: Double(i % columns) * width, y: Double(i / columns) * height)
                let image = cursor.image
                image.draw(in: NSRect(x: origin.x + (width - image.size.width) / 2, y: origin.y + 6,
                                      width: image.size.width, height: image.size.height))
                let label = labels[i]
                label.draw(at: CGPoint(x: origin.x + (width - label.size().width) / 2, y: origin.y + height - 22))
            }
            return true
        }
        guard let tiff = sheet.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: dir.appendingPathComponent("cursors.png"))
        write("INFO cursor sheet: cursors.png")
    }
}
#endif
