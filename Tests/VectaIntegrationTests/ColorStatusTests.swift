import AppKit
import PrismColorCore
import SwiftUI
import Testing
import VectaCore
import VectaRender
@testable import VectaUI

/// Conversion status wording, canvas status, and the display colours panels paint for working-space colours.
@MainActor @Suite(.serialized) struct ColorStatusTests {
    // MARK: Profiles

    /// Wide primaries with a pure 1.8 gamma: the engine evaluates it, but the system's tag does not draw it the
    /// same way, so the canvas converts it.
    static func wideProfile() throws -> ColorProfile {
        let encoding = try RGBEncoding(red: .init(0.71, 0.29), green: .init(0.17, 0.79), blue: .init(0.13, 0.04),
                                       tone: GrayEncoding(transfer: .gamma(1.8)))
        return try ColorProfile.validated(iccData: ICCWriter.rgb(encoding, description: "Wide status RGB", copyright: "").bytes,
                                          as: .rgb)
    }

    /// sRGB primaries and curve plus an 8-bit lookup (`mft1`) towards PCS XYZ, an encoding ICC leaves undefined.
    /// The engine does not evaluate that table and hands device → PCS conversions to the system; PCS → device
    /// still uses the matrix, so separations fall back while ink previews stay on the engine.
    static func lookupProfile() throws -> ColorProfile {
        let srgb = try RGBEncoding(red: .init(0.64, 0.33), green: .init(0.30, 0.60), blue: .init(0.15, 0.06),
                                   tone: GrayEncoding(transfer: .gamma(2.2)))
        let base = try ICCWriter.rgb(srgb, description: "Lookup status RGB", copyright: "").bytes
        return try ColorProfile.validated(iccData: adding("A2B0", lut8(), to: base), as: .rgb)
    }

    private static func lut8() -> [UInt8] {
        var tag = Array("mft1".utf8) + [0, 0, 0, 0, 3, 3, 2, 0]
        for row in 0..<3 { for column in 0..<3 { tag += bigEndian(row == column ? 0x10000 : 0) } }
        for _ in 0..<3 { tag += (0...255).map { UInt8($0) } }
        for i in 0..<8 { // corners of the grid, D50 white at full input
            let r = i >> 2 & 1, g = i >> 1 & 1, b = i & 1
            tag += [UInt8(min(255, r * 112 + g * 98 + b * 37)), UInt8(min(255, r * 57 + g * 183 + b * 15)),
                    UInt8(min(255, r * 4 + g * 25 + b * 182))]
        }
        for _ in 0..<3 { tag += (0...255).map { UInt8($0) } }
        return tag
    }

    private static func bigEndian(_ v: Int) -> [UInt8] { [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: v >> $0) } }

    /// The profile with one more tag, laid out afresh (profile ID cleared).
    private static func adding(_ signature: String, _ payload: [UInt8], to icc: Data) -> Data {
        let bytes = [UInt8](icc)
        func u32(_ o: Int) -> Int { bytes[o..<o + 4].reduce(0) { $0 << 8 | Int($1) } }
        var tags: [(String, [UInt8])] = (0..<u32(128)).map { i in
            let entry = 132 + 12 * i, offset = u32(entry + 4)
            return (String(decoding: bytes[entry..<entry + 4], as: UTF8.self), Array(bytes[offset..<offset + u32(entry + 8)]))
        }
        tags.append((signature, payload))
        let start = 132 + 12 * tags.count
        var table = bigEndian(tags.count), body: [UInt8] = []
        for (tag, data) in tags {
            while body.count % 4 != 0 { body.append(0) }
            table += Array(tag.utf8) + bigEndian(start + body.count) + bigEndian(data.count)
            body += data
        }
        while body.count % 4 != 0 { body.append(0) }
        var out = Array(bytes[0..<128]) + table + body
        out.replaceSubrange(0..<4, with: bigEndian(out.count))
        out.replaceSubrange(84..<100, with: [UInt8](repeating: 0, count: 16))
        return Data(out)
    }

    // MARK: Document Color status

    @Test func systemProfilesConvertOnTheEngine() throws {
        for profile in [ColorProfile.sRGB, .displayP3, .adobeRGB] {
            for mode in [DocumentColorMode.rgb, .cmyk] {
                let settings = ColorSettings(mode: mode, rgbProfile: profile)
                let line = try #require(ConversionStatus.line(for: settings))
                #expect(line == ColorStatusLine(label: "Conversions", value: "Vecta engine",
                                                help: "Separations and ink previews are calculated by Vecta’s color engine."))
                #expect(try ColorEngine(settings: settings).routes.allSatisfy { $0.systemReason == nil })
            }
        }
    }

    @Test func aProfileTheEngineCannotReadNamesTheFallback() throws {
        var settings = ColorSettings(rgbProfile: try Self.lookupProfile())
        // Compensation measures the RGB profile's black through the same table, so both conversions fall back.
        let both = try ColorEngine(settings: settings).routes
        let reason = try #require(both.first?.systemReason)
        #expect(!reason.isEmpty && both.allSatisfy { $0.systemReason == reason })
        let line = try #require(ConversionStatus.line(for: settings))
        #expect(line.label == "Conversions" && line.value == "System color management")
        #expect(line.help == "Separations and ink previews are calculated by macOS color management."
                + " Vecta’s engine can’t read part of a profile here (\(reason)).")
        // Without compensation, ink previews only use the matrix and stay on the engine.
        settings.blackPointCompensation = false
        let routes = try ColorEngine(settings: settings).routes
        #expect(routes.first { $0.operation == .separation }?.systemReason == reason)
        #expect(routes.first { $0.operation == .preview }?.systemReason == nil)
        let separations = try #require(ConversionStatus.line(for: settings))
        #expect(separations.label == "Separations" && separations.value == "System color management")
        #expect(separations.help == "RGB colors are separated into inks by macOS color management."
                + " Vecta’s engine can’t read part of a profile here (\(reason)). Ink previews use Vecta’s color engine.")
        // The canvas cannot convert it on the engine either.
        let resolved = try settings.rgbProfile.resolved(as: .rgb)
        #expect(!resolved.taggedPresentation.equivalent)
        #expect(try resolved.displayConversion().route == .colorSyncFallback(reason: reason))
    }

    @Test func statusWordingForEveryRoute() throws {
        let both = ColorStatusText.conversions([(.separation, "Tag A"), (.preview, "Tag B")])
        #expect(both.label == "Conversions" && both.value == "System color management")
        #expect(both.help == "Separations and ink previews are calculated by macOS color management."
                + " Vecta’s engine can’t read part of a profile here (Tag A; Tag B).")
        let previews = ColorStatusText.conversions([(.separation, nil), (.preview, "")])
        #expect(previews == ColorStatusLine(label: "Ink Previews", value: "System color management",
                                            help: "Ink previews are calculated by macOS color management."
                                                + " Separations use Vecta’s color engine."))
        #expect(ColorStatusText.canvas(.standard) == nil)
        #expect(ColorStatusText.canvas(.engineWithoutGPU(reason: "r"))?.value == "Vecta engine, slower drawing")
        #expect(ColorStatusText.canvas(.system(reason: "r"))?.value == "System color management")
        #expect(ColorStatusText.proof(.idle) == nil)
        #expect(ColorStatusText.proof(.preparing)?.text == "Preparing proof…")
        #expect(ColorStatusText.proof(.failed(reason: "no GPU"))?.text == "Proof Colors couldn’t be shown.")
        #expect(ColorStatusText.proof(.failed(reason: "no GPU"))?.help == "no GPU")
    }

    @Test func canvasStatusFollowsTheRendererRoute() {
        #expect(CanvasColorStatus(route: .tagged, proof: .ready) == CanvasColorStatus())
        #expect(CanvasColorStatus(route: .ownedMetal, proof: .off) == CanvasColorStatus())
        #expect(CanvasColorStatus(route: nil, proof: .preparingImages).proof == .preparing)
        #expect(CanvasColorStatus(route: .ownedCPU(reason: "a"), proof: .preparing).display == .engineWithoutGPU(reason: "a"))
        let failed = CanvasColorStatus(route: .colorSyncFallback(reason: "b"), proof: .failed("c"))
        #expect(failed.display == .system(reason: "b") && failed.proof == .failed(reason: "c"))
    }

    @Test func documentColorShowsTheStatusRowsInBothAppearances() throws {
        let (session, _) = makePanelSession()
        var document = session.document
        document.colorSettings.rgbProfile = try Self.lookupProfile()
        let fallback = EditorSession(document: document)
        fallback.shell.canvasColor.display = .system(reason: "A2B0 tag type")
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = try #require(NSAppearance(named: name))
            for (label, subject) in [("engine", session), ("fallback", fallback)] {
                try snapshot(DialogContent(request: .documentSetup, close: {}, export: { _, _ in }).environment(subject),
                             appearance: appearance, name: "document-color-\(label)")
            }
        }
    }

    // MARK: Display colours

    @Test func systemSpacesKeepTheirTaggedColours() throws {
        let colors = [RGBAColor(r: 0.2, g: 0.5, b: 0.9, a: 0.75), .white, .black, RGBAColor(r: 1, g: 0, b: 0.02)]
        for profile in [ColorProfile.sRGB, .displayP3, .adobeRGB] {
            let resolved = try profile.resolved(as: .rgb)
            #expect(resolved.managedDisplay == nil)
            for color in colors {
                let tagged = CGColor(colorSpace: resolved.colorSpace, components: [color.r, color.g, color.b, color.a])
                let shown = try #require(resolved.displayColor(color))
                #expect(shown == tagged, "\(profile.name) \(color)")
                #expect(shown.colorSpace == resolved.colorSpace && shown.components == [color.r, color.g, color.b, color.a])
            }
        }
    }

    @Test func managedSpacesPaintTheEnginesDisplayColour() throws {
        let resolved = try Self.wideProfile().resolved(as: .rgb)
        let display = try #require(resolved.managedDisplay)
        let conversion = try resolved.displayConversion()
        let linear = try #require(CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3))
        func decode(_ v: Float) -> Double {
            let u = Double(abs(v))
            return copysign(u <= 0.04045 ? u / 12.92 : pow((u + 0.055) / 1.055, 2.4), Double(v))
        }
        // In Display P3 gamut: the engine's own float conversion, within a quarter of an 8-bit step.
        var worst = 0.0
        for color in [RGBAColor(r: 0.9, g: 0.8, b: 0.1), RGBAColor(r: 0.05, g: 0.05, b: 0.05), .white,
                      RGBAColor(r: 0.5, g: 0.5, b: 0.5, a: 0.75), RGBAColor(r: 0.3, g: 0.6, b: 0.4)] {
            let shown = try #require(resolved.displayColor(color))
            #expect(shown.colorSpace == linear)
            let expected = try conversion.convert([Float(color.r), Float(color.g), Float(color.b)]).map(decode)
            let components = try #require(shown.components).map(Double.init)
            for c in 0..<3 { worst = max(worst, abs(components[c] - expected[c])) }
            #expect(components[3] == color.a)
            #expect(display.color(color) == shown, "cached colour is stable")
        }
        #expect(worst < 0.001, "worst linear difference \(worst)")
        // Outside Display P3 the value survives, as on the canvas; clipped, it is the engine's clipped result.
        let blue = RGBAColor(r: 0.2, g: 0.5, b: 0.9)
        let shown = try #require(resolved.displayColor(blue)?.components).map(Double.init)
        let clipped = try conversion.convert([0.2, 0.5, 0.9]).map(decode)
        #expect(shown[0] < -0.01)
        #expect((0..<3).allSatisfy { abs(min(max(shown[$0], 0), 1) - clipped[$0]) < 0.001 })
    }

    @Test func managedThumbnailsConvertTheirPixels() throws {
        let resolved = try Self.wideProfile().resolved(as: .rgb)
        let display = try #require(resolved.managedDisplay)
        let context = try #require(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
                                             space: resolved.colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(colorSpace: resolved.colorSpace, components: [0.2, 0.6, 0.4, 1])!)
        context.fill(CGRect(x: 0, y: 0, width: 2, height: 4))
        let image = try #require(context.makeImage())
        let converted = try #require(display.image(image))
        #expect(converted.colorSpace?.name == CGColorSpace.extendedLinearDisplayP3)
        let data = try #require(converted.dataProvider?.data as Data?)
        let pixels = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        let expected = try display.linearRGB(SIMD3(0.2, 0.6, 0.4))
        #expect(abs(Double(pixels[0]) - expected.x) < 0.002 && abs(Double(pixels[1]) - expected.y) < 0.002
                && abs(Double(pixels[2]) - expected.z) < 0.002 && pixels[3] == 1)
        #expect(pixels[(2 * 4) + 3] == 0, "transparent pixels stay transparent")
    }

    @Test func standardDocumentsBuildNoDisplayConversions() throws {
        let (session, id) = makePanelSession()
        session.setPanelPaint(.solid(RGBAColor(r: 0.1, g: 0.4, b: 0.8)))
        let views: [AnyView] = [
            AnyView(DialogContent(request: .documentSetup, close: {}, export: { _, _ in }).environment(session)),
            AnyView(PanelRegistry.view(for: .swatches).environment(session)),
            AnyView(FillStrokeWells().environment(session)),
            AnyView(ColorEditor(color: RGBAColor(r: 0.3, g: 0.2, b: 0.7), apply: { _ in }).environment(session)),
        ]
        let appearance = try #require(NSAppearance(named: .aqua))
        for view in views { try snapshot(view, appearance: appearance, name: nil) }
        let engines = ConversionStatus.engineBuilds, displays = WorkingDisplay.builds, colors = WorkingDisplay.conversions
        let builds = ColorConversion.buildCount
        for view in views { try snapshot(view, appearance: appearance, name: nil) }
        #expect(session.document.node(id) != nil)
        #expect(ConversionStatus.engineBuilds == engines, "an unchanged document builds no colour engine for its status")
        #expect(WorkingDisplay.builds == displays && WorkingDisplay.conversions == colors, "sRGB chips are tagged, not converted")
        // A process-wide counter that tests running in parallel may also move; logged, not asserted.
        print("ColorConversion builds while redrawing sRGB panels:", ColorConversion.buildCount - builds)
    }

    private func snapshot<V: View>(_ content: V, appearance: NSAppearance, name: String?) throws {
        let dark = appearance.name == .darkAqua
        let size = CGSize(width: Theme.sheetWidth, height: 540)
        let host = NSHostingView(rootView: content.environment(\.colorScheme, dark ? .dark : .light)
            .frame(width: size.width, height: size.height).background(Theme.surface))
        host.appearance = appearance
        host.frame = CGRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        if let name, let directory = ProcessInfo.processInfo.environment["VECTA_PANEL_SNAPSHOTS"] {
            let url = URL(fileURLWithPath: directory).appendingPathComponent("\(name)-\(dark ? "dark" : "light").png")
            try #require(bitmap.representation(using: .png, properties: [:])).write(to: url)
        }
    }
}
