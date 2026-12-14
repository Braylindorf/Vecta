// Every `ToolCursor` as a real cursor. System cursors where AppKit has one; the rest are drawn once: an SF Symbol
// (or a drawn arrow) in black inside a white halo so it reads on any artwork, plus a small badge for the Pen's
// variants (+, −, ○, /, ^).
import AppKit
import VectaCore

@MainActor
enum CanvasCursors {
    /// The cursor for a tool's request. Exhaustive: a new `ToolCursor` case fails to compile until mapped.
    static func cursor(for request: ToolCursor) -> NSCursor {
        switch request {
        case .arrow: .arrow
        case .directArrow: directArrow
        case .crosshair: .crosshair
        case .hand: .openHand
        case .closedHand: .closedHand
        case .move: move
        case .text: .iBeam
        case .eyedropper: eyedropper
        case .zoomIn: zoomIn
        case .zoomOut: zoomOut
        case .notAllowed: .operationNotAllowed
        case .pen: pen
        case .penAdd: penAdd
        case .penRemove: penRemove
        case .penClose: penClose
        case .penContinue: penContinue
        case .penConvert: penConvert
        case .resizeHorizontal: NSCursor.frameResize(position: .right, directions: .all)
        case .resizeVertical: NSCursor.frameResize(position: .top, directions: .all)
        case .resizeDiagonalDown: NSCursor.frameResize(position: .topLeft, directions: .all)
        case .resizeDiagonalUp: NSCursor.frameResize(position: .topRight, directions: .all)
        case .rotate: rotate
        case .pencil: pencil
        case .scissors: scissors
        case .eraser: eraser
        }
    }

    static let size = NSSize(width: 24, height: 24)

    static let directArrow = arrowCursor(filledWhite: true, badge: nil)
    static let move = arrowCursor(filledWhite: false, badge: "arrow.up.and.down.and.arrow.left.and.right")
    static let eyedropper = symbolCursor("eyedropper", hotSpot: CGPoint(x: 4, y: 20))
    static let zoomIn = symbolCursor("plus.magnifyingglass", hotSpot: CGPoint(x: 10, y: 10))
    static let zoomOut = symbolCursor("minus.magnifyingglass", hotSpot: CGPoint(x: 10, y: 10))
    static let rotate = symbolCursor("arrow.trianglehead.clockwise", hotSpot: CGPoint(x: 12, y: 12))
    static let pencil = symbolCursor("pencil", hotSpot: CGPoint(x: 4, y: 20))
    static let scissors = symbolCursor("scissors", hotSpot: CGPoint(x: 12, y: 12))
    static let eraser = symbolCursor("eraser", hotSpot: CGPoint(x: 6, y: 18))
    static let pen = penCursor(badge: nil)
    static let penAdd = penCursor(badge: .plus)
    static let penRemove = penCursor(badge: .minus)
    static let penClose = penCursor(badge: .circle)
    static let penContinue = penCursor(badge: .slash)
    static let penConvert = penCursor(badge: .caret)

    enum PenBadge { case plus, minus, circle, slash, caret }

    // MARK: Drawing

    /// Draws `body` in black with a 1 pt white halo into a cursor-sized image.
    private static func haloImage(_ body: @escaping (CGContext) -> Void) -> NSImage {
        NSImage(size: size, flipped: true) { rect in
            guard let cg = NSGraphicsContext.current?.cgContext,
                  let mask = CGContext(data: nil, width: Int(rect.width * 2), height: Int(rect.height * 2), bitsPerComponent: 8,
                                       bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { return false }
            // Render the shape once as a mask, then stamp it white around and black in the middle. The mask is
            // drawn y-up and stamped into this flipped image, so `body` works in the cursor's y-down space.
            mask.scaleBy(x: 2, y: 2)
            mask.setFillColor(gray: 1, alpha: 1)
            mask.setStrokeColor(gray: 1, alpha: 1)
            body(mask)
            guard let shape = mask.makeImage() else { return false }
            for (dx, dy) in [(-1.0, 0.0), (1, 0), (0, -1), (0, 1), (-1, -1), (1, 1), (-1, 1), (1, -1)] {
                cg.saveGState()
                cg.clip(to: rect.offsetBy(dx: dx, dy: dy), mask: shape)
                cg.setFillColor(NSColor.white.cgColor)
                cg.fill(rect)
                cg.restoreGState()
            }
            cg.saveGState()
            cg.clip(to: rect, mask: shape)
            cg.setFillColor(NSColor.black.cgColor)
            cg.fill(rect)
            cg.restoreGState()
            return true
        }
    }

    /// An SF Symbol, centred.
    static func symbolCursor(_ name: String, hotSpot: CGPoint) -> NSCursor {
        let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .medium)
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config),
              let cg = symbol.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return .crosshair }
        let symbolSize = symbol.size
        let image = haloImage { ctx in
            let origin = CGPoint(x: (size.width - symbolSize.width) / 2, y: (size.height - symbolSize.height) / 2)
            // Images draw y-up; flip around the symbol's box so it stands upright in the y-down cursor space.
            ctx.saveGState()
            ctx.translateBy(x: origin.x, y: origin.y + symbolSize.height)
            ctx.scaleBy(x: 1, y: -1)
            ctx.clip(to: CGRect(origin: .zero, size: symbolSize), mask: cg)
            ctx.fill(CGRect(origin: .zero, size: symbolSize))
            ctx.restoreGState()
        }
        return NSCursor(image: image, hotSpot: hotSpot)
    }

    /// The selection arrow: filled black (with a white halo), or hollow white for Direct Selection.
    private static func arrowCursor(filledWhite: Bool, badge: String?) -> NSCursor {
        let arrow = CGMutablePath()
        let pts: [CGPoint] = [CGPoint(x: 4, y: 2), CGPoint(x: 4, y: 17), CGPoint(x: 7.5, y: 13.5), CGPoint(x: 10, y: 19),
                              CGPoint(x: 12, y: 18), CGPoint(x: 9.5, y: 12.5), CGPoint(x: 14.5, y: 12.5)]
        arrow.addLines(between: pts)
        arrow.closeSubpath()
        let badgeImage = badge.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 8, weight: .bold)) }
        let image = NSImage(size: size, flipped: true) { _ in
            guard let cg = NSGraphicsContext.current?.cgContext else { return false }
            cg.addPath(arrow)
            cg.setLineJoin(.round)
            if filledWhite {
                cg.setFillColor(NSColor.white.cgColor)
                cg.setStrokeColor(NSColor.black.cgColor)
                cg.setLineWidth(1.2)
                cg.drawPath(using: .fillStroke)
            } else {
                cg.setFillColor(NSColor.black.cgColor)
                cg.setStrokeColor(NSColor.white.cgColor)
                cg.setLineWidth(1.5)
                cg.drawPath(using: .fillStroke)
            }
            if let badgeImage {
                let r = CGRect(x: 14, y: 14, width: 9, height: 9)
                NSColor.white.setFill()
                NSBezierPath(ovalIn: r.insetBy(dx: -1.5, dy: -1.5)).fill()
                badgeImage.draw(in: r)
            }
            return true
        }
        return NSCursor(image: image, hotSpot: CGPoint(x: 4, y: 2))
    }

    /// The Pen nib with an optional badge to its lower right. The hot spot is the nib's point.
    private static func penCursor(badge: PenBadge?) -> NSCursor {
        let image = haloImage { ctx in
            // A fountain-pen nib pointing to the top-left, tip at (3, 3).
            let nib = CGMutablePath()
            nib.move(to: CGPoint(x: 3, y: 3))
            nib.addLine(to: CGPoint(x: 13, y: 7))
            nib.addLine(to: CGPoint(x: 15.5, y: 12.5))
            nib.addLine(to: CGPoint(x: 12.5, y: 15.5))
            nib.addLine(to: CGPoint(x: 7, y: 13))
            nib.closeSubpath()
            ctx.addPath(nib)
            ctx.fillPath()
            // The holder behind the nib.
            ctx.setLineWidth(2.5)
            ctx.move(to: CGPoint(x: 14.5, y: 14.5))
            ctx.addLine(to: CGPoint(x: 17, y: 17))
            ctx.strokePath()
            ctx.setLineWidth(1.6)
            switch badge {
            case .plus?:
                ctx.move(to: CGPoint(x: 16, y: 20)); ctx.addLine(to: CGPoint(x: 22, y: 20))
                ctx.move(to: CGPoint(x: 19, y: 17)); ctx.addLine(to: CGPoint(x: 19, y: 23))
                ctx.strokePath()
            case .minus?:
                ctx.move(to: CGPoint(x: 16, y: 20)); ctx.addLine(to: CGPoint(x: 22, y: 20))
                ctx.strokePath()
            case .circle?:
                ctx.strokeEllipse(in: CGRect(x: 16.5, y: 17.5, width: 5, height: 5))
            case .slash?:
                ctx.move(to: CGPoint(x: 17, y: 23)); ctx.addLine(to: CGPoint(x: 22, y: 17))
                ctx.strokePath()
            case .caret?:
                ctx.move(to: CGPoint(x: 16, y: 22)); ctx.addLine(to: CGPoint(x: 19, y: 17)); ctx.addLine(to: CGPoint(x: 22, y: 22))
                ctx.strokePath()
            case nil:
                break
            }
            // Mark the nib's slit so the tip reads.
            ctx.setBlendMode(.clear)
            ctx.setLineWidth(1)
            ctx.move(to: CGPoint(x: 4, y: 4)); ctx.addLine(to: CGPoint(x: 10, y: 10))
            ctx.strokePath()
            ctx.setBlendMode(.normal)
        }
        return NSCursor(image: image, hotSpot: CGPoint(x: 3, y: 3))
    }
}
