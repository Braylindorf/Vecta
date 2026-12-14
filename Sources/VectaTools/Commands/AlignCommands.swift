import CoreGraphics
import Foundation
import VectaCore

/// Align and distribute commands using geometry bounds against the selection, key object, or artboard.
enum AlignCommands {
    private static let epsilon = 1e-6

    private struct Item {
        var id: NodeID
        var bounds: CGRect
        var order: Int
    }

    static func availability(
        of command: EditCommand,
        document: Document,
        selection: Selection,
        environment: CommandEnvironment
    ) -> (enabled: Bool, reason: String?) {
        switch command {
        case .align(let mode, let target):
            return alignPlan(mode: mode, target: target, document: document, selection: selection).availability

        case .distribute(let mode, let target):
            return distributePlan(mode: mode, target: target, document: document, selection: selection).availability

        default:
            return (false, "Unsupported command.")
        }
    }

    static func perform(
        _ command: EditCommand,
        document: inout Document,
        selection: inout Selection,
        environment: CommandEnvironment
    ) -> String? {
        let deltas: [NodeID: CGVector]
        switch command {
        case .align(let mode, let target):
            let plan = alignPlan(mode: mode, target: target, document: document, selection: selection)
            guard plan.availability.enabled else { return nil }
            deltas = plan.deltas

        case .distribute(let mode, let target):
            let plan = distributePlan(mode: mode, target: target, document: document, selection: selection)
            guard plan.availability.enabled else { return nil }
            deltas = plan.deltas

        default:
            return nil
        }

        guard !deltas.isEmpty else { return nil }
        CommandHelpers.batchUpdateNodes(&document, ids: Set(deltas.keys)) { node in
            if let d = deltas[node.id] {
                node.apply(CGAffineTransform(translationX: d.dx, y: d.dy))
            }
        }
        return command.title
    }

    // MARK: - Align

    private static func alignPlan(
        mode: AlignMode,
        target: AlignTarget,
        document: Document,
        selection: Selection
    ) -> (availability: (enabled: Bool, reason: String?), deltas: [NodeID: CGVector]) {
        let topIDs = CommandHelpers.editableTopLevel(document, selection)
        let items = itemsWithBounds(topIDs, in: document)

        let minCount = target == .artboard ? 1 : 2
        if items.count < minCount {
            if selection.isEmpty { return ((false, "Select an object first."), [:]) }
            if topIDs.isEmpty { return ((false, "Selected objects are locked or hidden."), [:]) }
            return ((false, minCount == 2 ? "Select at least two objects to align." : "Select an object with geometry to align."), [:])
        }

        let referenceRect: CGRect
        let fixedKeyID: NodeID?
        switch target {
        case .selection:
            referenceRect = items.reduce(CGRect.null) { $0.unionIgnoringNull($1.bounds) }
            fixedKeyID = nil
        case .keyObject:
            guard let keyID = CommandHelpers.keyObjectID(in: document, selection: selection, among: items.map(\.id)),
                  let keyItem = items.first(where: { $0.id == keyID }) else {
                return ((false, "Select at least two objects to align."), [:])
            }
            referenceRect = keyItem.bounds
            fixedKeyID = keyID
        case .artboard:
            let selBounds = items.reduce(CGRect.null) { $0.unionIgnoringNull($1.bounds) }
            guard let board = artboardForSelection(selBounds, in: document) else {
                return ((false, "There are no artboards."), [:])
            }
            referenceRect = board.frame
            fixedKeyID = nil
        }

        var deltas: [NodeID: CGVector] = [:]
        for item in items {
            if item.id == fixedKeyID { continue }
            let dx: Double
            let dy: Double
            switch mode {
            case .left:
                dx = referenceRect.minX - item.bounds.minX; dy = 0
            case .centerHorizontal:
                dx = referenceRect.midX - item.bounds.midX; dy = 0
            case .right:
                dx = referenceRect.maxX - item.bounds.maxX; dy = 0
            case .top:
                dx = 0; dy = referenceRect.minY - item.bounds.minY
            case .centerVertical:
                dx = 0; dy = referenceRect.midY - item.bounds.midY
            case .bottom:
                dx = 0; dy = referenceRect.maxY - item.bounds.maxY
            }
            if abs(dx) > epsilon || abs(dy) > epsilon {
                deltas[item.id] = CGVector(dx: dx, dy: dy)
            }
        }

        if deltas.isEmpty {
            return ((false, "Selection is already aligned."), [:])
        }
        return ((true, nil), deltas)
    }

    // MARK: - Distribute

    private static func distributePlan(
        mode: DistributeMode,
        target: AlignTarget,
        document: Document,
        selection: Selection
    ) -> (availability: (enabled: Bool, reason: String?), deltas: [NodeID: CGVector]) {
        let topIDs = CommandHelpers.editableTopLevel(document, selection)
        let items = itemsWithBounds(topIDs, in: document)

        let minCount = target == .artboard ? 2 : 3
        if items.count < minCount {
            if selection.isEmpty { return ((false, "Select objects to distribute."), [:]) }
            if topIDs.isEmpty { return ((false, "Selected objects are locked or hidden."), [:]) }
            let msg = minCount == 3
                ? "Select at least three objects to distribute."
                : "Select at least two objects to distribute."
            return ((false, msg), [:])
        }

        let boardFrame: CGRect?
        if target == .artboard {
            let selBounds = items.reduce(CGRect.null) { $0.unionIgnoringNull($1.bounds) }
            guard let board = artboardForSelection(selBounds, in: document) else {
                return ((false, "There are no artboards."), [:])
            }
            boardFrame = board.frame
        } else {
            boardFrame = nil
        }

        let sorted = items.sorted { a, b in
            let ca = sortKey(for: a.bounds, mode: mode)
            let cb = sortKey(for: b.bounds, mode: mode)
            if abs(ca - cb) > epsilon { return ca < cb }
            let ma = secondarySortKey(for: a.bounds, mode: mode)
            let mb = secondarySortKey(for: b.bounds, mode: mode)
            if abs(ma - mb) > epsilon { return ma < mb }
            return a.order < b.order
        }

        let n = sorted.count
        var rawDeltas: [NodeID: CGVector] = [:]

        switch mode {
        case .spacingHorizontal:
            let start = boardFrame?.minX ?? sorted[0].bounds.minX
            let end = boardFrame?.maxX ?? sorted[n - 1].bounds.maxX
            let totalWidth = sorted.reduce(0.0) { $0 + Double($1.bounds.width) }
            let gap = (Double(end - start) - totalWidth) / Double(n - 1)
            var cursor = Double(start)
            for item in sorted {
                let dx = cursor - Double(item.bounds.minX)
                rawDeltas[item.id] = CGVector(dx: dx, dy: 0)
                cursor += Double(item.bounds.width) + gap
            }

        case .spacingVertical:
            let start = boardFrame?.minY ?? sorted[0].bounds.minY
            let end = boardFrame?.maxY ?? sorted[n - 1].bounds.maxY
            let totalHeight = sorted.reduce(0.0) { $0 + Double($1.bounds.height) }
            let gap = (Double(end - start) - totalHeight) / Double(n - 1)
            var cursor = Double(start)
            for item in sorted {
                let dy = cursor - Double(item.bounds.minY)
                rawDeltas[item.id] = CGVector(dx: 0, dy: dy)
                cursor += Double(item.bounds.height) + gap
            }

        case .left, .centerHorizontal, .right:
            let start: Double
            let end: Double
            if let board = boardFrame {
                switch mode {
                case .left:
                    start = Double(board.minX)
                    end = Double(board.maxX - sorted[n - 1].bounds.width)
                case .centerHorizontal:
                    start = Double(board.minX + sorted[0].bounds.width / 2)
                    end = Double(board.maxX - sorted[n - 1].bounds.width / 2)
                case .right:
                    start = Double(board.minX + sorted[0].bounds.width)
                    end = Double(board.maxX)
                default:
                    start = 0; end = 0
                }
            } else {
                start = coordinate(for: sorted[0].bounds, mode: mode)
                end = coordinate(for: sorted[n - 1].bounds, mode: mode)
            }
            for (i, item) in sorted.enumerated() {
                let desired = start + (end - start) * Double(i) / Double(n - 1)
                let current = coordinate(for: item.bounds, mode: mode)
                rawDeltas[item.id] = CGVector(dx: desired - current, dy: 0)
            }

        case .top, .centerVertical, .bottom:
            let start: Double
            let end: Double
            if let board = boardFrame {
                switch mode {
                case .top:
                    start = Double(board.minY)
                    end = Double(board.maxY - sorted[n - 1].bounds.height)
                case .centerVertical:
                    start = Double(board.minY + sorted[0].bounds.height / 2)
                    end = Double(board.maxY - sorted[n - 1].bounds.height / 2)
                case .bottom:
                    start = Double(board.minY + sorted[0].bounds.height)
                    end = Double(board.maxY)
                default:
                    start = 0; end = 0
                }
            } else {
                start = coordinate(for: sorted[0].bounds, mode: mode)
                end = coordinate(for: sorted[n - 1].bounds, mode: mode)
            }
            for (i, item) in sorted.enumerated() {
                let desired = start + (end - start) * Double(i) / Double(n - 1)
                let current = coordinate(for: item.bounds, mode: mode)
                rawDeltas[item.id] = CGVector(dx: 0, dy: desired - current)
            }
        }

        // For keyObject target, keep the key object stationary by shifting the distributed layout to anchor on it.
        if target == .keyObject,
           let keyID = CommandHelpers.keyObjectID(in: document, selection: selection, among: items.map(\.id)),
           let keyShift = rawDeltas[keyID] {
            for id in rawDeltas.keys {
                let d = rawDeltas[id]!
                rawDeltas[id] = CGVector(dx: d.dx - keyShift.dx, dy: d.dy - keyShift.dy)
            }
        }

        let effective = rawDeltas.filter { abs($0.value.dx) > epsilon || abs($0.value.dy) > epsilon }
        if effective.isEmpty {
            return ((false, "Selection is already evenly distributed."), [:])
        }
        return ((true, nil), effective)
    }

    // MARK: - Helpers

    private static func itemsWithBounds(_ ids: [NodeID], in document: Document) -> [Item] {
        ids.enumerated().compactMap { i, id in
            guard let bounds = document.node(id)?.geometryBounds, !bounds.isNull else { return nil }
            return Item(id: id, bounds: bounds, order: i)
        }
    }

    private static func artboardForSelection(_ bounds: CGRect, in document: Document) -> Artboard? {
        guard !document.artboards.isEmpty else { return nil }
        if let containing = document.artboard(at: bounds.center) { return containing }
        // Otherwise pick the artboard with the largest overlap area, or the nearest artboard to the centre.
        var bestOverlap: (board: Artboard, area: Double)?
        for board in document.artboards {
            let inter = board.frame.intersection(bounds)
            if !inter.isNull && !inter.isEmpty {
                let area = Double(inter.width * inter.height)
                if bestOverlap == nil || area >= bestOverlap!.area { bestOverlap = (board, area) }
            }
        }
        if let bestOverlap { return bestOverlap.board }
        let c = bounds.center
        return document.artboards.min { a, b in
            distanceSquared(from: c, to: a.frame) < distanceSquared(from: c, to: b.frame)
        }
    }

    private static func distanceSquared(from p: CGPoint, to rect: CGRect) -> Double {
        let dx = Double(max(rect.minX - p.x, 0, p.x - rect.maxX))
        let dy = Double(max(rect.minY - p.y, 0, p.y - rect.maxY))
        return dx * dx + dy * dy
    }

    private static func sortKey(for rect: CGRect, mode: DistributeMode) -> Double {
        switch mode {
        case .left, .spacingHorizontal: Double(rect.minX)
        case .centerHorizontal: Double(rect.midX)
        case .right: Double(rect.maxX)
        case .top, .spacingVertical: Double(rect.minY)
        case .centerVertical: Double(rect.midY)
        case .bottom: Double(rect.maxY)
        }
    }

    private static func secondarySortKey(for rect: CGRect, mode: DistributeMode) -> Double {
        switch mode {
        case .left, .centerHorizontal, .right, .spacingHorizontal: Double(rect.midX)
        case .top, .centerVertical, .bottom, .spacingVertical: Double(rect.midY)
        }
    }

    private static func coordinate(for rect: CGRect, mode: DistributeMode) -> Double {
        switch mode {
        case .left, .spacingHorizontal: Double(rect.minX)
        case .centerHorizontal: Double(rect.midX)
        case .right: Double(rect.maxX)
        case .top, .spacingVertical: Double(rect.minY)
        case .centerVertical: Double(rect.midY)
        case .bottom: Double(rect.maxY)
        }
    }
}
