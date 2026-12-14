import AppKit
import SwiftUI
import Testing
import VectaCore
import VectaIO
@testable import VectaUI

@MainActor @Suite struct PanelLayoutTests {
    @Test func dockPanelsAndControlBarLayOutInBothAppearances() throws {
        let (rgb, id) = makePanelSession()
        let session = EditorSession(document: try rgb.document.convertedToCMYK())
        session.selection.set([id])
        let registration = try #require(session.inkColor(cyan: 1, magenta: 1, yellow: 1, black: 1))
        session.setPanelPaint(.solid(registration))
        let engine = try #require(session.colorEngine())
        let spot = try engine.spot(name: "Orange Ink", tint: 0.6, cyan: 0, magenta: 0.65, yellow: 1, black: 0)
        session.savePanelSwatch(Swatch(name: "Orange", paint: .solid(spot)))
        let gradientSession = EditorSession(document: session.document)
        gradientSession.selection.set([id])
        gradientSession.setPanelPaint(.panelGradient(in: gradientSession.selectionSummary.bounds))
        let documentSession = EditorSession(document: session.document)
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = try #require(NSAppearance(named: name))
            for panel in PanelID.allCases {
                try layout(PanelRegistry.view(for: panel).environment(panel == .gradient ? gradientSession : session), appearance: appearance,
                       size: CGSize(width: Theme.panelWidth, height: 420), snapshot: "panel-\(panel.rawValue)")
            }
            try layout(PanelRegistry.view(for: .properties).environment(documentSession), appearance: appearance,
                       size: CGSize(width: Theme.panelWidth, height: 420), snapshot: "panel-document-properties")
            try layout(ControlBar().environment(session), appearance: appearance, size: CGSize(width: 900, height: Theme.toolButton), snapshot: "control-bar")
            try layout(FillStrokeWells().environment(session), appearance: appearance, size: CGSize(width: 48, height: 132), snapshot: "paint-wells")
            try layout(NewDocumentView(startingTemplate: nil, templates: DocumentTemplates(defaults: MemorySettingsStore()),
                                       defaults: MemorySettingsStore(), onCreate: { _, _ in }, onCancel: {}),
                       appearance: appearance, size: NewDocumentView.size, snapshot: "new-document")
            try layout(StartView(defaults: MemorySettingsStore()).environment(AppModel()), appearance: appearance,
                   size: StartLayout.size, snapshot: "start-window")
            try layout(ColorEditor(color: spot, apply: { _ in }).environment(session).padding(Theme.space3).background(Theme.surface),
                       appearance: appearance, size: CGSize(width: Theme.panelWidth, height: 220), snapshot: "color-spot")
            let blue = RGBAColor(hex: 0x0000FF)
            try layout(ColorEditor(color: blue, apply: { _ in }).environment(rgb).padding(Theme.space3).background(Theme.surface),
                       appearance: appearance, size: CGSize(width: Theme.panelWidth, height: 440), snapshot: "color-gamut")
        }
    }

    @Test func hostedDialogsLayOutInBothAppearances() throws {
        let (rgb, id) = makePanelSession()
        let session = EditorSession(document: try rgb.document.convertedToCMYK())
        session.selection.set([id])
        let board = try #require(session.document.artboards.first)
        let layer = try #require(session.document.layers.first)
        let requests: [(String, DialogRequest)] = [
            ("move", .move), ("rotate", .rotate), ("scale", .scale), ("reflect", .reflect), ("shear", .shear),
            ("offset-path", .offsetPath), ("simplify", .simplify), ("pdf", .export(.pdf)), ("tiff", .export(.tiff)),
            ("jpeg", .export(.jpeg)), ("png", .export(.png)), ("svg", .export(.svg)),
            ("document-setup", .documentSetup), ("artboard-options", .artboardOptions(board.id)),
            ("layer-options", .layerOptions(layer.id)), ("preferences", .preferences),
            ("polygon", .polygonOptions), ("rounded-rectangle", .roundedRectangleOptions), ("star", .starOptions),
        ]
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = try #require(NSAppearance(named: name))
            for (label, request) in requests {
                session.dialogAnchor = CGPoint(x: 65, y: 70)
                try layout(DialogContent(request: request, close: {}, export: { _, _ in }).environment(session),
                           appearance: appearance, size: CGSize(width: Theme.sheetWidth, height: 490), snapshot: "dialog-\(label)")
            }
            let engine = try #require(session.colorEngine())
            let spot = try engine.spot(name: "Orange Ink", tint: 0.6, cyan: 0, magenta: 0.65, yellow: 1, black: 0)
            let swatch = Swatch(name: "Orange", paint: .solid(spot))
            try layout(SwatchEditor(swatch: swatch, isNew: false, close: {}, save: { _ in }).environment(session),
                       appearance: appearance, size: CGSize(width: Theme.sheetWidth, height: 460), snapshot: "dialog-swatch-spot")
        }
    }

    private func layout<V: View>(_ content: V, appearance: NSAppearance, size: CGSize, snapshot: String) throws {
        let dark = appearance.name == .darkAqua
        let host = NSHostingView(rootView: content
            .environment(\.colorScheme, dark ? .dark : .light)
            .frame(width: size.width, height: size.height))
        host.appearance = appearance
        host.frame = CGRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        #expect(host.fittingSize == size)
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        #expect(bitmap.pixelsWide > 0 && bitmap.pixelsHigh > 0)
        if let directory = ProcessInfo.processInfo.environment["VECTA_PANEL_SNAPSHOTS"] {
            let url = URL(fileURLWithPath: directory).appendingPathComponent("\(snapshot)-\(dark ? "dark" : "light").png")
            let data = try #require(bitmap.representation(using: .png, properties: [:]))
            try data.write(to: url)
        }
    }
}
