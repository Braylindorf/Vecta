import AppKit
import Testing
import VectaCore
import VectaIO
@testable import VectaUI

@MainActor @Suite struct SessionFileTests {
    @Test func saveAndReopenRoundTrip() async throws {
        ShellTestSupport.isolateRecents()
        let dir = try ShellTestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (doc, rect, _) = ShellTestSupport.document()
        let session = ShellTestSupport.session(doc)
        session.selection.set([rect.id])
        #expect(session.run(.delete))
        #expect(session.isDirty)

        let url = dir.appendingPathComponent("Round Trip.vecta")
        var finished: Bool?
        DocumentActions.write(session, to: url) { finished = $0 }
        #expect(session.shell.isSaving)
        await DocumentActions.waitForWrites()
        #expect(finished == true)
        #expect(!session.isDirty && !session.shell.isSaving)
        #expect(session.fileURL == url && session.displayName == "Round Trip")

        let reopened = try DocumentIO.read(from: url).document
        #expect(reopened.layers[0].children.map(\.id) == session.document.layers[0].children.map(\.id))
        #expect(reopened.artboards == session.document.artboards)
    }

    @Test func editsDuringASaveKeepTheDocumentDirty() async throws {
        ShellTestSupport.isolateRecents()
        let dir = try ShellTestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (doc, rect, ellipse) = ShellTestSupport.document()
        let session = ShellTestSupport.session(doc)
        session.selection.set([rect.id])
        session.run(.delete)
        let url = dir.appendingPathComponent("Busy.vecta")
        // A slow writer: the user keeps editing while it runs.
        DocumentActions.write(session, to: url, writer: { doc, url in
            Thread.sleep(forTimeInterval: 0.05)
            try DocumentIO.write(doc, to: url, format: .vecta)
        }, completion: nil)
        session.selection.set([ellipse.id])
        session.run(.delete)
        await DocumentActions.waitForWrites()
        #expect(session.isDirty, "the second delete happened after the snapshot was taken")
        // What's on disk is the state when Save was chosen: the ellipse is still there.
        let onDisk = try DocumentIO.read(from: url).document
        #expect(onDisk.node(ellipse.id) != nil)
        #expect(onDisk.node(rect.id) == nil)
        session.undo()
        #expect(!session.isDirty, "undoing back to the saved state is clean again")
    }

    @Test(arguments: [true, false])
    func onlyTheSameSessionCanReplaceItsQueuedSave(sameSession: Bool) async throws {
        ShellTestSupport.isolateRecents()
        let dir = try ShellTestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("Shared.vecta")
        let (doc, rect, _) = ShellTestSupport.document()
        let first = ShellTestSupport.session(doc)
        let second = sameSession ? first : ShellTestSupport.session(doc)
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        DocumentActions.write(first, to: url, writer: { doc, url in
            guard gate.wait(timeout: .now() + 10) == .success else { throw IOError.writeFailed("Timed out") }
            try DocumentIO.write(doc, to: url, format: .vecta)
        }, completion: nil)
        second.selection.set([rect.id])
        second.run(.delete)
        var accepted: Bool?
        DocumentActions.write(second, to: url) { accepted = $0 }
        gate.signal()
        await DocumentActions.waitForWrites()
        let onDisk = try DocumentIO.read(from: url).document
        #expect(accepted == sameSession)
        #expect(second.isDirty != sameSession)
        #expect((onDisk.node(rect.id) == nil) == sameSession)
    }

    @Test func revertReplacesTheDocumentAsOneUndoableStep() async throws {
        ShellTestSupport.isolateRecents()
        let dir = try ShellTestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (doc, rect, _) = ShellTestSupport.document()
        let url = dir.appendingPathComponent("Revert.vecta")
        try DocumentIO.write(doc, to: url, format: .vecta)
        let session = EditorSession(document: doc, name: "Revert", fileURL: url)
        session.selection.set([rect.id])
        session.run(.delete)
        #expect(DocumentActions.revertReason(session) == nil)
        await DocumentActions.revertNow(session, from: url)
        #expect(session.document.node(rect.id) != nil)
        #expect(!session.isDirty)
        #expect(session.undoName == "Revert")
        #expect(DocumentActions.revertReason(session) == "There are no unsaved changes.")
    }

    @Test func exportsOfSeveralArtboardsAreNumbered() {
        let url = URL(fileURLWithPath: "/tmp/Poster.png")
        #expect(DocumentActions.numberedURLs(for: url, count: 1) == [url])
        #expect(DocumentActions.numberedURLs(for: url, count: 3).map(\.lastPathComponent) == ["Poster-1.png", "Poster-2.png", "Poster-3.png"])
    }

    @Test func recentDocumentsAreUniqueNewestFirstAndBounded() {
        let d = ShellTestSupport.defaults()
        let recents = RecentDocuments(defaults: d, mirrorsToSystem: false)
        for i in 0..<(RecentDocuments.limit + 3) { recents.add(URL(fileURLWithPath: "/tmp/\(i).vecta")) }
        recents.add(URL(fileURLWithPath: "/tmp/5.vecta"))
        #expect(recents.urls.count == RecentDocuments.limit)
        #expect(recents.urls.first?.lastPathComponent == "5.vecta")
        #expect(recents.urls.filter { $0.lastPathComponent == "5.vecta" }.count == 1)
        // Persisted and read back.
        #expect(RecentDocuments(defaults: d, mirrorsToSystem: false).urls == recents.urls)
        recents.remove(URL(fileURLWithPath: "/tmp/5.vecta"))
        #expect(!recents.urls.contains { $0.lastPathComponent == "5.vecta" })
    }

    @Test func placingArtworkCentresItAndSelectsItAsOneStep() throws {
        let (doc, _, _) = ShellTestSupport.document()
        let session = ShellTestSupport.session(doc)
        let png = try #require(Self.pngData())
        let artwork = try ImportedArtwork.image(png, name: "Swatch")
        let ids = session.insert(artwork, mode: .centered(CGPoint(x: 200, y: 150)), actionName: "Place")
        #expect(ids.count == 1)
        let node = try #require(session.document.node(ids[0]))
        #expect(node.image != nil && node.name == "Swatch")
        #expect(abs(node.geometryBounds.midX - 200) < 0.001 && abs(node.geometryBounds.midY - 150) < 0.001)
        #expect(session.selection.nodes == ids)
        #expect(session.undoName == "Place")
        #expect(!session.document.assets.isEmpty)
        session.undo()
        #expect(session.document.node(ids[0]) == nil)
    }

    static func pngData() -> Data? {
        guard let ctx = CGContext(data: nil, width: 4, height: 2, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 2))
        guard let image = ctx.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }
}
