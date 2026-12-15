import AppKit
import Testing
import VectaCore
import VectaIO
@testable import VectaUI

@MainActor @Suite(.serialized) struct DocumentSafetyTests {
    private func directory() throws -> URL {
        ShellTestSupport.isolateRecents()
        ShellTestSupport.isolatePreferences()
        return try ShellTestSupport.temporaryDirectory()
    }

    @Test(arguments: [false, true])
    func hardLinksSaveToTheChosenEntry(reverse: Bool) async throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = dir.appendingPathComponent("One.vecta"), b = dir.appendingPathComponent("Two.vecta")
        try DocumentIO.write(ShellTestSupport.document().0, to: a, format: .vecta)
        try FileManager.default.linkItem(at: a, to: b)
        let app = AppModel()
        let (first, second) = reverse ? (b, a) : (a, b)
        let original = try Data(contentsOf: first)
        async let left = DocumentActions.openNow(first, app: app, alerts: false)
        async let right = DocumentActions.openNow(second, app: app, alerts: false)
        let (l, r) = await (left, right)
        let other = try #require(l), edited = try #require(r)
        #expect(other !== edited && app.sessions.count == 2)
        #expect(other.fileURL == first && edited.fileURL == second)
        edited.perform("Rename") { doc, _ in doc.layers[0].name = "Changed"; return true }
        DocumentActions.save(edited, completion: nil)
        await DocumentActions.waitForWrites()
        #expect(!edited.isDirty)
        #expect(try Data(contentsOf: first) == original)
        #expect(try DocumentIO.read(from: second).document.layers[0].name == "Changed")
        other.perform("Rename") { doc, _ in doc.layers[0].name = "Independent"; return true }
        DocumentActions.save(other, completion: nil)
        await DocumentActions.waitForWrites()
        #expect(!other.isDirty)
        #expect(try DocumentIO.read(from: first).document.layers[0].name == "Independent")
        #expect(try DocumentIO.read(from: second).document.layers[0].name == "Changed")
    }

    @Test func partialWriteIsDiscardedBeforeReplacingApprovedFile() async throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("Approved.vecta")
        let doc = ShellTestSupport.document().0
        try DocumentIO.write(doc, to: url, format: .vecta)
        let saved = try Data(contentsOf: url)
        let session = ShellTestSupport.session(doc)
        session.perform("Rename") { d, _ in d.layers[0].name = "Mine"; return true }
        var accepted: Bool?
        DocumentActions.write(session, to: url, writer: { _, file in
            try Data("Partial".utf8).write(to: file)
            throw CocoaError(.fileWriteOutOfSpace)
        }) { accepted = $0 }
        await DocumentActions.waitForWrites()
        #expect(accepted == false && session.isDirty && session.fileURL == nil)
        #expect(try Data(contentsOf: url) == saved)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["Approved.vecta"])
    }

    @Test func unlinkingASiblingDoesNotAuthorizeAnExternalEdit() async throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("Original.vecta"), alias = dir.appendingPathComponent("Linked.vecta")
        try DocumentIO.write(ShellTestSupport.document().0, to: file, format: .vecta)
        try FileManager.default.linkItem(at: file, to: alias)
        let session = try #require(await DocumentActions.openNow(file, app: AppModel(), alerts: false))
        session.perform("Rename") { doc, _ in doc.layers[0].name = "Local"; return true }
        try FileManager.default.removeItem(at: alias)
        var bytes = try Data(contentsOf: file)
        bytes[bytes.startIndex] ^= 1
        try bytes.write(to: file)
        var saved: Bool?
        DocumentActions.save(session) { saved = $0 }
        await DocumentActions.waitForWrites()
        #expect(saved == false && session.isDirty)
        #expect(try Data(contentsOf: file) == bytes)
    }

    enum Change: CaseIterable, Sendable { case created, replaced, deleted, unchanged, newFile }

    @Test func saveFollowsAPendingSaveAs() async throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("Original.vecta")
        let target = dir.appendingPathComponent("Renamed.vecta")
        try DocumentIO.write(ShellTestSupport.document().0, to: source, format: .vecta)
        let original = try Data(contentsOf: source)
        let session = try #require(await DocumentActions.openNow(source, app: AppModel(), alerts: false))
        DocumentActions.write(session, to: target, completion: nil)
        session.perform("Rename") { d, _ in d.layers[0].name = "Latest"; return true }
        #expect(DocumentActions.save(session, saveAs: false))
        await DocumentActions.waitForWrites()
        #expect(!session.isDirty && session.fileURL == target)
        #expect(try Data(contentsOf: source) == original)
        #expect(try DocumentIO.read(from: target).document.layers[0].name == "Latest")
    }

    @Test(arguments: Change.allCases)
    func saveAsChecksApprovalBeforeLeavingTheQueue(change: Change) async throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("Source.vecta")
        let target = dir.appendingPathComponent("Target.vecta")
        let copy = dir.appendingPathComponent("Retry.vecta")
        var doc = ShellTestSupport.document().0
        let session = ShellTestSupport.session(doc)
        if change != .created && change != .newFile {
            try DocumentIO.write(doc, to: target, format: .vecta)
        }
        doc.layers[0].name = "External"
        let incoming = try #require(DocumentIO.data(for: doc, format: .vecta).first)
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        DocumentActions.write(session, to: source, writer: { doc, url in
            guard gate.wait(timeout: .now() + 10) == .success else { throw IOError.writeFailed("Timed out") }
            try DocumentIO.write(doc, to: url, format: .vecta)
        }, completion: nil)
        session.perform("Rename") { d, _ in d.layers[0].name = "Mine"; return true }
        var accepted: Bool?
        DocumentActions.write(session, to: target) { accepted = $0 }
        let quit = DocumentActions.finishWritesForQuit()
        switch change {
        case .created: try incoming.write(to: target, options: .withoutOverwriting)
        case .replaced: try incoming.write(to: target, options: .atomic)
        case .deleted: try FileManager.default.removeItem(at: target)
        case .unchanged, .newFile: break
        }
        gate.signal()
        let success = change == .unchanged || change == .newFile
        #expect(await quit.value == success)
        #expect(accepted == success && session.isDirty != success && !session.shell.isSaving)
        if success {
            #expect(session.fileURL == target)
            #expect(try DocumentIO.read(from: target).document.layers[0].name == "Mine")
        } else {
            #expect(session.fileURL == source)
            if change == .deleted { #expect(!FileManager.default.fileExists(atPath: target.path)) }
            else { #expect(try Data(contentsOf: target) == incoming) }
            DocumentActions.write(session, to: copy) { accepted = $0 }
            await DocumentActions.waitForWrites()
            #expect(accepted == true && !session.isDirty)
            #expect(try DocumentIO.read(from: copy).document.layers[0].name == "Mine")
        }
    }

    @Test(arguments: Change.allCases)
    func singleExportChecksApprovalAfterEncoding(change: Change) async throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let target = dir.appendingPathComponent("Shared.svg")
        let other = Data("<svg><text>Other</text></svg>".utf8)
        let session = ShellTestSupport.session(ShellTestSupport.document().0)
        if change != .created && change != .newFile { try Data("Existing".utf8).write(to: target) }
        let task = DocumentActions.beginExport(session, format: .svg, options: ExportOptions(scope: .artboards([0])),
                                               to: target, alerts: false) { doc, format, options in
            switch change {
            case .created: try other.write(to: target, options: .withoutOverwriting)
            case .replaced: try other.write(to: target, options: .atomic)
            case .deleted: try FileManager.default.removeItem(at: target)
            case .unchanged, .newFile: break
            }
            return try DocumentIO.data(for: doc, format: format, options: options)
        }
        let quit = DocumentActions.finishWritesForQuit()
        let result = await task.value
        let success = change == .unchanged || change == .newFile
        #expect(await quit.value == success)
        if success {
            #expect(try result.get() == [target])
            #expect(try !DocumentIO.read(from: target).document.layers.isEmpty)
        } else {
            #expect(throws: (any Error).self) { try result.get() }
            if change == .deleted { #expect(!FileManager.default.fileExists(atPath: target.path)) }
            else { #expect(try Data(contentsOf: target) == other) }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).allSatisfy { $0 == "Shared.svg" })
    }

    @Test func simultaneousOpensShareOneNativeEditorAndCanRetry() async throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("Same.vecta")
        let alias = dir.appendingPathComponent("Alias.vecta")
        let app = AppModel()
        #expect(await DocumentActions.openNow(file, app: app, alerts: false) == nil)
        #expect(app.openingFiles.isEmpty)
        try DocumentIO.write(ShellTestSupport.document().0, to: file, format: .vecta)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: file)
        var windows = 0
        app.openWindow = { _ in windows += 1 }
        DocumentActions.open(file, app: app)
        DocumentActions.open(file, app: app)
        async let a = DocumentActions.openNow(file, app: app, alerts: false)
        async let b = DocumentActions.openNow(alias, app: app, alerts: false)
        let (left, right) = await (a, b)
        let session = try #require(left)
        #expect(session === right)
        #expect(app.sessions.count == 1 && windows == 1)
        #expect(app.openingFiles.isEmpty)
        let svg = dir.appendingPathComponent("Copy.svg")
        try DocumentIO.write(session.document, to: svg, format: .svg)
        let first = await DocumentActions.openNow(svg, app: app, alerts: false)
        let second = await DocumentActions.openNow(svg, app: app, alerts: false)
        #expect(first != nil && second != nil && first !== second)
    }

    @Test func preserveChosenParentPathButSaveThroughAFileLink() async throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let parent = dir.appendingPathComponent("Folder", isDirectory: true)
        let alias = dir.appendingPathComponent("Folder alias", isDirectory: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: parent)
        let file = parent.appendingPathComponent("Source.vecta")
        let chosen = alias.appendingPathComponent("Source.vecta")
        try DocumentIO.write(ShellTestSupport.document().0, to: file, format: .vecta)
        let app = AppModel()
        let session = try #require(await DocumentActions.openNow(chosen, app: app, alerts: false))
        #expect(session.fileURL == chosen)
        #expect(await DocumentActions.openNow(file, app: app, alerts: false) === session)
        app.close(session)
        let link = dir.appendingPathComponent("File link.vecta")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        let linked = try #require(await DocumentActions.openNow(link, app: app, alerts: false))
        linked.perform("Rename") { doc, _ in doc.layers[0].name = "Updated"; return true }
        DocumentActions.save(linked, completion: nil)
        await DocumentActions.waitForWrites()
        #expect(try link.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true)
        #expect(try DocumentIO.read(from: file).document.layers[0].name == "Updated")
    }

    @Test func failedWriteKeepsSavedBytesAndCanRetry() async throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("Out of space.vecta")
        try DocumentIO.write(ShellTestSupport.document().0, to: url, format: .vecta)
        let saved = try Data(contentsOf: url)
        let session = try #require(await DocumentActions.openNow(url, app: AppModel(), alerts: false))
        session.perform("Rename") { doc, _ in doc.layers[0].name = "New name"; return true }
        var accepted: Bool?
        let attempted = ObservedFlag()
        DocumentActions.write(session, to: url, protectChanges: true, writer: { _, _ in
            attempted.set()
            throw CocoaError(.fileWriteOutOfSpace)
        }) { accepted = $0 }
        await DocumentActions.waitForWrites()
        #expect(attempted.value && accepted == false)
        #expect(session.isDirty && !session.shell.isSaving)
        #expect(try Data(contentsOf: url) == saved)
        DocumentActions.save(session) { accepted = $0 }
        await DocumentActions.waitForWrites()
        #expect(accepted == true && !session.isDirty)
        #expect(try DocumentIO.read(from: url).document.layers[0].name == "New name")
    }

    @Test func externalReplacementPreservesBothVersionsUntilRevert() async throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("Conflict.vecta")
        var doc = ShellTestSupport.document().0
        try DocumentIO.write(doc, to: file, format: .vecta)
        let session = try #require(await DocumentActions.openNow(file, app: AppModel(), alerts: false))
        session.perform("Rename") { d, _ in d.artboards[0].name = "Local"; return true }
        doc.layers[0].name = "External"
        try DocumentIO.write(doc, to: file, format: .vecta)
        let external = try Data(contentsOf: file)
        var accepted: Bool?
        DocumentActions.save(session) { accepted = $0 }
        await DocumentActions.waitForWrites()
        #expect(accepted == false && session.isDirty)
        #expect(try Data(contentsOf: file) == external)
        #expect(session.document.artboards[0].name == "Local")
        await DocumentActions.revertNow(session, from: file)
        #expect(!session.isDirty && session.document.layers[0].name == "External")
        session.perform("Rename") { d, _ in d.artboards[0].name = "First"; return true }
        DocumentActions.save(session, completion: nil)
        session.perform("Rename") { d, _ in d.artboards[0].name = "Latest"; return true }
        DocumentActions.save(session) { accepted = $0 }
        await DocumentActions.waitForWrites()
        #expect(accepted == true && !session.isDirty)
        #expect(try DocumentIO.read(from: file).document.artboards[0].name == "Latest")
        // Same length and same inode. A plain file-identity check would miss this change.
        var bytes = try Data(contentsOf: file)
        bytes[bytes.startIndex] ^= 1
        try bytes.write(to: file)
        session.perform("Rename") { d, _ in d.artboards[0].name = "Copy"; return true }
        DocumentActions.save(session) { accepted = $0 }
        await DocumentActions.waitForWrites()
        #expect(accepted == false && session.isDirty)
        #expect(try Data(contentsOf: file) == bytes)
        let copy = dir.appendingPathComponent("Copy.vecta")
        DocumentActions.write(session, to: copy, completion: nil)
        await DocumentActions.waitForWrites()
        #expect(!session.isDirty && session.fileURL == copy)
        #expect(try DocumentIO.read(from: copy).document.artboards[0].name == "Copy")
    }

    @Test(arguments: [0, 1, 2]) func quitWaitsForExportsAndSaves(outputCount: Int) async throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let session = ShellTestSupport.session(ShellTestSupport.document().0)
        let file = dir.appendingPathComponent("Export.png")
        let save = dir.appendingPathComponent("Saved.vecta")
        let gate = DispatchSemaphore(value: 0)
        let task = DocumentActions.beginExport(session, format: .png, options: ExportOptions(), to: file,
                                                alerts: false) { _, _, _ in
            guard gate.wait(timeout: .now() + 10) == .success, outputCount > 0 else {
                throw IOError.writeFailed("Test failure")
            }
            return Array(repeating: Data([1, 2, 3]), count: outputCount)
        }
        #expect(DocumentActions.hasPendingWrites)
        if outputCount == 2 { DocumentActions.write(session, to: save, completion: nil) }
        var replies = [Bool]()
        let delegate = VectaAppDelegate()
        let decision = delegate.terminationDecision(sessions: { [session] }, review: { _, _ in .terminateCancel },
                                                     reply: { replies.append($0) })
        #expect(decision == .terminateLater && replies.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        gate.signal()
        let result = await task.value
        for _ in 0..<500 where replies.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(replies == [outputCount > 0])
        if outputCount == 0 {
            #expect(throws: (any Error).self) { try result.get() }
        } else {
            let outputs = try result.get()
            #expect(outputs.count == outputCount)
            for url in outputs { #expect(try Data(contentsOf: url) == Data([1, 2, 3])) }
        }
        if outputCount == 2 { #expect(FileManager.default.fileExists(atPath: save.path)) }
    }
}
