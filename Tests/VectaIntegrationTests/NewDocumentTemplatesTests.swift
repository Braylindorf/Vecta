import AppKit
import Foundation
import SwiftUI
import Testing
import VectaCore
@testable import VectaUI

@MainActor @Suite struct NewDocumentTemplatesTests {
    @Test func builtInTemplatesUseTheirTradeUnitsAndColorModes() throws {
        func find(_ c: TemplateCategory, _ name: String) -> DocumentTemplate? {
            c.builtIns.first { $0.name == name }
        }
        let letter = try #require(find(.print, "Letter"))
        #expect(letter.units == .inches)
        #expect(letter.width == 612 && letter.height == 792)
        #expect(letter.sizeSummary == "8.5 × 11 in")
        #expect(letter.colorSettings.mode == .cmyk)
        #expect(TemplateCategory.print.builtIns.first?.name == "Letter")

        let card = try #require(find(.print, "Business Card"))
        #expect(card.sizeSummary == "3.5 × 2 in")
        #expect(card.width == 252 && card.height == 144)

        let a4 = try #require(find(.print, "A4"))
        #expect(a4.units == .millimeters)
        #expect(a4.sizeSummary == "210 × 297 mm")
        #expect(a4.colorSettings.mode == .cmyk)

        for category in [TemplateCategory.web, .social, .mobile, .video] {
            #expect(!category.builtIns.isEmpty)
            for template in category.builtIns {
                #expect(template.units == .pixels, "\(category.title) ▸ \(template.name)")
                #expect(template.colorSettings.mode == .rgb, "\(category.title) ▸ \(template.name)")
            }
        }
        #expect(find(.art, "Comic Page (Bleed)")?.sizeSummary == "6.875 × 10.438 in")
        #expect(find(.art, "Comic Page (Bleed)")?.colorSettings.mode == .cmyk)
        #expect(find(.art, "App Icon")?.sizeSummary == "1024 × 1024 px")
    }

    @Test func summaryAndMatchingReflectSizeArtboardsAndColorSettings() throws {
        let a4 = try #require(TemplateCategory.print.builtIns.first { $0.name == "A4" })
        var settings = NewDocumentSettings()
        settings.apply(a4, saved: false)
        #expect(settings.units == .millimeters)
        #expect(settings.colorSettings.mode == .cmyk)
        #expect(NewDocumentSummary.matches(settings.template, a4, everySetting: false))

        // Viewing the same dimensions in another unit still matches a built-in template.
        settings.units = .inches
        #expect(NewDocumentSummary.matches(settings.template, a4, everySetting: false))

        // Editing the size leaves the template.
        settings.width += 1
        #expect(!NewDocumentSummary.matches(settings.template, a4, everySetting: false))

        // Saved templates require every setting (artboards, layout, spacing, color settings) to match.
        var saved = a4
        saved.artboardCount = 4
        saved.artboardLayout = .grid
        saved.artboardSpacing = 36
        saved.colorSettings.rgbProfile = ColorProfile(.displayP3)

        var same = NewDocumentSettings()
        same.apply(saved, saved: true)
        #expect(NewDocumentSummary.matches(same.template, saved, everySetting: true))
        let summary = NewDocumentSummary(same.template)
        #expect(summary.text.contains("210 × 297 mm"))
        #expect(summary.text.contains("4 artboards (Grid)"))
        #expect(summary.text.contains("CMYK"))

        same.spacing = 20
        #expect(!NewDocumentSummary.matches(same.template, saved, everySetting: true))
        same.spacing = 36
        same.colorSettings.rgbProfile = .sRGB
        #expect(!NewDocumentSummary.matches(same.template, saved, everySetting: true))
    }

    @Test func savedTemplatesPersistRenameRemoveAndSkipCorruptEntries() throws {
        let store = ShellTestSupport.defaults()
        let library = DocumentTemplates(defaults: store)
        #expect(library.saved.isEmpty)

        var flyer = DocumentTemplate.sized("  Flyer  ", 5.5, 8.5, .inches, mode: .cmyk)
        flyer.artboardCount = 2
        flyer.artboardLayout = .column
        flyer.artboardSpacing = 24
        let added = library.add(flyer)
        #expect(added.name == "Flyer")

        let reloaded = DocumentTemplates(defaults: store)
        let back = try #require(reloaded.saved.first)
        #expect(back.id == added.id)
        #expect(back.units == .inches && back.sizeSummary == "5.5 × 8.5 in")
        #expect(back.artboardCount == 2 && back.artboardLayout == .column && back.artboardSpacing == 24)
        #expect(back.colorSettings.mode == .cmyk)

        reloaded.rename(added.id, to: "   ")
        #expect(reloaded.saved.first?.name == "Flyer")
        reloaded.rename(added.id, to: "Half-Letter Flyer")
        #expect(DocumentTemplates(defaults: store).saved.first?.name == "Half-Letter Flyer")

        reloaded.remove(added.id)
        #expect(DocumentTemplates(defaults: store).saved.isEmpty)

        // Lossy decoding drops corrupt entries without losing valid ones.
        let json = """
        [
          {"name":"Good","width":612,"height":792,"units":"inches"},
          {"name":"Broken","width":"not a number","height":100},
          {"name":"Negative","width":-50,"height":100},
          {"name":"Poster","width":1296,"height":1728,"units":"inches","artboardCount":3}
        ]
        """
        let decoded = DocumentTemplates.decode(Data(json.utf8))
        #expect(decoded.map(\.name) == ["Good", "Poster"])
        #expect(decoded[1].artboardCount == 3)
    }

    @Test func recentDocumentsRestoreAfterClear() {
        let store = ShellTestSupport.defaults()
        let recents = RecentDocuments(defaults: store, mirrorsToSystem: false)
        let a = URL(fileURLWithPath: "/tmp/a.vecta")
        let b = URL(fileURLWithPath: "/tmp/b.vecta")
        recents.add(a)
        recents.add(b)
        let snapshot = recents.urls
        #expect(snapshot == [b, a])
        recents.clear()
        #expect(recents.urls.isEmpty)
        recents.restore(snapshot)
        #expect(recents.urls == [b, a])
    }

    @Test func newDocumentGalleryLaysOutForPrintAndSavedTemplates() throws {
        let letter = try #require(TemplateCategory.print.builtIns.first { $0.name == "Letter" })
        var saved = DocumentTemplate.sized("Brochure", 8.5, 11, .inches, mode: .cmyk)
        saved.artboardCount = 4
        saved.artboardLayout = .grid
        saved.artboardSpacing = 36

        let savedStore = MemorySettingsStore()
        let savedLibrary = DocumentTemplates(defaults: savedStore)
        savedLibrary.add(saved)
        for (label, template, isSaved, category, library) in [
            ("print-letter", letter, false, TemplateCategory.print, DocumentTemplates(defaults: MemorySettingsStore())),
            ("saved-brochure", saved, true, TemplateCategory.saved, savedLibrary),
        ] {
            for appearanceName in [NSAppearance.Name.aqua, .darkAqua] {
                let appearance = try #require(NSAppearance(named: appearanceName))
                let dark = appearanceName == .darkAqua
                let view = NewDocumentView(startingTemplate: template, startingTemplateIsSaved: isSaved,
                                           startingCategory: category, templates: library, defaults: MemorySettingsStore(),
                                           onCreate: { _, _ in }, onCancel: {})
                    .environment(\.colorScheme, dark ? .dark : .light)
                    .frame(width: NewDocumentView.size.width, height: NewDocumentView.size.height)
                let host = NSHostingView(rootView: view)
                host.appearance = appearance
                host.frame = CGRect(origin: .zero, size: NewDocumentView.size)
                host.layoutSubtreeIfNeeded()
                #expect(host.fittingSize == NewDocumentView.size)
                let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                #expect(bitmap.pixelsWide > 0 && bitmap.pixelsHigh > 0)
                if let directory = ProcessInfo.processInfo.environment["VECTA_PANEL_SNAPSHOTS"] {
                    let url = URL(fileURLWithPath: directory)
                        .appendingPathComponent("new-document-\(label)-\(dark ? "dark" : "light").png")
                    let data = try #require(bitmap.representation(using: .png, properties: [:]))
                    try data.write(to: url)
                }
            }
        }
    }
}
