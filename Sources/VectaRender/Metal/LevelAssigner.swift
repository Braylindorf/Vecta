// Paint-order levels: items whose rectangles don't overlap can share a draw. Each item's level is one more
// than the highest level of any earlier item it overlaps, so drawing level by level keeps paint order.
import CoreGraphics
import Foundation
import VectaCore

enum LevelAssigner {
    /// Recent items remembered per grid cell; older ones fold into the cell's floor level (conservative).
    private static let slots = 8

    /// Levels for items in paint order. Nil bounds overlap everything.
    static func assign(_ bounds: [CGRect?]) -> [Int32] {
        let n = bounds.count
        guard n > 1 else { return Array(repeating: 0, count: n) }
        // Plain coordinates: CGRect's accessors are calls that normalise negative sizes.
        var x0 = [Double](repeating: 0, count: n), y0 = x0, x1 = x0, y1 = x0
        var bounded = [Bool](repeating: false, count: n)
        var ux0 = Double.infinity, uy0 = Double.infinity, ux1 = -Double.infinity, uy1 = -Double.infinity
        for i in 0..<n {
            guard let b = bounds[i], !b.isNull else { continue }
            let s = b.standardized
            x0[i] = s.origin.x; y0[i] = s.origin.y; x1[i] = s.origin.x + s.size.width; y1[i] = s.origin.y + s.size.height
            bounded[i] = true
            ux0 = min(ux0, x0[i]); uy0 = min(uy0, y0[i]); ux1 = max(ux1, x1[i]); uy1 = max(uy1, y1[i])
        }
        var levels = [Int32](repeating: 0, count: n)
        guard ux0 <= ux1 else {
            for i in 0..<n { levels[i] = Int32(i) }
            return levels
        }
        let grid = max(1, min(1024, Int(Double(n).squareRoot())))
        let cellW = max((ux1 - ux0) / Double(grid), 1e-9), cellH = max((uy1 - uy0) / Double(grid), 1e-9)
        let cells = grid * grid
        var recent = [Int32](repeating: -1, count: cells * slots)
        var cursor = [UInt8](repeating: 0, count: cells)
        var floor = [Int32](repeating: -1, count: cells)
        var stamp = [Int32](repeating: -1, count: n)
        var barrier: Int32 = -1
        var maxSoFar: Int32 = -1

        for i in 0..<n {
            guard bounded[i] else {
                // Without bounds the item sits above everything before it and below everything after.
                maxSoFar += 1
                levels[i] = maxSoFar
                barrier = maxSoFar
                continue
            }
            let ax0 = x0[i], ay0 = y0[i], ax1 = x1[i], ay1 = y1[i]
            let cx0 = min(grid - 1, max(0, Int((ax0 - ux0) / cellW))), cx1 = min(grid - 1, max(0, Int((ax1 - ux0) / cellW)))
            let cy0 = min(grid - 1, max(0, Int((ay0 - uy0) / cellH))), cy1 = min(grid - 1, max(0, Int((ay1 - uy0) / cellH)))
            var level = barrier + 1
            let me = Int32(i)
            for cy in cy0...cy1 {
                for cx in cx0...cx1 {
                    let c = cy * grid + cx
                    level = max(level, floor[c] + 1)
                    for k in 0..<slots {
                        let j = Int(recent[c * slots + k])
                        guard j >= 0, stamp[j] != me else { continue }
                        stamp[j] = me
                        if levels[j] >= level, x0[j] <= ax1, ax0 <= x1[j], y0[j] <= ay1, ay0 <= y1[j] {
                            level = levels[j] + 1
                        }
                    }
                }
            }
            levels[i] = level
            maxSoFar = max(maxSoFar, level)
            for cy in cy0...cy1 {
                for cx in cx0...cx1 {
                    let c = cy * grid + cx
                    let slot = c * slots + Int(cursor[c])
                    let old = Int(recent[slot])
                    if old >= 0 { floor[c] = max(floor[c], levels[old]) }
                    recent[slot] = me
                    cursor[c] = UInt8((Int(cursor[c]) + 1) % slots)
                }
            }
        }
        return levels
    }
}
