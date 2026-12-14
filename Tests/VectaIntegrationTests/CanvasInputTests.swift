// The canvas with the real tools, driven by in-process NSEvents through the same handlers a mouse and keyboard reach.
import AppKit
import Testing
import VectaCore
import VectaRender
import VectaTools
@testable import VectaUI

@MainActor @Suite struct CanvasInputTests {
    private func emptyDocument() -> Document { Document(size: CGSize(width: 800, height: 600)) }

    @Test func spaceMidDragMovesTheShapeAndReleasingItResumesSizing() throws {
        let h = CanvasHarness(emptyDocument())
        defer { h.close() }
        h.session.selectTool(.rectangle)
        let d = h.driver
        d.hover(CGPoint(x: 100, y: 100))
        d.press(CGPoint(x: 100, y: 100))
        d.drag(CGPoint(x: 150, y: 150))
        d.drag(CGPoint(x: 200, y: 180))
        // Space held: the rectangle moves with the pointer instead of growing.
        #expect(d.key(" ", code: KeyCode.space))
        #expect(!h.canvas.spaceHeld, "Space mid-drag goes to the tool, not the Hand")
        d.drag(CGPoint(x: 230, y: 200))
        // Released: dragging sizes it again from the moved corner.
        #expect(d.key(" ", code: KeyCode.space, up: true))
        d.drag(CGPoint(x: 260, y: 240))
        d.release(CGPoint(x: 260, y: 240))
        let node = try #require(h.session.document.layers[0].children.last)
        let b = node.geometryBounds
        #expect(abs(b.minX - 130) < 0.01 && abs(b.minY - 120) < 0.01, "\(b)")
        #expect(abs(b.maxX - 260) < 0.01 && abs(b.maxY - 240) < 0.01, "\(b)")
        #expect(h.session.undoName == "Rectangle")
    }

    @Test func spaceReleaseEndsRepositioningTheAnchorThePenIsPlacing() throws {
        let h = CanvasHarness(emptyDocument())
        defer { h.close() }
        h.session.selectTool(.pen)
        let d = h.driver
        d.click(CGPoint(x: 100, y: 100))
        d.hover(CGPoint(x: 300, y: 100))
        d.press(CGPoint(x: 300, y: 100))
        d.drag(CGPoint(x: 300, y: 150))
        d.key(" ", code: KeyCode.space)
        d.drag(CGPoint(x: 330, y: 180))
        d.key(" ", code: KeyCode.space, up: true)
        d.drag(CGPoint(x: 340, y: 200))
        d.release(CGPoint(x: 340, y: 200))
        d.type("\r", code: KeyCode.return)
        let path = try #require(h.session.document.layers[0].children.last?.path)
        let anchors = path.subpaths[0].anchors
        #expect(anchors.count == 2)
        // Moved by the drag while Space was down (30, 30), then left in place while the handle followed.
        #expect(abs(anchors[1].point.x - 330) < 0.01 && abs(anchors[1].point.y - 130) < 0.01, "\(anchors[1].point)")
        #expect(abs(anchors[1].handleOut.x - 340) < 0.01 && abs(anchors[1].handleOut.y - 200) < 0.01, "\(anchors[1].handleOut)")
    }

    @Test func spaceWithoutAGestureHoldsTheHandUntilReleased() {
        let h = CanvasHarness(emptyDocument())
        defer { h.close() }
        let d = h.driver
        #expect(d.key(" ", code: KeyCode.space))
        #expect(h.canvas.spaceHeld)
        let before = h.session.viewport.center
        d.dragGesture(from: CGPoint(x: 300, y: 300), to: CGPoint(x: 350, y: 320))
        #expect(h.session.viewport.center != before, "Space-drag pans")
        #expect(h.session.document.layers[0].children.isEmpty)
        d.key(" ", code: KeyCode.space, up: true)
        #expect(!h.canvas.spaceHeld)
    }

    @Test func keyReleasesReachTheActiveTool() {
        let h = CanvasHarness(emptyDocument())
        defer { h.close() }
        let probe = KeyProbe()
        let d = h.driver
        // Without a gesture the release goes to the active tool; the router names keys as tools expect.
        #expect(h.canvas.toolKey(NSEvent.keyEvent(with: .keyUp, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                                  context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                                                  isARepeat: false, keyCode: KeyCode.return)!) == .return)
        h.canvas.dragTool = probe
        h.canvas.mouseIsDown = true
        d.key("\u{1B}", code: KeyCode.escape, up: true)
        d.key(" ", code: KeyCode.space, up: true)
        h.canvas.mouseIsDown = false
        h.canvas.dragTool = nil
        #expect(probe.released == [.escape, .space])
    }

    @Test func toolCursorsFollowModifiersAndHandles() throws {
        var doc = emptyDocument()
        let rect = Node.path(.rect(CGRect(x: 100, y: 100, width: 200, height: 100)))
        doc.layers[0].children = [rect]
        let h = CanvasHarness(doc)
        defer { h.close() }
        let d = h.driver
        // The Zoom tool shows zoom out while Option is held.
        h.session.selectTool(.zoom)
        #expect(h.session.activeTool.cursor(h.session) == .zoomIn)
        d.flags(.option)
        #expect(h.session.activeTool.cursor(h.session) == .zoomOut)
        d.flags([])
        // The Selection tool: a corner handle resizes diagonally, just outside it rotates.
        h.session.selectTool(.selection)
        h.session.selection.set([rect.id])
        d.hover(CGPoint(x: 300, y: 200))
        #expect([ToolCursor.resizeDiagonalDown, .resizeDiagonalUp].contains(h.session.activeTool.cursor(h.session)))
        d.hover(CGPoint(x: 312, y: 212))
        #expect(h.session.activeTool.cursor(h.session) == .rotate)
        d.hover(CGPoint(x: 300, y: 150))
        #expect(h.session.activeTool.cursor(h.session) == .resizeHorizontal)
        // Each tool's resting cursor is one of Vecta's drawn cursors or a system cursor, never a fallback.
        for id in [ToolID.pen, .pencil, .scissors, .eraser, .rotate, .eyedropper, .directSelection, .addAnchor, .deleteAnchor, .anchorPoint] {
            h.session.selectTool(id)
            let request = h.session.activeTool.cursor(h.session)
            #expect(CanvasCursors.cursor(for: request) !== NSCursor.crosshair || request == .crosshair, "\(id)")
        }
    }

    @Test func symbolCursorsAreDrawnNotTheFallback() {
        for request: ToolCursor in [.eyedropper, .zoomIn, .zoomOut, .rotate, .pencil, .scissors, .eraser] {
            #expect(CanvasCursors.cursor(for: request).image.size == CanvasCursors.size, "\(request) fell back to the crosshair")
        }
    }

    @Test func theRendererAsksForFramesAndItsFailuresReachTheHUD() {
        let h = CanvasHarness(emptyDocument())
        defer { h.close() }
        #expect(h.canvas.renderer?.onFrameAvailable != nil)
        #expect(h.canvas.renderFailure == nil)

        let hud = PerformanceHUDView(frame: CGRect(origin: .zero, size: PerformanceHUDView.baseSize))
        var failure: String?
        var resized = 0
        hud.source = { PerformanceHUDView.Sample(stats: RenderStats(), frames: 0, failure: failure) }
        hud.onResize = { resized += 1 }
        hud.setActive(true)
        #expect(hud.preferredSize == PerformanceHUDView.baseSize)
        hud.setActive(false)
        failure = "The GPU ran out of memory while drawing 120,000 paths."
        hud.setActive(true)
        #expect(hud.preferredSize.height > PerformanceHUDView.baseSize.height)
        #expect(resized == 1)
        #expect((hud.accessibilityValue() as? String)?.contains("failed") == true)
        hud.setActive(false)
    }
}

/// A tool that records the keys released to it.
@MainActor
private final class KeyProbe: Tool {
    let id = ToolID.selection
    var released: [ToolKey] = []
    func keyUp(_ key: ToolKey, modifiers: ToolModifiers, _ context: any ToolContext) -> Bool {
        released.append(key)
        return true
    }
}
