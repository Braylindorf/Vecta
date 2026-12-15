// OWNER: lead (contract) for the signatures. File-menu flows: new, open, save, revert, export, place, close.
//
// Reads and writes run off the main thread on value copies of the document so typing stays responsive. Saves are
// ordered: two writes that address the same file (two windows, or Save then Save As) finish in the order they
// were started. Only the same session can follow its own queued replacement without a new confirmation.
import AppKit
import UniformTypeIdentifiers
import VectaCore
import VectaIO
import VectaRender

/// Error, warning and confirmation alerts (sheets on a window when there is one).
@MainActor
enum ShellAlerts {
    static func show(_ error: any Error, title: String, in window: NSWindow?) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = (error as? IOError)?.description ?? (error as? RenderError)?.description ?? error.localizedDescription
        alert.addButton(withTitle: "OK")
        present(alert, in: window)
    }

    /// What an importer couldn't represent, shown once when the file opens or is placed.
    static func showWarnings(_ warnings: [String], for name: String, in window: NSWindow?) {
        guard !warnings.isEmpty else { return }
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "“\(name)” opened with some changes"
        alert.informativeText = warnings.map { "• " + $0 }.joined(separator: "\n")
        alert.addButton(withTitle: "OK")
        present(alert, in: window)
    }

    private static func present(_ alert: NSAlert, in window: NSWindow?) {
        if let window, window.attachedSheet == nil { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }
}

/// Windows showing each session (the close guard, save sheets and alerts need them).
@MainActor
final class SessionWindows {
    static let shared = SessionWindows()
    private struct WeakWindow { weak var window: NSWindow? }
    private var windows: [UUID: WeakWindow] = [:]
    private var guards: [ObjectIdentifier: WindowCloseGuard] = [:]
    private var observers: [ObjectIdentifier: [any NSObjectProtocol]] = [:]

    func register(_ window: NSWindow, for session: EditorSession) {
        windows[session.id] = WeakWindow(window: window)
        let key = ObjectIdentifier(window)
        if guards[key] == nil || window.delegate !== guards[key] {
            guards[key] = WindowCloseGuard(window: window, session: session)
        }
        if observers[key] == nil {
            let nc = NotificationCenter.default
            let sid = session.id
            observers[key] = [
                // The last main document window stays the menus' target until another becomes main or it closes.
                nc.addObserver(forName: NSWindow.didBecomeMainNotification, object: window, queue: .main) { _ in
                    MainActor.assumeIsolated {
                        if let s = AppModel.shared.session(sid), AppModel.shared.activeSession !== s { AppModel.shared.activeSession = s }
                    }
                },
            ]
        }
        if window.isMainWindow { AppModel.shared.activeSession = session }
    }

    func unregister(_ window: NSWindow) {
        let key = ObjectIdentifier(window)
        guards[key] = nil
        observers.removeValue(forKey: key)?.forEach { NotificationCenter.default.removeObserver($0) }
    }

    func window(for session: EditorSession) -> NSWindow? { windows[session.id]?.window }

    var documentWindows: [(EditorSession, NSWindow)] {
        AppModel.shared.sessions.compactMap { s in window(for: s).map { (s, $0) } }
    }
}

@MainActor
public enum DocumentActions {
    // MARK: New and open

    /// File ▸ New finished in the New Document sheet: opens the document in a new window.
    @discardableResult
    public static func create(_ document: Document, name: String, app: AppModel = .shared) -> EditorSession {
        let session = app.open(document, name: name)
        app.closeStartWindow?()
        return session
    }

    /// Everything File ▸ Open accepts: documents and images.
    static var openableTypes: [UTType] { (DocumentFormat.openable + DocumentFormat.placeable).map(\.contentType) }

    /// File ▸ Open: Vecta documents, SVG, PDF and Illustrator files, and images.
    public static func showOpenPanel(app: AppModel = .shared) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = openableTypes
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.message = "Choose Vecta documents, SVG, PDF or Illustrator files, or images to open."
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { open(url, app: app) }
    }

    /// Opens a file in a new document window, or brings its window forward when it is already open. Vecta
    /// documents keep their file; other formats open as untitled documents named after the file.
    public static func open(_ url: URL, app: AppModel = .shared) {
        if let existing = app.sessions.first(where: { $0.fileURL?.standardizedFileURL == url.standardizedFileURL }) {
            SessionWindows.shared.window(for: existing)?.makeKeyAndOrderFront(nil)
            return
        }
        Task { await openNow(url, app: app) }
    }

    /// Reads `url` off the main thread and opens it in a new document window. Images open as a document
    /// holding the image on an artboard of its size. Returns the new session, or nil after showing why not
    /// (`alerts: false` leaves the error to the caller's log, for scripted runs).
    @discardableResult
    static func openNow(_ url: URL, app: AppModel = .shared, alerts: Bool = true) async -> EditorSession? {
        guard DocumentFormat(url: url) == .vecta else {
            return await readAndOpen(url, app: app, alerts: alerts)
        }
        let key = url.standardizedFileURL
        if let pending = app.openingFiles[key] { return await pending.value }
        let task = Task { await readAndOpen(url, app: app, alerts: alerts) }
        app.openingFiles[key] = task
        defer { app.openingFiles[key] = nil }
        return await task.value
    }

    private static func readAndOpen(_ url: URL, app: AppModel, alerts: Bool) async -> EditorSession? {
        do {
            let (imported, target, version) = try await Task.detached(priority: .userInitiated) {
                () throws -> (ImportResult, URL?, NativeFileVersion?) in
                guard DocumentFormat(url: url) == .vecta else { return (try readForOpening(url), nil, nil) }
                // Preserve the path chosen in Open, including aliases for its parent folder.
                // Resolve a final symlink so atomic Save replaces the target and keeps the link.
                let link = try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true
                let target = link ? url.resolvingSymlinksInPath() : url
                let (imported, version) = try NativeFileVersion.read(target)
                return (imported, target, version)
            }.value
            // Check again after suspension. Two different paths can name the same file.
            if let target, let version, let existing = app.sessions.first(where: {
                $0.fileURL?.standardizedFileURL == target.standardizedFileURL || version.sharesDestination(with: $0.fileVersion)
            }) {
                SessionWindows.shared.window(for: existing)?.makeKeyAndOrderFront(nil)
                return existing
            }
            let session = app.open(imported.document, name: url.deletingPathExtension().lastPathComponent, fileURL: target)
            session.fileVersion = version
            session.shell.pendingImportWarnings = imported.warnings
            session.shell.pendingWarningsName = url.lastPathComponent
            RecentDocuments.shared.add(url)
            app.closeStartWindow?()
            session.showMessage("Opened “\(url.lastPathComponent)”")
            return session
        } catch {
            RecentDocuments.shared.removeIfMissing(url)
            if alerts { ShellAlerts.show(error, title: "Couldn't open “\(url.lastPathComponent)”", in: NSApp.keyWindow) }
            return nil
        }
    }

    /// A document for File ▸ Open: an editable format as read, or an image on an artboard of its own size.
    nonisolated static func readForOpening(_ url: URL) throws -> ImportResult {
        if let format = DocumentFormat(url: url), DocumentFormat.openable.contains(format) { return try DocumentIO.read(from: url) }
        let artwork = try ImportedArtwork.read(from: url)
        let bounds = artwork.nodes.reduce(CGRect.null) { $0.unionIgnoringNull($1.geometryBounds) }
        guard !bounds.isNull, bounds.width > 0, bounds.height > 0 else { throw IOError.unreadable("The image is empty.") }
        var document = Document(size: bounds.size)
        document.layers[0].children = artwork.nodes.map { $0.applying(CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY)) }
        document.assets = artwork.assets
        return ImportResult(document: document, warnings: artwork.warnings)
    }

    // MARK: Save

    private struct PendingSave {
        let id: UUID
        let url: URL
        let destination: Task<SaveDestination?, Never>
        let task: Task<Void, Never>
    }
    private static var writes: [UUID: PendingSave] = [:]
    private static var sessionWrites: [UUID: PendingSave] = [:]

    private static var exports: [UUID: Task<Result<[URL], any Error>, Never>] = [:]
    private static var writeFailures = 0

    static var hasPendingWrites: Bool { !writes.isEmpty || !exports.isEmpty }

    /// Waits for all pending saves and exports, including any submitted while waiting.
    public static func waitForWrites() async {
        while hasPendingWrites {
            if let pending = writes.values.first { await pending.task.value }
            if let export = exports.values.first { _ = await export.value }
        }
    }

    /// Leave the window open after a failed save or export so its error can be read and retried.
    static func finishWritesForQuit() -> Task<Bool, Never> {
        let before = writeFailures
        return Task {
            await waitForWrites()
            return before == writeFailures
        }
    }

    /// Saves to the session's file, asking for a location first when it has none. Returns false if cancelled.
    @discardableResult
    public static func save(_ session: EditorSession, saveAs: Bool = false) -> Bool {
        if !saveAs, let url = sessionWrites[session.id]?.url ?? session.fileURL {
            write(session, to: url, protectChanges: true, completion: nil)
            return true
        }
        let panel = savePanel(for: session)
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        write(session, to: url, completion: nil)
        return true
    }

    /// File ▸ Save from a window: a sheet asks for a location when the document has no file yet.
    public static func save(_ session: EditorSession, completion: ((Bool) -> Void)?) {
        if let pending = sessionWrites[session.id] {
            write(session, to: pending.url, protectChanges: true, completion: completion)
        } else if let url = session.fileURL {
            write(session, to: url, protectChanges: true, completion: completion)
        } else {
            saveAs(session, completion: completion)
        }
    }

    /// File ▸ Save As.
    public static func saveAs(_ session: EditorSession, completion: ((Bool) -> Void)? = nil) {
        let panel = savePanel(for: session)
        let finish: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { completion?(false); return }
            write(session, to: url, completion: completion)
        }
        if let w = SessionWindows.shared.window(for: session) { panel.beginSheetModal(for: w, completionHandler: finish) }
        else { finish(panel.runModal()) }
    }

    private static func savePanel(for session: EditorSession) -> NSSavePanel {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [DocumentFormat.vecta.contentType]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.nameFieldStringValue = session.displayName
        if let dir = session.fileURL?.deletingLastPathComponent() { panel.directoryURL = dir }
        return panel
    }

    /// Writes the committed document in the background, then marks the state it wrote as saved.
    static func write(_ session: EditorSession, to url: URL,
                      protectChanges: Bool = false, writer: (@Sendable (Document, URL) throws -> Void)? = nil,
                      completion: ((Bool) -> Void)?) {
        // The panel approved this entry now. A missing file is permission to create only.
        let approved = protectChanges ? nil : NativeFileVersion(snapshotOf: url)
        session.endPendingToolEdits()
        session.activeTextEditor?.commitEditing()
        let doc = session.committedDocument, entry = session.history.current.id
        session.shell.isSaving = true
        session.showMessage("Saving “\(url.lastPathComponent)”…")
        let id = UUID()
        let destination = Task.detached(priority: .userInitiated) { SaveDestination(url) }
        let predecessors = Array(writes.values)
        let previousForSession = sessionWrites[session.id]
        let task = Task {
            let key = await destination.value
            for prior in predecessors {
                let priorKey = await prior.destination.value
                // When a volume can't identify an entry, keep submission order to be safe.
                if prior.id == previousForSession?.id || key == nil || priorKey == nil || key == priorKey {
                    await prior.task.value
                }
            }
            // The preceding save may have installed a newer version for this same session.
            let followsSave = previousForSession?.url == url && session.fileURL == url
            let sessionVersion = session.fileURL == url ? session.fileVersion : nil
            let expected = (protectChanges || followsSave) ? sessionVersion : approved
            let result = await Task.detached(priority: .userInitiated) {
                Result {
                    if protectChanges && expected == nil { throw NativeFileVersion.Conflict() }
                    return try NativeFileVersion.write(doc, to: url, replacing: expected, writer: writer)
                }
            }.value
            writes[id] = nil
            if sessionWrites[session.id]?.id == id { sessionWrites[session.id] = nil }
            session.shell.isSaving = sessionWrites[session.id] != nil
            switch result {
            case .success(let version):
                session.markSaved(url: url, entry: entry, version: version)
                RecentDocuments.shared.add(url)
                session.showMessage("Saved “\(url.lastPathComponent)”")
                completion?(true)
            case .failure(let error):
                writeFailures &+= 1
                session.showMessage("Couldn't save “\(url.lastPathComponent)”")
                guard let window = SessionWindows.shared.window(for: session) else { completion?(false); return }
                if error is NativeFileVersion.Conflict, window.attachedSheet == nil {
                    let alert = NSAlert()
                    alert.messageText = "Keep both versions of “\(url.lastPathComponent)”?"
                    alert.informativeText = error.localizedDescription
                    alert.addButton(withTitle: "Save As…")
                    alert.addButton(withTitle: "Cancel")
                    alert.beginSheetModal(for: window) { response in
                        if response == .alertFirstButtonReturn { saveAs(session, completion: completion) }
                        else { completion?(false) }
                    }
                } else {
                    ShellAlerts.show(error, title: "Couldn't save “\(url.lastPathComponent)”", in: window)
                    completion?(false)
                }
            }
        }
        let pending = PendingSave(id: id, url: url, destination: destination, task: task)
        sessionWrites[session.id] = pending
        writes[id] = pending
    }

    // MARK: Revert

    /// Why File ▸ Revert can't run, or nil.
    static func revertReason(_ session: EditorSession?) -> String? {
        guard let session else { return "Open a document first." }
        guard session.fileURL != nil else { return "The document hasn't been saved yet." }
        return session.isDirty ? nil : "There are no unsaved changes."
    }

    /// File ▸ Revert: asks, then replaces the document with the file on disk (one undoable step).
    public static func revert(_ session: EditorSession) {
        guard revertReason(session) == nil, let url = session.fileURL else { return }
        let alert = NSAlert()
        alert.messageText = "Revert to the saved version of “\(session.displayName)”?"
        alert.informativeText = "Your current changes will be replaced by the file on disk. You can undo the revert."
        alert.addButton(withTitle: "Revert")
        alert.addButton(withTitle: "Cancel")
        let run: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .alertFirstButtonReturn else { return }
            Task { await revertNow(session, from: url) }
        }
        if let w = SessionWindows.shared.window(for: session) { alert.beginSheetModal(for: w, completionHandler: run) }
        else { run(alert.runModal()) }
    }

    /// Reads `url` and makes it the session's document without asking.
    static func revertNow(_ session: EditorSession, from url: URL) async {
        let result = await Task.detached(priority: .userInitiated) {
            Result { try NativeFileVersion.read(url) }
        }.value
        switch result {
        case .success(let (imported, version)):
            session.activeTextEditor?.commitEditing()
            session.perform("Revert") { doc, sel in
                doc = imported.document
                sel.clear()
                return true
            }
            session.markSaved(url: url, entry: session.history.current.id, version: version)
            session.showMessage("Reverted to “\(url.lastPathComponent)”")
        case .failure(let error):
            ShellAlerts.show(error, title: "Couldn't revert “\(url.lastPathComponent)”", in: SessionWindows.shared.window(for: session))
        }
    }

    // MARK: Export and place

    /// Writes an export chosen in the Export dialog. Asks where to save; several artboards become numbered files.
    public static func export(_ session: EditorSession, format: DocumentFormat, options: ExportOptions) {
        session.endPendingToolEdits()
        session.activeTextEditor?.commitEditing()
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format.contentType]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.nameFieldStringValue = session.displayName + "." + format.fileExtension
        if let dir = session.fileURL?.deletingLastPathComponent() { panel.directoryURL = dir }
        let doc = session.committedDocument
        let run: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            beginExport(session, document: doc, format: format, options: options, to: url)
        }
        if let w = SessionWindows.shared.window(for: session) { panel.beginSheetModal(for: w, completionHandler: run) } else { run(panel.runModal()) }
    }

    /// Writes an export of `document` (the session's committed document when nil) to `url` off the main thread
    /// and reports the outcome in the status bar, with an alert on failure. Returns the files written.
    @discardableResult
    static func exportNow(_ session: EditorSession, document: Document? = nil, format: DocumentFormat, options: ExportOptions,
                          to url: URL, alerts: Bool = true,
                          encoder: @escaping Encoder = { try DocumentIO.data(for: $0, format: $1, options: $2) })
        async -> Result<[URL], any Error> {
        await beginExport(session, document: document, format: format, options: options,
                          to: url, alerts: alerts, encoder: encoder).value
    }

    /// Register synchronously in the save panel callback, before Quit can inspect pending work.
    @discardableResult
    static func beginExport(_ session: EditorSession, document: Document? = nil, format: DocumentFormat,
                            options: ExportOptions, to url: URL, alerts: Bool = true,
                            encoder: @escaping Encoder = { try DocumentIO.data(for: $0, format: $1, options: $2) })
        -> Task<Result<[URL], any Error>, Never> {
        let approved = NativeFileVersion(snapshotOf: url)
        let doc = document ?? session.committedDocument
        let id = UUID()
        session.showMessage("Exporting “\(url.lastPathComponent)”…")
        let task = Task {
            defer { exports[id] = nil }
            let result: Result<[URL], any Error> = await Task.detached(priority: .userInitiated) {
                do { return .success(try writeExport(doc, format: format, options: options, to: url, approved: approved, encoder: encoder)) }
                catch { return .failure(error) }
            }.value
            switch result {
            case .success(let urls):
                session.showMessage(urls.count == 1 ? "Exported “\(url.lastPathComponent)”" : "Exported \(urls.count) files")
            case .failure(let error):
                writeFailures &+= 1
                session.showMessage("Couldn't export “\(url.lastPathComponent)”")
                if alerts {
                    ShellAlerts.show(error, title: "Couldn't export “\(url.lastPathComponent)”", in: SessionWindows.shared.window(for: session))
                }
            }
            return result
        }
        exports[id] = task
        return task
    }

    /// Turns a document into export files (`DocumentIO.data`; tests substitute their own).
    typealias Encoder = @Sendable (Document, DocumentFormat, ExportOptions) throws -> [Data]

    /// Encodes and writes an export. One output goes to `url`; several go to `name-1.ext`, `name-2.ext`… beside it.
    /// Each file is written atomically.
    nonisolated static func writeExport(_ document: Document, format: DocumentFormat, options: ExportOptions, to url: URL,
                                        encoder: Encoder = { try DocumentIO.data(for: $0, format: $1, options: $2) }) throws -> [URL] {
        try writeExport(document, format: format, options: options, to: url,
                        approved: NativeFileVersion(snapshotOf: url), encoder: encoder)
    }

    private nonisolated static func writeExport(_ document: Document, format: DocumentFormat, options: ExportOptions,
                                                to url: URL, approved: NativeFileVersion?, encoder: Encoder) throws -> [URL] {
        let parts = try encoder(document, format, options)
        guard !parts.isEmpty else { throw IOError.writeFailed("There was nothing to export.") }
        let targets = numberedURLs(for: url, count: parts.count)
        do {
            if parts.count == 1 {
                do {
                    _ = try NativeFileVersion.install(parts[0], at: url, replacing: approved)
                } catch is NativeFileVersion.Conflict {
                    throw IOError.writeFailed("The destination changed during export. Choose another name or confirm the new file.")
                }
            } else {
                try writeNumberedExport(parts, to: targets)
            }
        } catch let error as IOError {
            throw error
        } catch {
            throw IOError.writeFailed(error.localizedDescription)
        }
        return targets
    }

    /// The save panel authorizes replacement only at the chosen URL. Check every generated
    /// name up front, then install each completed file exclusively in case another writer races us.
    private nonisolated static func writeNumberedExport(_ parts: [Data], to targets: [URL]) throws {
        func conflict(_ url: URL) -> IOError {
            .writeFailed("“\(url.lastPathComponent)” already exists. Choose another name or folder.")
        }
        for target in targets {
            var info = stat()
            if lstat(target.path, &info) == 0 { throw conflict(target) }
            if errno != ENOENT { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
        for (data, target) in zip(parts, targets) {
            do {
                _ = try NativeFileVersion.install(data, at: target, replacing: nil)
            } catch is NativeFileVersion.Conflict {
                throw conflict(target)
            }
        }
    }

    /// `url` itself for one file; otherwise `base-1.ext` … `base-n.ext` in the same folder.
    nonisolated static func numberedURLs(for url: URL, count: Int) -> [URL] {
        guard count > 1 else { return [url] }
        let dir = url.deletingLastPathComponent(), ext = url.pathExtension
        let base = url.deletingPathExtension().lastPathComponent
        return (1...count).map { dir.appendingPathComponent("\(base)-\($0)").appendingPathExtension(ext) }
    }

    /// File ▸ Place: embeds images and imports SVG, PDF and Illustrator artwork at the centre of the view.
    public static func showPlacePanel(_ session: EditorSession) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ImportedArtwork.acceptedTypes
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.message = "Choose images or artwork to place."
        panel.prompt = "Place"
        let run: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK else { return }
            session.place(panel.urls)
        }
        if let w = SessionWindows.shared.window(for: session) { panel.beginSheetModal(for: w, completionHandler: run) } else { run(panel.runModal()) }
    }

    // MARK: Close

    /// Asks to save `session` if it has unsaved changes. `proceed(true)` means the window may close.
    static func confirmClose(_ session: EditorSession, in window: NSWindow, proceed: @escaping (Bool) -> Void) {
        session.endPendingToolEdits()
        session.activeTextEditor?.commitEditing()
        if !session.isDirty, let pending = sessionWrites[session.id] {
            Task {
                await pending.task.value
                confirmClose(session, in: window, proceed: proceed)
            }
            return
        }
        guard session.isDirty else { proceed(true); return }
        let alert = NSAlert()
        alert.messageText = "Do you want to save the changes made to “\(session.displayName)”?"
        alert.informativeText = "Your changes will be lost if you don't save them."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        let dontSave = alert.addButton(withTitle: "Don't Save")
        dontSave.keyEquivalent = "d"
        dontSave.keyEquivalentModifierMask = .command
        alert.beginSheetModal(for: window) { response in
            switch response {
            case .alertFirstButtonReturn:
                save(session) { ok in
                    guard ok else { proceed(false); return }
                    confirmClose(session, in: window, proceed: proceed)
                }
            case .alertThirdButtonReturn: proceed(true)
            default: proceed(false)
            }
        }
    }

    /// File ▸ Close All.
    public static func closeAll() {
        for (_, w) in SessionWindows.shared.documentWindows { w.performClose(nil) }
    }
}

/// Keeps SwiftUI's window delegate but asks before closing a window with unsaved changes.
@MainActor
final class WindowCloseGuard: NSObject, NSWindowDelegate {
    // Read from responds(to:)/forwardingTarget(for:), which AppKit calls on the main thread.
    nonisolated(unsafe) private let original: (any NSWindowDelegate)?
    private weak var window: NSWindow?
    private weak var session: EditorSession?
    private var confirmed = false

    init(window: NSWindow, session: EditorSession) {
        original = window.delegate
        self.window = window
        self.session = session
        super.init()
        window.delegate = self
    }

    nonisolated override func responds(to aSelector: Selector!) -> Bool {
        super.responds(to: aSelector) || (original?.responds(to: aSelector) ?? false)
    }
    nonisolated override func forwardingTarget(for aSelector: Selector!) -> Any? {
        (original?.responds(to: aSelector) ?? false) ? original : nil
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if confirmed { return original?.windowShouldClose?(sender) ?? true }
        session?.endPendingToolEdits()
        session?.activeTextEditor?.commitEditing()
        guard let s = session, s.isDirty || s.shell.isSaving else { return original?.windowShouldClose?(sender) ?? true }
        DocumentActions.confirmClose(s, in: sender) { [weak self, weak sender] ok in
            guard ok, let self, let sender else { return }
            confirmed = true
            sender.close()
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        original?.windowWillClose?(notification)
        if let s = session {
            if s.dialog != nil { s.dialog = nil }
            if case .session(s.id)? = ShellModel.shared.newDocumentHost { ShellModel.shared.newDocumentHost = nil }
            s.shell.canvas?.detachFromSession()
            AppModel.shared.close(s)
        }
        if let w = window { SessionWindows.shared.unregister(w) }
    }
}
