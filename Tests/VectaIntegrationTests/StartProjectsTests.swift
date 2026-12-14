// Start window ▸ Projects: the library's naming, folders, moves, drops and storage, and the Start window
// showing Recent and a project in both layouts and appearances. Set VECTA_PANEL_SNAPSHOTS=<dir> to write the
// windows as PNGs.
import AppKit
import SwiftUI
import Testing
@testable import VectaUI

@MainActor @Suite struct StartProjectsTests {
    @Test func testsKeepTheSharedLibraryInMemory() {
        #expect(ProjectLibrary.shared.storeURL == nil)
    }

    @Test func namesStayUniqueLikeFinder() {
        let library = ProjectLibrary(storeURL: nil)
        let a = library.createProject()
        let b = library.createProject()
        #expect(a.name == "Untitled Project")
        #expect(b.name == "Untitled Project 2")
        library.renameProject(b.id, to: "  untitled project  ")
        #expect(library.project(b.id)?.name == "untitled project 2")
        library.renameProject(a.id, to: "   ")
        #expect(library.project(a.id)?.name == "Untitled Project")
        let p10 = library.createProject(named: "Project 10")
        let p9 = library.createProject(named: "Project 9")
        #expect(library.sortedProjects.map(\.id).firstIndex(of: p9.id)! < library.sortedProjects.map(\.id).firstIndex(of: p10.id)!)
    }

    @Test func foldersNestMoveAndDeleteWithTheirContents() throws {
        let library = ProjectLibrary(storeURL: nil)
        let p = library.createProject(named: "Campaign")
        let other = library.createProject(named: "Archive")
        let root = ProjectLocation(projectID: p.id, folderID: nil)
        let drafts = try #require(library.createFolder(named: "Drafts", in: root))
        let round1 = try #require(library.createFolder(named: "Round 1", in: ProjectLocation(projectID: p.id, folderID: drafts.id)))
        let inRound1 = ProjectLocation(projectID: p.id, folderID: round1.id)
        let file = try #require(library.add([URL(fileURLWithPath: "/tmp/vecta-missing-\(UUID().uuidString).vecta")], to: inRound1).first)
        #expect(library.missing.contains(file.id))
        #expect(library.ancestry(of: round1.id).map(\.name) == ["Drafts", "Round 1"])
        #expect(library.folderTree(project: p.id).map(\.depth) == [0, 1])

        // A folder can't go inside itself.
        #expect(!library.moveFolder(drafts.id, to: inRound1))
        // Moving to another project takes everything inside along.
        #expect(library.moveFolder(drafts.id, to: ProjectLocation(projectID: other.id, folderID: nil)))
        #expect(library.folder(round1.id)?.projectID == other.id)
        #expect(library.file(file.id)?.projectID == other.id)
        #expect(library.fileCount(project: p.id) == 0)

        library.deleteFolder(drafts.id)
        #expect(library.folders.isEmpty)
        #expect(library.files.isEmpty)
        #expect(library.missing.isEmpty)
    }

    @Test func addingTheSameDocumentTwiceMovesItInsteadOfDuplicating() throws {
        let library = ProjectLibrary(storeURL: nil)
        let p = library.createProject()
        let root = ProjectLocation(projectID: p.id, folderID: nil)
        let folder = try #require(library.createFolder(in: root))
        let url = URL(fileURLWithPath: "/tmp/vecta-doc-\(UUID().uuidString).svg")
        library.add([url], to: root)
        library.add([url], to: ProjectLocation(projectID: p.id, folderID: folder.id))
        #expect(library.files.count == 1)
        #expect(library.files.first?.folderID == folder.id)
    }

    @Test func dropsAddRecentsAndMoveItems() throws {
        let library = ProjectLibrary(storeURL: nil)
        let p = library.createProject()
        let root = ProjectLocation(projectID: p.id, folderID: nil)
        let folder = try #require(library.createFolder(in: root))
        let url = URL(fileURLWithPath: "/tmp/vecta-recent-\(UUID().uuidString).pdf")
        #expect(library.accept([.recent(url)], at: root))
        let file = try #require(library.files.first)
        #expect(library.accept([.file(file.id)], at: ProjectLocation(projectID: p.id, folderID: folder.id)))
        #expect(library.file(file.id)?.folderID == folder.id)
        // Dropping where it already is changes nothing.
        #expect(!library.accept([.file(file.id)], at: ProjectLocation(projectID: p.id, folderID: folder.id)))
    }

    @Test func dragPayloadsRoundTripAndRejectForeignText() {
        let id = UUID()
        for item in [StartDragItem.recent(URL(fileURLWithPath: "/Art/Logo.vecta")), .file(id), .folder(id)] {
            #expect(StartDragItem(payload: item.payload) == item)
        }
        #expect(StartDragItem(payload: "chroma.start/file/\(id.uuidString)") == nil)
        #expect(StartDragItem(payload: "vecta.start/recent/relative/path") == nil)
        #expect(StartDragItem(payload: "vecta.start/folder/not-a-uuid") == nil)
    }

    @Test func libraryPersistsAndSetsAnUnreadableStoreAside() throws {
        let dir = try ShellTestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = dir.appendingPathComponent("Projects.json")
        let first = ProjectLibrary(storeURL: store)
        let p = first.createProject(named: "Kept")
        first.createFolder(named: "Inside", in: ProjectLocation(projectID: p.id, folderID: nil))
        let reread = ProjectLibrary(storeURL: store)
        #expect(reread.projects.map(\.name) == ["Kept"])
        #expect(reread.folders.map(\.name) == ["Inside"])
        #expect(reread.storageProblem == nil)

        try Data("not json".utf8).write(to: store)
        let broken = ProjectLibrary(storeURL: store)
        #expect(broken.projects.isEmpty)
        #expect(broken.storageProblem?.hasPrefix("Vecta couldn't read your projects") == true)
        let aside = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.contains("unreadable") }
        #expect(aside.count == 1)
    }

    @Test func startWindowShowsRecentAndProjectsInBothAppearances() throws {
        ShellTestSupport.isolateRecents()
        let saved = ProjectLibrary.shared
        defer { ProjectLibrary.shared = saved }
        let library = ProjectLibrary(storeURL: nil)
        ProjectLibrary.shared = library
        let campaign = library.createProject(named: "Spring Campaign")
        library.createProject(named: "Brand Refresh")
        let root = ProjectLocation(projectID: campaign.id, folderID: nil)
        library.createFolder(named: "Drafts", in: root)
        library.add([URL(fileURLWithPath: "/tmp/vecta-snapshot-\(UUID().uuidString)/Poster.vecta")], to: root)

        let cases: [(String, String, String)] = [
            ("start-recent", "recent", "grid"),
            ("start-project", campaign.id.uuidString, "grid"),
            ("start-project-list", campaign.id.uuidString, "list"),
        ]
        for (name, selection, layout) in cases {
            for appearanceName in [NSAppearance.Name.aqua, .darkAqua] {
                let defaults = MemorySettingsStore()
                defaults.set(selection, forKey: "vecta.start.selection")
                defaults.set(layout, forKey: "vecta.start.recentsLayout")
                let dark = appearanceName == .darkAqua
                let host = NSHostingView(rootView: StartView(defaults: defaults).environment(AppModel())
                    .environment(\.colorScheme, dark ? .dark : .light)
                    .frame(width: StartLayout.size.width, height: StartLayout.size.height))
                host.appearance = NSAppearance(named: appearanceName)
                host.frame = CGRect(origin: .zero, size: StartLayout.size)
                host.layoutSubtreeIfNeeded()
                #expect(host.fittingSize == StartLayout.size)
                let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                if let out = ProcessInfo.processInfo.environment["VECTA_PANEL_SNAPSHOTS"] {
                    let url = URL(fileURLWithPath: out).appendingPathComponent("\(name)-\(dark ? "dark" : "light").png")
                    try #require(bitmap.representation(using: .png, properties: [:])).write(to: url)
                }
            }
        }
    }
}
