import Observation
import Testing
import VectaCore
import VectaIO
@testable import VectaUI

@MainActor @Suite struct PanelColorTests {
    @Test func typedInkChannelsKeepExactNumbersAndRefreshThePreview() throws {
        let (session, id) = try printSession()
        let seed = try #require(session.inkColor(cyan: 0.45, magenta: 0.2, yellow: 0.6, black: 0.3))
        session.setPanelPaint(.solid(seed))
        for (channel, typed) in zip(PanelInkChannel.allCases, ["0", "0", "0", "100"]) {
            let current = try #require(session.panelPaint?.solidColor?.inks)
            var recipe = ProcessRecipe(current)
            recipe[keyPath: channel.key] = try #require(FieldExpression.parse(typed, unit: .percent))
            let changed = try #require(recipe.color(in: session, alpha: 1))
            session.setPanelPaint(.solid(changed))
        }
        let color = try #require(session.document.node(id)?.appearance.fill?.paint.solidColor)
        let engine = try #require(session.colorEngine())
        #expect(color.inks == .cmyk(c: 0, m: 0, y: 0, k: 1))
        #expect(try engine.refreshed(color) == color)
        #expect(color.r != seed.r)
    }

    @Test func rgbAndHexChoicesSeparateAndContinuousEditsCommitOnce() throws {
        let (session, id) = try printSession()
        let rgb = try #require(RGBAColor(hexText: "#1267E080", alpha: 1))
        let engine = try #require(session.colorEngine())
        let expected = try engine.separated(rgb)
        session.setPanelPaint(.solid(rgb))
        #expect(session.panelPaint?.solidColor == expected)
        let count = session.history.entries.count
        let gesture = AppearanceGesture()
        gesture.begin(session)
        for k in [0.0, 0.25, 0.5, 1] {
            let color = try #require(session.inkColor(cyan: 0, magenta: 0, yellow: 0, black: k))
            gesture.preview(session, paintsOnly: true, change: { $0.appearance.setPanelPaint(.solid(color), for: .fill) })
        }
        #expect(session.history.entries.count == count)
        gesture.finish(session, "Set Color")
        #expect(session.history.entries.count == count + 1)
        #expect(session.document.node(id)?.appearance.fill?.paint.solidColor?.inks == .cmyk(c: 0, m: 0, y: 0, k: 1))
        session.undo()
        #expect(session.panelPaint?.solidColor == expected)
    }

    @Test func gamutFixAndInkCoverageFollowThePressProfile() throws {
        let (session, _) = makePanelSession()
        let rgb = RGBAColor(hex: 0x0000FF)
        let engine = try #require(session.colorEngine())
        session.setPanelPaint(.solid(rgb))
        #expect(PanelColorDiagnostics(rgb, engine: engine).outOfGamut)
        let proof = try #require(session.panelProof(rgb))
        session.setPanelPaint(.solid(proof))
        let corrected = try #require(session.panelPaint?.solidColor)
        #expect(!PanelColorDiagnostics(corrected, engine: engine).outOfGamut)
        #expect(corrected.inks != nil)
        #expect(try corrected == engine.separated(rgb))
        let registration = try engine.cmyk(cyan: 1, magenta: 1, yellow: 1, black: 1)
        let high = PanelColorDiagnostics(registration, engine: engine)
        #expect(high.coverage == 4 && high.excessiveCoverage)
        let maximum = try engine.cmyk(cyan: 1, magenta: 1, yellow: 1, black: 0)
        #expect(!PanelColorDiagnostics(maximum, engine: engine).excessiveCoverage)
    }

    @Test func spotTintAndEditedSwatchesRoundTripThroughNativeData() throws {
        let (session, _) = try printSession()
        let engine = try #require(session.colorEngine())
        let full = try engine.spot(name: "Orange Ink", cyan: 0, magenta: 0.6, yellow: 0.9, black: 0)
        let tinted = try #require(try engine.spot(full, tint: 0.3))
        let inks = InkComponents.spot(name: "Orange Ink", tint: 0.3, c: 0, m: 0.6, y: 0.9, k: 0)
        #expect(tinted.inks == inks && tinted.r != full.r)
        let swatch = Swatch(name: "Orange", paint: .solid(full))
        #expect(session.savePanelSwatch(swatch))
        #expect(session.savePanelSwatch(Swatch(name: "Orange Tint", paint: .solid(tinted)), replacing: swatch.id))
        session.applyPanelSwatch(swatch.id)
        #expect(session.panelPaint?.solidColor == tinted)
        let data = try #require(try DocumentIO.data(for: session.document, format: .vecta).first)
        let decoded = try DocumentIO.read(data, format: .vecta).document
        let saved = try #require(decoded.swatches.first { $0.id == swatch.id })
        #expect(saved.name == "Orange Tint" && saved.paint.solidColor?.inks == inks)
        session.deletePanelSwatch(swatch.id)
        #expect(!session.document.swatches.contains { $0.id == swatch.id })
        session.undo()
        #expect(session.document.swatches.contains(saved))
    }

    @Test func gradientInsertionInterpolatesInksAndDefaultSwapPreserveThem() throws {
        let (session, _) = try printSession()
        let engine = try #require(session.colorEngine())
        let start = try engine.cmyk(cyan: 1, magenta: 0, yellow: 0, black: 0)
        let end = try engine.cmyk(cyan: 0, magenta: 0, yellow: 0, black: 1)
        let seed = Gradient(stops: [GradientStop(offset: 0, color: start), GradientStop(offset: 1, color: end)],
                            start: .zero, end: CGPoint(x: 10, y: 0))
        let (new, index) = try #require(session.insertingPanelGradientStop(in: seed, at: 0.5))
        #expect(index == 1)
        #expect(new.stops[1].color.inks == .cmyk(c: 0.5, m: 0, y: 0, k: 0.5))
        #expect(try new.stops[1].color == engine.refreshed(new.stops[1].color))
        session.setPanelPaint(.gradient(new))
        #expect(session.panelPaint?.gradient == new)
        session.swapPanelPaints()
        #expect(session.panelPaint(for: .stroke)?.gradient == new)
        session.resetPanelPaints()
        let black = session.panelPaint(for: .stroke)?.solidColor
        #expect(black?.inks == .cmyk(c: 0, m: 0, y: 0, k: 1))
        session.clearPanelPaint()
        #expect(session.panelPaint == nil)
    }

    @Test func characterStyleObservesCaretRevisionAndWritesInkToTheProxy() throws {
        let (session, id) = try printSession()
        let editor = CaretProxy(nodeID: id)
        session.activeTextEditor = editor
        let changed = ObservedFlag()
        withObservationTracking {
            #expect(session.panelCharacterStyle.size == 12)
        } onChange: {
            changed.set()
        }
        editor.selectionStyle.size = 26
        session.shell.textEditorRevision += 1
        #expect(changed.value)
        #expect(session.panelCharacterStyle.size == 26)
        session.setPanelCharacterFill(.solid(RGBAColor(hex: 0xEF4334)))
        #expect(editor.selectionStyle.fill?.solidColor?.inks != nil)
        #expect(session.history.entries.count == 1)
    }

    private func printSession() throws -> (EditorSession, NodeID) {
        let (session, id) = makePanelSession()
        let printDocument = try session.document.convertedToCMYK()
        let printSession = EditorSession(document: printDocument)
        printSession.selection.set([id])
        return (printSession, id)
    }
}

@MainActor private final class CaretProxy: TextEditorProxy {
    let nodeID: NodeID
    var selectionStyle = CharacterStyle()
    var paragraphStyle = ParagraphStyle()

    init(nodeID: NodeID) { self.nodeID = nodeID }
    func applyCharacterStyle(_ change: (inout CharacterStyle) -> Void) { change(&selectionStyle) }
    func applyParagraphStyle(_ change: (inout ParagraphStyle) -> Void) { change(&paragraphStyle) }
    func commitEditing() {}
}
