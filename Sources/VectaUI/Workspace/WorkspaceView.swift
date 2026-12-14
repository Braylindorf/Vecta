// A document window's layout: the control bar under the title bar, the tool palette on the left, the canvas in
// the middle, the panel dock on the right and the status bar at the bottom. Tab hides the panels; Shift-Tab
// hides only the dock.
import SwiftUI
import VectaCore
import VectaTools

public struct WorkspaceView: View {
    @Environment(EditorSession.self) private var session
    public init() {}

    public var body: some View {
        let shell = session.shell
        let showPanels = !shell.panelsHidden
        VStack(spacing: 0) {
            if showPanels {
                ControlBar()
                HLine()
            }
            HStack(spacing: 0) {
                if showPanels {
                    ToolPalette()
                    VLine()
                }
                CanvasView(session: session)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.stage)
                    .accessibilityLabel("Canvas")
                if showPanels && !shell.dockHidden {
                    PanelDock()
                }
            }
            HLine()
            StatusBar()
        }
        .background(Theme.bg)
        .frame(minWidth: 900, minHeight: 600)
    }
}

private struct HLine: View {
    var body: some View { Rectangle().fill(Theme.line).frame(height: 1) }
}

private struct VLine: View {
    var body: some View { Rectangle().fill(Theme.line).frame(width: 1) }
}
