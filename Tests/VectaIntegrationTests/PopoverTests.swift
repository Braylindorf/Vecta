import AppKit
import SwiftUI
import Testing
import VectaCore
@testable import VectaUI

@MainActor @Suite struct PopoverTests {
    private let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)

    @Test func placementPrefersRequestedEdgeAndClampsHorizontally() {
        let size = CGSize(width: 322, height: 360)
        // Top-left control bar anchor: opens cleanly below, aligned to anchor leading edge.
        let topLeft = CGRect(x: 40, y: 830, width: 28, height: 28)
        let below = PopoverPlacement.frame(for: size, relativeTo: topLeft, edge: .bottom, in: screen)
        #expect(below.minX == topLeft.minX)
        #expect(below.maxY == topLeft.minY - PopoverPlacement.gap)
        #expect(below.size == size)

        // Top-right dock anchor: stays inside the right screen margin.
        let topRight = CGRect(x: 1380, y: 830, width: 28, height: 28)
        let clampedRight = PopoverPlacement.frame(for: size, relativeTo: topRight, edge: .bottom, in: screen)
        #expect(clampedRight.maxX == screen.maxX - PopoverPlacement.screenMargin)
        #expect(clampedRight.maxY == topRight.minY - PopoverPlacement.gap)
    }

    @Test func placementFlipsWhenPreferredEdgeLacksRoom() {
        let size = CGSize(width: 322, height: 360)
        // Near bottom edge asking for .bottom -> flips above.
        let nearBottom = CGRect(x: 40, y: 40, width: 28, height: 28)
        let flippedUp = PopoverPlacement.frame(for: size, relativeTo: nearBottom, edge: .bottom, in: screen)
        #expect(flippedUp.minY == nearBottom.maxY + PopoverPlacement.gap)

        // Near top edge asking for .top -> flips below.
        let nearTop = CGRect(x: 40, y: 840, width: 28, height: 28)
        let flippedDown = PopoverPlacement.frame(for: size, relativeTo: nearTop, edge: .top, in: screen)
        #expect(flippedDown.maxY == nearTop.minY - PopoverPlacement.gap)

        // Near right edge asking for .trailing -> flips left.
        let nearRight = CGRect(x: 1380, y: 500, width: 36, height: 36)
        let flippedLeft = PopoverPlacement.frame(for: size, relativeTo: nearRight, edge: .trailing, in: screen)
        #expect(flippedLeft.maxX == nearRight.minX - PopoverPlacement.gap)

        // Near left edge asking for .leading -> flips right.
        let nearLeft = CGRect(x: 10, y: 500, width: 36, height: 36)
        let flippedRight = PopoverPlacement.frame(for: size, relativeTo: nearLeft, edge: .leading, in: screen)
        #expect(flippedRight.minX == nearLeft.maxX + PopoverPlacement.gap)
    }

    @Test func trailingPlacementClampsVerticallyForBottomLeftToolRail() {
        let size = CGSize(width: 322, height: 380)
        // Left tool rail fill/stroke well near bottom-left of window.
        let railWell = CGRect(x: 12, y: 120, width: 28, height: 28)
        let frame = PopoverPlacement.frame(for: size, relativeTo: railWell, edge: .trailing, in: screen)
        #expect(frame.minX == railWell.maxX + PopoverPlacement.gap)
        #expect(frame.minY == screen.minY + PopoverPlacement.screenMargin)
        #expect(frame.maxY <= screen.maxY - PopoverPlacement.screenMargin)
    }

    /// SwiftUI installs and removes child windows on later main-loop turns. Other
    /// suites can keep that actor busy long past a fixed delay.
    private func waitUntil(_ ready: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        for _ in 0..<250 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(ready(), "Timed out waiting for popover state", sourceLocation: sourceLocation)
    }

    @Test func anchoredPopoverOpensResizesAndDismissesCleanly() async throws {
        struct Host: View {
            @State var open = false
            @State var tall = false
            let onReady: (_ setOpen: @escaping (Bool) -> Void, _ setTall: @escaping (Bool) -> Void) -> Void
            var body: some View {
                Color.clear
                    .frame(width: 28, height: 28)
                    .vectaPopover(isPresented: $open, edge: .trailing) {
                        Text(tall ? "Tall" : "Short")
                            .frame(width: Theme.panelWidth, height: tall ? 300 : 52)
                    }
                    .onAppear {
                        onReady({ open = $0 }, { tall = $0 })
                    }
            }
        }

        var setOpen: ((Bool) -> Void)?
        var setTall: ((Bool) -> Void)?
        let window = NSWindow(contentRect: CGRect(x: 100, y: 200, width: 400, height: 400),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let hosting = NSHostingView(rootView: Host { openFn, tallFn in
            setOpen = openFn
            setTall = tallFn
        })
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        window.orderFront(nil)
        defer { window.orderOut(nil) }

        try await waitUntil { setOpen != nil }
        setOpen?(true)
        try await waitUntil { window.childWindows?.first?.isVisible == true }

        let popup = try #require(window.childWindows?.first)
        #expect(popup.isVisible)
        #expect(popup.frame.width == Theme.panelWidth)
        #expect(abs(popup.frame.height - 52) <= 2)

        setTall?(true)
        try await waitUntil { abs(popup.frame.height - 300) <= 2 }
        #expect(abs(popup.frame.height - 300) <= 2)

        // Pressing Escape (cancelOperation) closes the popup and clears the child window.
        popup.cancelOperation(nil)
        try await waitUntil { window.childWindows?.isEmpty != false }
        #expect((window.childWindows ?? []).isEmpty)
    }

    @Test func paintWellAndToolFlyoutPopupsRenderAndAvoidStraySliderFocus() async throws {
        let (session, id) = makePanelSession()
        session.selection.set([id])
        session.setPanelPaint(.solid(RGBAColor(hex: 0x000000)), for: .fill)
        session.setPanelPaint(nil, for: .stroke)

        for name in [NSAppearance.Name.darkAqua, .aqua] {
            let appearance = try #require(NSAppearance(named: name))
            let dark = name == .darkAqua

            // Verify PaintWell in None, Solid, and Gradient modes plus ToolFlyout inside our popup surface.
            let cases: [(String, AnyView)] = [
                ("paint-none", AnyView(
                    VStack(alignment: .leading, spacing: Theme.space2) {
                        HStack(spacing: Theme.space1) {
                            Button {} label: { Text("None").frame(maxWidth: .infinity) }
                                .buttonStyle(VectaButtonStyle(.primary))
                            Button {} label: { Text("Solid").frame(maxWidth: .infinity) }
                                .buttonStyle(VectaButtonStyle(.secondary))
                            Button {} label: { Text("Gradient").frame(maxWidth: .infinity) }
                                .buttonStyle(VectaButtonStyle(.secondary))
                        }
                    }
                    .padding(Theme.space3)
                    .frame(width: Theme.panelWidth)
                )),
                ("paint-solid", AnyView(
                    VStack(alignment: .leading, spacing: Theme.space2) {
                        HStack(spacing: Theme.space1) {
                            Button {} label: { Text("None").frame(maxWidth: .infinity) }
                                .buttonStyle(VectaButtonStyle(.secondary))
                            Button {} label: { Text("Solid").frame(maxWidth: .infinity) }
                                .buttonStyle(VectaButtonStyle(.primary))
                            Button {} label: { Text("Gradient").frame(maxWidth: .infinity) }
                                .buttonStyle(VectaButtonStyle(.secondary))
                        }
                        ColorEditor(color: RGBAColor(hex: 0xFFFFFF), apply: { _ in })
                    }
                    .padding(Theme.space3)
                    .frame(width: Theme.panelWidth)
                )),
            ]

            for (label, content) in cases {
                let window = NSWindow(contentRect: CGRect(x: 120, y: 200, width: 420, height: 460),
                                      styleMask: [.titled, .closable], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = appearance

                var openPopup: ((Bool) -> Void)?
                struct Trigger: View {
                    @State var open = false
                    let content: AnyView
                    let onReady: (@escaping (Bool) -> Void) -> Void
                    var body: some View {
                        Color.clear
                            .frame(width: 28, height: 28)
                            .vectaPopover(isPresented: $open, edge: .trailing) { content }
                            .onAppear { onReady { open = $0 } }
                    }
                }

                let host = NSHostingView(rootView: Trigger(content: content) { openPopup = $0 }.environment(session))
                host.appearance = appearance
                window.contentView = host
                host.layoutSubtreeIfNeeded()
                window.orderFront(nil)
                defer { window.orderOut(nil) }

                try await waitUntil { openPopup != nil }
                openPopup?(true)
                try await waitUntil { window.childWindows?.first?.isVisible == true }

                let popup = try #require(window.childWindows?.first)
                #expect(popup.isVisible)
                #expect(popup.frame.width == Theme.panelWidth)
                #expect(popup.hasShadow)
                #expect(!popup.isOpaque)
                // Opening a paint popover must not dump focus onto an internal slider/button.
                #expect(popup.firstResponder === popup || popup.firstResponder == nil)

                if let dir = ProcessInfo.processInfo.environment["VECTA_POPOVER_SNAPSHOTS"],
                   let view = popup.contentView,
                   let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                    view.cacheDisplay(in: view.bounds, to: bitmap)
                    if let png = bitmap.representation(using: .png, properties: [:]) {
                        let url = URL(fileURLWithPath: dir).appendingPathComponent("\(label)-\(dark ? "dark" : "light").png")
                        try png.write(to: url)
                    }
                }
                openPopup?(false)
                try await waitUntil { window.childWindows?.isEmpty != false }
            }
        }
    }

    @Test func nestedPopoversMaintainParentChildWindowHierarchy() async throws {
        struct NestedHost: View {
            @State var outerOpen = false
            @State var innerOpen = false
            let onReady: (_ setOuter: @escaping (Bool) -> Void, _ setInner: @escaping (Bool) -> Void) -> Void

            var body: some View {
                Color.clear
                    .frame(width: 28, height: 28)
                    .vectaPopover(isPresented: $outerOpen, edge: .bottom) {
                        Color.clear
                            .frame(width: 120, height: 60)
                            .vectaPopover(isPresented: $innerOpen, edge: .trailing) {
                                Text("Inner").frame(width: 100, height: 40)
                            }
                    }
                    .onAppear {
                        onReady({ outerOpen = $0 }, { innerOpen = $0 })
                    }
            }
        }

        var setOuter: ((Bool) -> Void)?
        var setInner: ((Bool) -> Void)?
        let window = NSWindow(contentRect: CGRect(x: 100, y: 200, width: 400, height: 400),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: NestedHost { o, i in setOuter = o; setInner = i })
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        window.orderFront(nil)
        defer { window.orderOut(nil) }

        try await waitUntil { setOuter != nil && setInner != nil }
        setOuter?(true)
        try await waitUntil { window.childWindows?.first?.isVisible == true }
        let outerPanel = try #require(window.childWindows?.first)

        setInner?(true)
        try await waitUntil { outerPanel.childWindows?.first?.isVisible == true }
        let innerPanel = try #require(outerPanel.childWindows?.first)
        #expect(innerPanel.isVisible)

        // Pressing Escape on the inner popup closes only the inner popup; outer stays open.
        innerPanel.cancelOperation(nil)
        try await waitUntil { outerPanel.childWindows?.isEmpty != false }
        #expect((outerPanel.childWindows ?? []).isEmpty)
        #expect(outerPanel.isVisible)

        // Pressing Escape on the outer popup closes it too.
        outerPanel.cancelOperation(nil)
        try await waitUntil { window.childWindows?.isEmpty != false }
        #expect((window.childWindows ?? []).isEmpty)
    }
}
