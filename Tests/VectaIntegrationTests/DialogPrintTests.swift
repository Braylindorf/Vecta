import Foundation
import Testing
import VectaCore
import VectaIO
import VectaTools
@testable import VectaUI

@MainActor @Suite struct DialogPrintTests {
    @Test func printPresetsBuildAnInkPaletteThroughTheChosenProfile() throws {
        var settings = NewDocumentSettings()
        settings.apply(.letter)
        let profile = try alternatePressProfile()
        settings.colorSettings.cmykProfile = profile
        settings.colorSettings.rgbProfile = ColorProfile(.displayP3)
        let document = try #require(settings.document())
        #expect(document.colorSettings.mode == .cmyk)
        #expect(document.colorSettings.cmykProfile == profile)
        #expect(document.colorSettings.rgbProfile == ColorProfile(.displayP3))
        #expect(document.swatches.first?.paint.solidColor?.inks == .cmyk(c: 0, m: 0, y: 0, k: 0))
        #expect(document.swatches[1].paint.solidColor?.inks == .cmyk(c: 0, m: 0, y: 0, k: 1))
        #expect(document.swatches.contains { $0.name.contains("Registration") && $0.paint.solidColor?.totalInkCoverage == 4 })
        let engine = try ColorEngine(document: document)
        for swatch in document.swatches {
            let color = try #require(swatch.paint.solidColor)
            #expect(color.inks != nil)
            #expect(try engine.refreshed(color) == color)
        }
        settings.apply(.hd)
        #expect(settings.document()?.colorSettings.mode == .rgb)
        #expect(settings.document()?.swatches.allSatisfy { $0.paint.solidColor?.inks == nil } == true)
    }

    @Test func convertAssignAndConvertProfileAreIndependentlyUndoable() throws {
        let (session, _) = makePanelSession()
        let rgb = session.document
        #expect(session.convertColorMode(to: .cmyk))
        #expect(session.history.entries.count == 2)
        let converted = session.document
        #expect(converted.colorSettings.mode == .cmyk)
        #expect(converted.swatches.allSatisfy { $0.paint.solidColor?.inks != nil })
        session.undo()
        #expect(session.document == rgb)
        session.redo()
        #expect(session.document == converted)

        var settings = converted.colorSettings
        settings.rgbProfile = ColorProfile(.displayP3)
        #expect(session.assignColorSettings(settings))
        let assigned = session.document
        #expect(session.history.entries.count == 3)
        let before = converted.swatches.compactMap(\.paint.solidColor)
        let after = assigned.swatches.compactMap(\.paint.solidColor)
        #expect(before.map(\.inks) == after.map(\.inks))
        #expect(before != after)
        session.undo()
        #expect(session.document == converted)
        session.redo()
        #expect(session.document == assigned)

        let engine = try ColorEngine(document: assigned)
        let black = try engine.grayInk(1)
        let recipe = try engine.cmyk(cyan: 0.3, magenta: 0.5, yellow: 0.2, black: 0.1)
        let cyan = try engine.cmyk(cyan: 0.6, magenta: 0, yellow: 0, black: 0)
        var printDocument = assigned
        printDocument.swatches = [black, recipe, cyan].map { Swatch(name: "Ink", paint: .solid($0)) }
        let pressSession = EditorSession(document: printDocument)
        let profile = try alternatePressProfile()
        #expect(pressSession.convertPanelProfile(profile, model: .cmyk, intent: .relativeColorimetric,
                                                 blackPointCompensation: true, preserving: [.blackOnly, .purePrimaries]))
        #expect(pressSession.history.entries.count == 2)
        let printed = pressSession.document
        #expect(printed.colorSettings.cmykProfile == profile)
        let inks = printed.swatches.compactMap(\.paint.solidColor)
        #expect(inks[0].inks == black.inks && inks[2].inks == cyan.inks)
        #expect(inks[1].inks != recipe.inks)
        let nextEngine = try ColorEngine(document: printed)
        #expect(try engine.lab(recipe).distance(to: nextEngine.lab(inks[1])) < 5)
        pressSession.undo()
        #expect(pressSession.document == printDocument)
        pressSession.redo()
        #expect(pressSession.document == printed)
        #expect(pressSession.convertColorMode(to: .rgb))
        #expect(pressSession.history.entries.count == 3)
        #expect(pressSession.document.swatches.allSatisfy { $0.paint.solidColor?.inks == nil })
        pressSession.undo()
        #expect(pressSession.document == printed)
    }

    @Test func exportBindsOnlyTheColorOptionsSupportedByEachFormat() throws {
        let (session, _) = makePanelSession()
        for format in [DocumentFormat.pdf, .jpeg, .tiff, .png, .svg] {
            var settings = ExportDialogSettings.defaults(for: format, mode: .cmyk)
            let defaults = try #require(settings.options(in: session.document, selection: .empty, format: format))
            #expect(defaults.includeOutputIntent == (format == .pdf))
            #expect(defaults.colorConversion == ([.jpeg, .tiff].contains(format) ? .toCMYK : .preserve))
            settings.colorConversion = .toRGB
            settings.embedProfiles = false
            settings.includeOutputIntent = true
            settings.bitsPerComponent = 16
            let options = try #require(settings.options(in: session.document, selection: .empty, format: format))
            let supportsColor = [.pdf, .jpeg, .tiff].contains(format)
            #expect(options.colorConversion == (supportsColor ? .toRGB : .preserve))
            #expect(options.embedProfiles != supportsColor)
            #expect(options.includeOutputIntent == (format == .pdf))
            #expect(options.bitsPerComponent == (format == .tiff ? 16 : 8))
        }
    }

    @Test func anchoredShapeAndRotateUseThePointAndRecordOneStepEach() throws {
        let (session, existing) = makePanelSession()
        let anchor = CGPoint(x: 120, y: 220)
        #expect(session.requestOptions(for: .polygon, at: anchor))
        #expect(session.dialog == .polygonOptions)
        let options = session.options
        let size = ShapeDialogSize(radius: 48, width: 81, height: 93)
        #expect(session.createPanelShape(kind: .polygon, size: size, options: options, at: anchor))
        let id = try #require(session.selection.nodes.first)
        #expect(id != existing)
        #expect(session.document.node(id)?.pathContent?.liveShape
                == .polygon(center: anchor, radius: 48, sides: options.polygonSides, rotation: 0))
        #expect(session.history.entries.count == 2)
        session.undo()
        #expect(session.document.node(id) == nil)
        #expect(size.shape(kind: .roundedRectangle, at: anchor, options: options)?.path.bounds
                == CGRect(origin: anchor, size: CGSize(width: 81, height: 93)))
        #expect(size.shape(kind: .star, at: anchor, options: options)
                == .star(center: anchor, outerRadius: 48, innerRadius: 48 * options.starInnerRatio, points: options.starPoints, rotation: 0))

        session.selection.set([existing])
        #expect(session.requestOptions(for: .rotate, at: .zero))
        let values = CommandDialogValues(angle: 90)
        let command = values.command(for: .rotate, pivot: session.dialogAnchor)
        let before = try #require(session.document.node(existing)?.geometryBounds)
        let preview = CommandDialogPreview()
        preview.open(session, countAnchors: false)
        preview.update(session, command: command, enabled: true)
        let rotated = try #require(session.document.node(existing)?.geometryBounds)
        #expect(abs(rotated.center.x + before.center.y) < 0.00001)
        #expect(abs(rotated.center.y - before.center.x) < 0.00001)
        preview.apply(session, command: command)
        #expect(session.history.entries.count == 2)
        #expect(session.document.node(existing)?.geometryBounds == rotated)
    }

    /// Perturb a single output-table entry to prevent ColorSync short-circuiting an identical profile.
    private func alternatePressProfile() throws -> ColorProfile {
        var bytes = try ColorProfile.genericCMYK.resolved().data
        func u32(_ at: Int) -> Int {
            bytes[at..<(at + 4)].reduce(0) { $0 << 8 | Int($1) }
        }
        let tags = u32(128)
        for index in 84..<100 { bytes[index] = 0 }
        for tag in 0..<tags {
            let entry = 132 + tag * 12
            if String(decoding: bytes[entry..<(entry + 4)], as: UTF8.self) == "B2A1" {
                let end = u32(entry + 4) + u32(entry + 8)
                bytes[end - 1] ^= 1
            }
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".icc")
        defer { try? FileManager.default.removeItem(at: url) }
        try bytes.write(to: url)
        return try ColorProfile.load(contentsOf: url, as: .cmyk)
    }
}
